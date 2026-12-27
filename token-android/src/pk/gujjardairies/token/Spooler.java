package pk.gujjardairies.token;

import java.io.IOException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Keeps one connection to the chosen printer and sends slips one after the other. Plain Java, no Android classes, so
 * it can be tested without a device. All connection work happens on one thread.
 */
final class Spooler {
  interface Conn {
    void write(byte[] b) throws IOException;
    /** Blocks; returns -1 or throws when the printer is gone. */
    int read() throws IOException;
    void close();
  }
  interface Opener { Conn open(String addr) throws IOException; }
  interface Listener {
    /** s: none = no printer chosen, off, wait = connecting, on. */
    void state(String s);
    void done(String job, boolean ok);
  }

  private final ExecutorService io = Executors.newSingleThreadExecutor();
  private final ScheduledExecutorService clock = Executors.newSingleThreadScheduledExecutor();
  private final Opener opener;
  private final Listener out;
  private final long settle, patience;
  private volatile String addr;
  private volatile String state = "none";
  private volatile boolean busy;
  // Only used on the io thread.
  private Conn conn;
  private long wrote;

  /** patienceMs: a slip that has not reached the printer by then is given up and reported. */
  Spooler(Opener opener, Listener out, long settleMs, long patienceMs) { this.opener = opener; this.out = out; this.settle = settleMs; this.patience = patienceMs; }

  String state() { return state; }

  private void set(String s) { if (!s.equals(state)) { state = s; out.state(s); } }

  void choose(final String a) {
    io.execute(() -> { drop(); addr = a; set(a == null ? "none" : "off"); connect(); });
  }

  /** Try again if the printer is not connected. Does nothing while another attempt or slip is running. */
  void retry() { if (addr != null && !busy && !"on".equals(state)) io.execute(this::connect); }

  /** Let go of the printer, after anything already queued. */
  void release() { io.execute(() -> { drop(); set(addr == null ? "none" : "off"); }); }

  /** A slip that cannot be sent now is reported, never kept: an old slip must not come out later by itself. */
  void print(final String job, final byte[] data) {
    // Whoever takes the slip first decides: the printer, or the clock that gives up on it.
    final AtomicBoolean taken = new AtomicBoolean();
    clock.schedule(() -> { if (taken.compareAndSet(false, true)) out.done(job, false); }, patience, TimeUnit.MILLISECONDS);
    io.execute(() -> {
      if (taken.get()) return;
      boolean ok = false, mine = false;
      // Second round: the printer was switched off and on since the last slip and the old connection is dead.
      for (int i = 0; i < 2 && !ok; i++) {
        boolean had = conn != null;
        if (!connect()) break;
        if (!mine && !(mine = taken.compareAndSet(false, true))) return;
        try { conn.write(data); wrote = System.currentTimeMillis(); ok = true; }
        catch (IOException e) { drop(); set("off"); if (!had) break; }
      }
      if (mine || taken.compareAndSet(false, true)) out.done(job, ok);
    });
  }

  private boolean connect() {
    if (conn != null) return true;
    String a = addr;
    if (a == null) return false;
    busy = true;
    set("wait");
    try {
      final Conn c = opener.open(a);
      conn = c;
      Thread t = new Thread(() -> {
        try { while (c.read() >= 0) { } } catch (IOException e) { }
        io.execute(() -> { if (conn == c) { drop(); set("off"); } });
      }, "printer-watch");
      t.setDaemon(true);
      t.start();
      set("on");
      return true;
    } catch (IOException | RuntimeException e) {
      set("off");
      return false;
    } finally { busy = false; }
  }

  private void drop() {
    if (conn == null) return;
    // Closing right after a write can cut the end of the slip off.
    long w = wrote + settle - System.currentTimeMillis();
    if (w > 0) try { Thread.sleep(Math.min(w, settle)); } catch (InterruptedException e) { }
    conn.close();
    conn = null;
  }
}

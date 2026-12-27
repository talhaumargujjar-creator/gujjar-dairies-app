package pk.gujjardairies.token;

import java.io.IOException;
import java.util.*;
import java.util.concurrent.*;

/** A printer that can be switched off and on. Run: see README. */
public class SpoolerTest {
  static volatile boolean power = true; static volatile int opens;
  static final List<String> paper = Collections.synchronizedList(new ArrayList<>()), log = Collections.synchronizedList(new ArrayList<>());
  static volatile C cur; static volatile CountDownLatch stuck;
  static class C implements Spooler.Conn {
    final CountDownLatch gone = new CountDownLatch(1); volatile boolean dead, silent;
    public void write(byte[] b) throws IOException { if (dead || !power) throw new IOException(); paper.add(new String(b)); }
    public int read() throws IOException { try { gone.await(); } catch (InterruptedException e) { } return -1; }
    public void close() { dead = true; gone.countDown(); }
  }
  static void is(Object a, Object b) { if (!a.equals(b)) throw new AssertionError(a + " != " + b + "  log " + log); }
  static void until(String s) throws Exception { for (int i = 0; i < 200; i++) { if (!log.isEmpty() && log.get(log.size() - 1).equals(s)) return; Thread.sleep(10); } throw new AssertionError("no " + s + " in " + log); }
  public static void main(String[] a) throws Exception {
    Spooler s = new Spooler(x -> { opens++; Thread y = Thread.currentThread(); if (stuck != null) { try { stuck.await(); } catch (InterruptedException e) { } } if (!power) throw new IOException("off"); return cur = new C(); },
      new Spooler.Listener() { public void state(String t) { log.add(t); } public void done(String j, boolean ok) { log.add(j + ok); } }, 100, 400);
    s.print("0", "x".getBytes()); until("0false"); is(opens, 0);                                  // none chosen
    s.choose("P"); until("on"); s.print("1", "a".getBytes()); s.print("2", "b".getBytes()); until("2true"); is(paper.toString(), "[a, b]"); is(opens, 1);
    power = false; cur.gone.countDown(); until("off");                                            // noticed by itself
    s.print("3", "c".getBytes()); until("3false"); s.retry(); Thread.sleep(80); is(s.state(), "off");
    power = true; s.retry(); until("on"); Thread.sleep(50); is(paper.toString(), "[a, b]");       // the old slip never comes later
    cur.dead = true; s.print("4", "d".getBytes()); until("4true"); is(paper.toString(), "[a, b, d]"); // dead link: once more
    int o = opens; s.retry(); s.retry(); Thread.sleep(50); is(opens, o);                          // already connected
    s.print("5", "e".getBytes()); long t = System.currentTimeMillis(); s.release(); until("off"); is(System.currentTimeMillis() - t >= 90, true); is(paper.size(), 4);
    s.print("6", "f".getBytes()); until("6true");
    // Connecting hangs: the slip is given up in time, reported once, and does not come out when the printer answers later.
    s.release(); until("off"); int n = paper.size(); stuck = new CountDownLatch(1); s.print("7", "g".getBytes()); t = System.currentTimeMillis(); until("7false"); is(System.currentTimeMillis() - t < 900, true);
    CountDownLatch k = stuck; stuck = null; k.countDown(); Thread.sleep(80); is(paper.size(), n); is(s.state(), "on"); s.print("8", "h".getBytes()); until("8true"); Thread.sleep(500);
    for (String j : new String[] {"1true", "3false", "7false", "8true"}) is(Collections.frequency(log, j), 1); is(log.contains("8false"), false);
    System.out.println("SPOOLER OK"); System.exit(0);
  }
}

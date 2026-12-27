package pk.gujjardairies.token;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothSocket;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.util.Base64;
import android.webkit.JavascriptInterface;
import android.webkit.JsResult;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Toast;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.UUID;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** Shows the Token App web page and gives it a direct Bluetooth printer (window.GDPrinter in the page). */
public class MainActivity extends Activity implements Spooler.Listener {
  static final String HOST = "gujjar-dairies-token.vercel.app", HOME = "https://" + HOST + "/";
  private static final UUID SPP = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB");
  private static final int PERM = 1, FILE = 2, SAVE = 3, BT = 4;
  private final Handler ui = new Handler(Looper.getMainLooper());
  private WebView web;
  private Spooler spool;
  private SharedPreferences prefs;
  private ValueCallback<Uri[]> picked;
  private String saving;

  // Connect as soon as the app is open, and again whenever the printer comes back.
  private final Runnable tick = new Runnable() {
    @Override public void run() { if (ready()) { autoChoose(); spool.retry(); } ui.postDelayed(this, 10000); }
  };

  @Override protected void onCreate(Bundle b) {
    super.onCreate(b);
    prefs = getSharedPreferences("printer", MODE_PRIVATE);
    spool = new Spooler(this::open, this, 1500, 15000);
    String a = prefs.getString("addr", null);
    if (a != null) spool.choose(a);
    web = new WebView(this);
    setContentView(web);
    WebSettings s = web.getSettings();
    s.setJavaScriptEnabled(true);
    s.setDomStorageEnabled(true);
    s.setAllowFileAccess(false);
    s.setAllowContentAccess(true); // photos chosen with the file picker
    web.addJavascriptInterface(new Bridge(), "GDPrinter");
    web.setWebViewClient(new Client());
    web.setWebChromeClient(new Chrome());
    web.loadUrl(HOME);
    if (!allowed()) requestPermissions(new String[] {Manifest.permission.BLUETOOTH_CONNECT}, PERM);
  }

  @Override protected void onStart() { super.onStart(); ui.post(tick); }
  // The printer talks to one device or app at a time, so let go of it while this app is not on the screen.
  @Override protected void onStop() { super.onStop(); ui.removeCallbacks(tick); spool.release(); }
  @Override protected void onDestroy() { super.onDestroy(); web.destroy(); }

  @Override public void onBackPressed() {
    web.evaluateJavascript("!!(window.gdBack&&gdBack())", r -> { if (!"true".equals(r)) moveTaskToBack(true); });
  }

  // ---- Printer ----
  private BluetoothAdapter adapter() {
    BluetoothManager m = (BluetoothManager) getSystemService(Context.BLUETOOTH_SERVICE);
    return m == null ? null : m.getAdapter();
  }
  private boolean allowed() {
    return Build.VERSION.SDK_INT < 31 || checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED;
  }
  private boolean ready() { BluetoothAdapter a = adapter(); return a != null && allowed() && a.isEnabled(); }
  private static boolean isPrinter(BluetoothDevice d) {
    return d.getBluetoothClass() != null && d.getBluetoothClass().getMajorDeviceClass() == 0x0600; // imaging
  }
  private static String nameOf(BluetoothDevice d) { return d.getName() == null ? d.getAddress() : d.getName(); }

  /** Nothing chosen yet and exactly one printer is paired with the tablet: use it. */
  private void autoChoose() {
    if (prefs.contains("addr")) return;
    BluetoothDevice one = null;
    for (BluetoothDevice d : adapter().getBondedDevices()) if (isPrinter(d)) { if (one != null) return; one = d; }
    if (one != null) choose(one.getAddress(), nameOf(one));
  }
  private void choose(String addr, String name) {
    prefs.edit().putString("addr", addr).putString("name", name).apply();
    spool.choose(addr);
  }

  /** Runs on the spooler's thread. The other ways are only for printers that refuse the first one straight away. */
  private Spooler.Conn open(String addr) throws IOException {
    if (!ready()) throw new IOException("bluetooth");
    BluetoothDevice d = adapter().getRemoteDevice(addr);
    long t = System.currentTimeMillis();
    IOException last = null;
    for (int way = 0; way < 3; way++) {
      if (way > 0 && System.currentTimeMillis() - t > 4000) break;
      BluetoothSocket k = null;
      try {
        k = way == 0 ? d.createRfcommSocketToServiceRecord(SPP) : way == 1 ? d.createInsecureRfcommSocketToServiceRecord(SPP)
          : (BluetoothSocket) d.getClass().getMethod("createRfcommSocket", int.class).invoke(d, 1);
        final BluetoothSocket s = k;
        // connect() has no time limit of its own; closing the socket ends it.
        Runnable stop = () -> { try { s.close(); } catch (IOException e) { } };
        ui.postDelayed(stop, 10000);
        try { s.connect(); } finally { ui.removeCallbacks(stop); }
        return new Spooler.Conn() {
          @Override public void write(byte[] b) throws IOException { s.getOutputStream().write(b); s.getOutputStream().flush(); }
          @Override public int read() throws IOException { return s.getInputStream().read(); }
          @Override public void close() { try { s.close(); } catch (IOException e) { } }
        };
      } catch (Exception e) {
        last = new IOException(e);
        if (k != null) try { k.close(); } catch (IOException x) { }
      }
    }
    throw last;
  }

  private void tell(JSONObject o) {
    ui.post(() -> { if (!isDestroyed()) web.evaluateJavascript("window.gdPr&&gdPr(" + o + ")", null); });
  }
  @Override public void state(String s) { tell(info()); }
  @Override public void done(String job, boolean ok) {
    JSONObject o = info();
    try { o.put("job", job).put("ok", ok); } catch (JSONException e) { }
    tell(o);
  }
  private JSONObject info() {
    JSONObject o = new JSONObject();
    try {
      BluetoothAdapter a = adapter();
      o.put("ver", 1).put("name", prefs.getString("name", "")).put("addr", prefs.getString("addr", ""))
        .put("s", a == null ? "no" : !allowed() ? "perm" : !a.isEnabled() ? "bt" : spool.state());
    } catch (JSONException e) { }
    return o;
  }

  /** Called by the page, on a background thread. */
  private final class Bridge {
    @JavascriptInterface public String info() { return MainActivity.this.info().toString(); }
    @JavascriptInterface public String paired() {
      JSONArray l = new JSONArray();
      try {
        if (ready()) for (BluetoothDevice d : adapter().getBondedDevices())
          l.put(new JSONObject().put("name", nameOf(d)).put("addr", d.getAddress()).put("p", isPrinter(d)));
      } catch (JSONException e) { }
      return l.toString();
    }
    @JavascriptInterface public void choose(String addr, String name) {
      if (BluetoothAdapter.checkBluetoothAddress(addr)) MainActivity.this.choose(addr, name);
    }
    @JavascriptInterface public void connect() { spool.retry(); }
    @JavascriptInterface public void print(String job, String b64) { spool.print(job, Base64.decode(b64, Base64.DEFAULT)); }
    /** Whatever is missing: the permission, or Bluetooth itself. */
    @JavascriptInterface public void fix() {
      ui.post(() -> {
        if (!allowed()) {
          // After two refusals Android no longer asks; the app's own settings page is then the only way.
          if (prefs.getBoolean("asked", false) && !shouldShowRequestPermissionRationale(Manifest.permission.BLUETOOTH_CONNECT))
            go(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + getPackageName())), 0);
          else requestPermissions(new String[] {Manifest.permission.BLUETOOTH_CONNECT}, PERM);
        } else go(new Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE), BT);
      });
    }
    @JavascriptInterface public void pair() { ui.post(() -> go(new Intent(Settings.ACTION_BLUETOOTH_SETTINGS), 0)); }
    @JavascriptInterface public void save(String name, String text) {
      ui.post(() -> {
        saving = text;
        go(new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("application/json").putExtra(Intent.EXTRA_TITLE, name), SAVE);
      });
    }
  }

  private boolean go(Intent i, int code) {
    try { if (code > 0) startActivityForResult(i, code); else startActivity(i); return true; }
    catch (RuntimeException e) { Toast.makeText(this, "Is tablet par ye nahi khul saka.", Toast.LENGTH_LONG).show(); return false; }
  }

  @Override public void onRequestPermissionsResult(int code, String[] p, int[] r) {
    if (code != PERM) return;
    prefs.edit().putBoolean("asked", true).apply();
    if (ready()) { autoChoose(); spool.retry(); }
    tell(info());
  }

  @Override protected void onActivityResult(int code, int res, Intent d) {
    if (code == FILE && picked != null) {
      picked.onReceiveValue(res == RESULT_OK && d != null && d.getData() != null ? new Uri[] {d.getData()} : null);
      picked = null;
    } else if (code == SAVE) {
      String t = saving;
      saving = null;
      if (res != RESULT_OK || d == null || d.getData() == null || t == null) return;
      String m = "Backup save ho gaya.";
      try (OutputStream o = getContentResolver().openOutputStream(d.getData())) { o.write(t.getBytes(StandardCharsets.UTF_8)); }
      catch (IOException | RuntimeException e) { m = "Backup save nahi hua."; }
      Toast.makeText(this, m, Toast.LENGTH_LONG).show();
    } else if (code == BT) { spool.retry(); tell(info()); }
  }

  // ---- Page ----
  private final class Client extends WebViewClient {
    // Only the Token App itself may run here, because the page can use the printer.
    @Override public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest r) {
      Uri u = r.getUrl();
      if ("https".equals(u.getScheme()) && HOST.equals(u.getHost())) return false;
      if ("https".equals(u.getScheme()) || "tel".equals(u.getScheme())) go(new Intent(Intent.ACTION_VIEW, u), 0);
      return true;
    }
    // Only happens before the page has been saved on the tablet; after that it opens without internet.
    @Override public void onReceivedError(WebView v, WebResourceRequest r, WebResourceError e) {
      if (r.isForMainFrame()) v.loadDataWithBaseURL(HOME, "<meta name=viewport content='width=device-width'><body style='font:20px sans-serif;text-align:center;padding:15vh 24px;color:#17233f'>"
        + "<h2>Internet nahi hai</h2><p>Pehli dafa app kholne ke liye internet chahiye. WiFi chala kar dobara koshish karein.</p>"
        + "<a href='" + HOME + "' style='display:inline-block;background:#2b49a8;color:#fff;padding:16px 28px;border-radius:12px;text-decoration:none'>Dobara koshish</a>", "text/html", "utf-8", null);
    }
    @Override public boolean onRenderProcessGone(WebView v, RenderProcessGoneDetail d) { recreate(); return true; }
  }

  private final class Chrome extends WebChromeClient {
    private boolean ask(String m, JsResult r, boolean cancel) {
      AlertDialog.Builder b = new AlertDialog.Builder(MainActivity.this).setMessage(m).setPositiveButton("Theek hai", (d, w) -> r.confirm()).setOnCancelListener(d -> r.cancel());
      if (cancel) b.setNegativeButton("Nahi", (d, w) -> r.cancel());
      b.show();
      return true;
    }
    @Override public boolean onJsAlert(WebView v, String u, String m, JsResult r) { return ask(m, r, false); }
    @Override public boolean onJsConfirm(WebView v, String u, String m, JsResult r) { return ask(m, r, true); }
    @Override public boolean onShowFileChooser(WebView v, ValueCallback<Uri[]> cb, FileChooserParams p) {
      if (picked != null) picked.onReceiveValue(null);
      picked = cb;
      boolean img = p.getAcceptTypes().length > 0 && p.getAcceptTypes()[0].startsWith("image");
      if (!go(new Intent(Intent.ACTION_GET_CONTENT).addCategory(Intent.CATEGORY_OPENABLE).setType(img ? "image/*" : "*/*"), FILE)) { picked = null; return false; }
      return true;
    }
  }
}

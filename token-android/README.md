# Gujjar Token (Android)

A small Android app around the Token App page (`https://gujjar-dairies-token.vercel.app/`) that prints straight to a paired Bluetooth (SPP) receipt printer, without RawBT. No libraries, no Gradle. Page changes reach the tablet by themselves; a new APK is needed only when something in this folder changes.
- `MainActivity.java`: the WebView, limited to the Token App's own address, and `window.GDPrinter` for the page (`info, paired, choose, connect, print, fix, pair, save`). It calls `gdPr({s, name, addr, job, ok})` in the page on every change. States: `none, off, wait, on, perm, bt, no`.
- `Spooler.java`: one connection, slips in order, reconnects while the app is on screen (every 10 seconds) and lets go of the printer when it is not. A slip that cannot be sent is reported and never printed later by itself.
- Build: `SDK=... KEY=... KEYPASS=... ./build.sh ../token-app/gujjar-token.apk` (Android platform 34, build-tools 35). Raise `versionCode` each time.
- The signing key is not here because the repository is public. An APK signed with another key installs only after removing the old app; tokens are online, but items and printer settings on the tablet are lost unless a backup was saved.
- Test: `javac -d /tmp/t src/pk/gujjardairies/token/Spooler.java test/SpoolerTest.java && java -cp /tmp/t pk.gujjardairies.token.SpoolerTest`

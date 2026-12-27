# Gujjar Dairies Token App

Offline-first PWA for item pickup tokens. Static files, no build step, separate from the Hisaab app.
- Data: `localStorage` key `gdt_v1`, on one device only. Numbers restart at 1 every day. Single tokens older than 90 days are folded into day totals.
- Printing: ESC/POS through the RawBT Android app (`intent:` URL), or the system print dialog. Default paper 80 mm.
- Bump the cache name in `sw.js` when any file changes.

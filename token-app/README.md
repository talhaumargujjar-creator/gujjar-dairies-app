# Gujjar Dairies Token App

Offline-first PWA for item pickup tokens. Static files, no build step, separate from the Hisaab app.
- Data: `localStorage` key `gdt_v1`, on one device only. Numbers restart at 1 every day. Single tokens older than 90 days are folded into day totals.
- Printing: ESC/POS through the RawBT Android app (`intent:` URL), or the system print dialog. Default paper 80 mm.
- Bump the cache name in `sw.js` when any file changes.
- Login: same Supabase accounts as the Hisaab app (`members.role`, read only). Session in `gdt_me`. Staff see Token and List; Ginti, Settings and Cancel are owner only. This is a screen lock for the tablet, tokens themselves stay in local storage.
- Rates: `items[].h` links to a Hisaab app item; `token_rates()` gives today's counter rate at sign-in, on opening and every 10 minutes while online. Staff get only items in `token_items`, which the owner's sign-in fills. Without internet the last rate stays. Unlinked items use a typed rate.

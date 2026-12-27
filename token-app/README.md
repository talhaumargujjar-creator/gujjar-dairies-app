# Gujjar Dairies Token App

Offline-first PWA for item pickup tokens. Static files, no build step, separate from the Hisaab app.
- Data: `localStorage` key `gdt_v1`, on one device only. Numbers restart at 1 with every shift. Start Shift (staff too) closes the running shift at that moment (the last token's time is shown separately) and opens the next; there is no separate end button. Shifts are and keyed by their start date in `days`; tokens after midnight stay in the open shift. Single tokens older than 90 days are folded into shift totals.
- Printing: ESC/POS through the RawBT Android app (`intent:` URL), or the system print dialog. Default paper 80 mm.
- Bump the cache name in `sw.js` when any file changes.
- Login: same Supabase accounts as the Hisaab app (`members.role`, read only). Session in `gdt_me`. Staff see Token, List and Sale Summary; Settings, Delete (kept in the list, marked, out of all totals) and reopening a shift are owner only. This is a screen lock for the tablet, tokens themselves stay in local storage.
- Rates: `items[].h` links to a Hisaab app item; `token_rates()` gives today's counter rate at sign-in, on opening and every 10 minutes while online. Staff get only items in `token_items`, which the owner's sign-in fills. Without internet the last rate stays. Unlinked items use a typed rate.
- Small servings (`items[].m` = main item id, e.g. Garam Doodh 100): in Sale Summary the day's money from them / the main item's rate at sale time, rounded once per day, is added to the main item's count. The month adds the days' rounded counts.

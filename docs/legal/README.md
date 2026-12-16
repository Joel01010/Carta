# Legal pages (privacy policy, account deletion)

Self-contained static HTML pages for Google Play, published with GitHub Pages from the `docs/` folder.
They were written from what the code actually collects. They are not legal advice.

| Page | Public URL |
|---|---|
| `privacy-policy.html` | https://joel01010.github.io/Carta/legal/privacy-policy.html |
| `account-deletion.html` | https://joel01010.github.io/Carta/legal/account-deletion.html |

**Where the URLs are used**
1. The app: `PRIVACY_POLICY_URL` and `ACCOUNT_DELETION_URL` in `UI/event-planner-master/mosaic/assets/.env`
   (already set in `.env.example`).
2. Play Console: App content → Privacy policy, and Data safety → account deletion URL.

The URLs must stay public and live for as long as the app is listed. GitHub Pages serves whichever branch
is selected under repo Settings → Pages; after this work is merged, switch it to `main` / `/docs`.

**Keep the pages true.** Update both pages (and `docs/PLAY_DATA_SAFETY.md`) whenever the app starts collecting
something new, such as crash reporting, analytics or location, and change the "Last updated" date.

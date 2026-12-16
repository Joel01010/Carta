# Legal pages (privacy policy, account deletion)

Draft, self-contained static HTML pages for Google Play. They are not legal advice. Fill in every `[PLACEHOLDER]` (`[DEVELOPER NAME]`, `[CONTACT EMAIL]`, `[EFFECTIVE DATE]`, `[N]` days, etc.), resolve and remove every `[REVIEW]` marker and the top-of-file comment, then publish.

- `privacy-policy.html`: privacy policy
- `account-deletion.html`: the account deletion web page Play requires

**Publishing.** Any static host works, because the pages have no build step and link to each other relatively.
- **GitHub Pages:** go to repo Settings → Pages → "Deploy from a branch" → `main` / `/docs`. The URLs are then `https://<user>.github.io/<repo>/legal/privacy-policy.html` and `.../legal/account-deletion.html`. Pages on a **private** repo needs a paid GitHub plan, so you may need a small public repo that holds only these two files.
- **Netlify / Vercel / Cloudflare Pages:** drag and drop the `docs/legal` folder, or point a site at it.

**Afterwards:**
1. In the Flutter app, set `PRIVACY_POLICY_URL` and `ACCOUNT_DELETION_URL` in `UI/event-planner-master/mosaic/assets/.env`.
2. In the Play Console, put the privacy policy URL under App content → Privacy policy, and the deletion URL under Data safety → account deletion URL.

The URLs must be public, work without a login, and stay live for as long as the app is listed.

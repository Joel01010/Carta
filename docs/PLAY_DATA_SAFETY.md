# Play Console Data safety answers: standalone Carta

Applies to branch `claude/carta-standalone`. This must match `docs/legal/privacy-policy.html`.

**Does your app collect or share any of the required user data types?** Yes.
- Under Play's definitions, data sent off the device to a third party (Google Gemini) counts as **shared**.
- The developer itself collects nothing: there is no server and no account.

| Data type (Play category) | Collected | Shared | Purpose | Optional? |
|---|---|---|---|---|
| App activity → Other user-generated content (chat messages, preferences, liked/skipped place names) | No | **Yes**, with Google Gemini | App functionality (creating plans) | No. It is needed to plan. |
| Location → Approximate location | No | **Yes**, with OpenStreetMap: the *area name you type*, not device location | App functionality | No |

- **Is data encrypted in transit?** Yes, all requests use HTTPS.
- **Can users request data deletion?** Yes: Settings → "Delete all my data", or uninstall the app. Deletion URL: https://joel01010.github.io/Carta/legal/account-deletion.html
- **Is data processed ephemerally?** Leave unticked for Gemini, because Google's free tier may keep the content.
- **Account creation:** the app has no accounts.
- **Ads / analytics SDKs:** none.

Other Play Console declarations:
- **Privacy policy URL:** https://joel01010.github.io/Carta/legal/privacy-policy.html
- **App access:** reviewers need a Gemini API key. Provide a test key in App access instructions (restrict it and revoke it after review).
- **Generative AI policy:** the app has an in-app report button on every AI reply.

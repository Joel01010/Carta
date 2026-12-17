# Setting up a new Supabase project for Carta

`carta_backend/supabase_migration.sql` already contains migrations 002–004. On a **new** project run only that file, and skip `migrations/`. The file was tested on an empty Postgres database. It created 7 tables, 13 access rules and the `powersync` publication with no errors.

## 1. Create the project
- In the new account, create a project and pick the **Mumbai (ap-south-1)** region. The privacy policy names this region.
- Save the database password in a password manager.

## 2. Create the schema
- Open the SQL editor.
- Paste the whole of `carta_backend/supabase_migration.sql` and run it once.

## 3. Auth settings
Under **Authentication → Sign In / Providers**:
- Turn **Email** on.
- Turn **Allow anonymous sign-ins** on, for guest mode.
- Choose whether new users must confirm their email. The app handles both.

## 4. PowerSync (offline sync)
- In the PowerSync dashboard, create an instance connected to the new project. It reads changes through the `powersync` publication.
- Paste `carta_backend/powersync_sync_rules.yaml` into its Sync Rules and deploy them.
- Turn on Supabase auth in PowerSync, so it accepts the app's sign-in tokens.

## 5. Update the keys
Neither of these files is committed to git.

Backend `carta_backend/.env`, or the Railway variables:
- `SUPABASE_URL`
- `SUPABASE_KEY`: the **service_role** key. Keep it on the server only.
- `SUPABASE_JWT_SECRET`
- `SUPABASE_DB_URL`
- `POWERSYNC_URL`

App `UI/event-planner-master/mosaic/assets/.env`:
- `SUPABASE_URL`
- `SUPABASE_ANON_KEY`: the **anon / publishable** key, never the service_role key.
- `POWERSYNC_URL`
- `BACKEND_URL`: must be `https://` in release builds.

## 6. Connect Claude (optional)
The Supabase connector here is signed in to the old account. Connect the new account in Claude's connector settings. Claude can then check the schema directly.

## Free plan limits (as of late 2026; check supabase.com/pricing)
- 500 MB database, 50,000 monthly active users, 5 GB egress, 1 GB file storage.
- A free project **pauses after 7 days with no activity**. The next request then fails until someone resumes it in the dashboard.
- Free projects get no backups.
- The account's two free projects are already used (Joel01010's Project and vasanam-studio). A new free project needs a different account, or one of those two deleted.

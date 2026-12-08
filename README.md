# <Somebody Pulled> guild website

Horde guild on WoW Forever. Live at **https://somebodypulled.gg** (GitHub Pages).

| Page | What it is |
|---|---|
| `index.html` | Public site. Every text box, list and card comes from the database. |
| `admin.html` | Officer Console: sign in, edit every section, Twitch stream, applications, accounts, ranks & permissions, settings. |

## How it fits together

- **GitHub Pages** serves the files.
- **Supabase** (free) stores the content, the accounts, the ranks and the applications.
- With `js/config.js` empty, the site runs in **demo mode**: it uses the built-in default content, and the admin page saves only in your own browser (Super Admin login `admin@demo.gg` / `demo`).

## Going live with Supabase (one time)

1. Create a free project at supabase.com.
2. In **SQL Editor**, open `supabase/schema.sql`, replace `YOUR_EMAIL@example.com` with the Super Admin's email, and run it.
3. In **Project Settings → API**, copy the Project URL and the `anon` public key into `js/config.js`, then commit.
4. In **Authentication → URL Configuration**, set the Site URL to `https://somebodypulled.gg` and add `https://somebodypulled.gg/admin.html` to the redirect URLs.
5. Open `/admin.html`, choose **Create an account**, and sign up with the Super Admin email. That account gets the Super Admin rank automatically.
6. *(Optional)* Turn on Discord sign-in under **Authentication → Providers → Discord**, then enable it in Admin → Settings.

## Ranks & permissions

- **Super Admin** has every permission and can't be deleted. There must always be at least one active Super Admin.
- **Officer, Raid Leader and Recruiter** are starter ranks. Rename them, change their permissions, or create new ranks in Admin → Ranks & Permissions.
- **New sign-ups** get the default rank, *Member (no access)*, until someone with "Manage accounts" assigns them a rank.
- **Enforcement:** the database (row-level security in `supabase/schema.sql`) enforces every permission, not just the admin page.

## Editing the code

- **`index.html`** is built from `src/index.template.html`. After changing the template, run `python3 src/build.py`.
- **`js/schema.js`** holds the default content, the admin form fields and the permission list.

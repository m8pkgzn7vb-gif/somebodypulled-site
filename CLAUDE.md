# Working on this repo

- **Changelog:** every change that ships adds a row at the top of today's section in `CHANGELOG.md`
  (time in Central/CST · area · plain-English change · short commit hash, or "—" when it goes in the same commit).
  Say in the row whether `supabase/schema.sql` must be re-run in Supabase.
- **Build:** edit `src/index.template.html`, not `index.html`. Run `python3 src/build.py` before committing;
  it rebuilds `index.html` and version-stamps every CSS/JS link in the HTML pages.
- **Database:** `supabase/schema.sql` is safe to re-run. Paste it into Supabase → SQL Editor with the real
  Super Admin email on the line marked `>>> SUPER ADMIN`.
- **Deploy:** pushing to `main` publishes to https://somebodypulled.gg through GitHub Pages within a minute,
  so larger changes should come in as pull requests.

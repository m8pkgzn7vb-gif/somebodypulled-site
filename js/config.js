/* =========================================================
   Backend connection.
   Paste your Supabase project's URL and publishable key (or legacy "anon" key) here
   (Supabase → Project Settings → API). Both are safe to publish:
   the database rules in supabase/schema.sql decide who can do what.
   Leave them empty to run the site in DEMO MODE (no database).
   ========================================================= */
/* turnstileSiteKey: optional Cloudflare Turnstile "site key" (public). When set,
   sign-in / sign-up / password-reset show a bot check. Also paste the matching
   SECRET key in Supabase → Authentication → Attack Protection → Turnstile. */
window.SP_CONFIG = {
  supabaseUrl: "https://zeqershockshplpujaaa.supabase.co",
  supabaseAnonKey: "sb_publishable_mwhSpphE_8y0X01TXxVUmg_iBoaby0S",
  turnstileSiteKey: "",
};

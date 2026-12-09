/* Somebody Pulled — notices when a newer version of this page is live and offers a reload.
   Compares this page's script/style version stamps with the live page every 5 minutes. */
(function () {
  "use strict";
  const stamp = doc => [...doc.querySelectorAll('script[src*="?v="], link[href*="?v="]')].map(e => (e.getAttribute("src") || e.getAttribute("href"))).sort().join("|");
  const mine = stamp(document);
  if (!mine) return;
  let shown = false;
  async function check() {
    if (shown || document.hidden) return;
    try {
      const html = await fetch(location.pathname + "?_=" + Date.now(), { cache: "no-store" }).then(r => r.ok ? r.text() : "");
      if (!html) return;
      const live = stamp(new DOMParser().parseFromString(html, "text/html"));
      if (live && live !== mine) show();
    } catch (e) {}
  }
  function show() {
    shown = true;
    const bar = document.createElement("div");
    bar.setAttribute("role", "status");
    bar.style.cssText = "position:fixed;left:50%;bottom:18px;transform:translateX(-50%);z-index:9999;display:flex;gap:12px;align-items:center;padding:10px 14px;border-radius:8px;background:#1d0806;border:1px solid #d9a957;color:#ecdcc0;font:600 16px Cormorant,Georgia,serif;box-shadow:0 10px 30px rgba(0,0,0,.6)";
    bar.innerHTML = 'A new version of the site is live. <button type="button" style="all:unset;cursor:pointer;padding:6px 12px;border-radius:6px;background:#b3120c;border:1px solid #d9a957;font:700 12px Cinzel,serif;letter-spacing:.1em;text-transform:uppercase">Reload</button>';
    bar.querySelector("button").addEventListener("click", () => location.reload());
    document.body.appendChild(bar);
  }
  setInterval(check, 5 * 60 * 1000);
  document.addEventListener("visibilitychange", () => { if (!document.hidden) check(); });
})();

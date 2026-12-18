"""Builds index.html from src/index.template.html and stamps cache-busting versions
(?v=<content hash>) on every local CSS/JS file in index.html and the other HTML pages,
so browsers and GitHub's cache never mix new pages with old scripts."""
import hashlib, pathlib, re
root = pathlib.Path(__file__).resolve().parent.parent
t = (root / "src/index.template.html").read_text(encoding="utf-8")
crest = (root / "crest_transparent.svg").read_text(encoding="utf-8").replace("<svg xmlns", '<svg class="crest-svg" xmlns', 1)
# --- animated overlay (flicker + light sweep), kept separate so the detailed crest is drawn once ---
SHIELD = "M205 175 Q400 120 595 175 L595 365 Q590 530 400 655 Q210 530 205 365 Z"
crest_fx = f'''<svg class="crest-fx" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 800" aria-hidden="true" focusable="false"><defs>
<clipPath id="shieldClip"><path d="{SHIELD}"/></clipPath>
<linearGradient id="sweepG" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#fff6d8" stop-opacity="0"/><stop offset=".5" stop-color="#fff6d8" stop-opacity=".5"/><stop offset="1" stop-color="#fff6d8" stop-opacity="0"/></linearGradient>
<radialGradient id="fireG" cx="50%" cy="72%" r="55%"><stop offset="0" stop-color="#ff6a1a" stop-opacity=".42"/><stop offset=".5" stop-color="#e2261a" stop-opacity=".12"/><stop offset="1" stop-color="#600" stop-opacity="0"/></radialGradient>
</defs><g clip-path="url(#shieldClip)"><ellipse class="crest-flicker" cx="400" cy="500" rx="190" ry="190" fill="url(#fireG)"/><g class="crest-sweep"><rect x="-120" y="100" width="150" height="600" fill="url(#sweepG)" transform="skewX(-18)"/></g></g></svg>'''
crest = crest + crest_fx
div = ('<svg class="divider" viewBox="0 0 240 14" aria-hidden="true"><path d="M0 7 H100 M140 7 H240" stroke="#d9a957" stroke-opacity=".6"/>'
       '<path d="M120 1 L127 7 L120 13 L113 7 Z" fill="#e2261a" stroke="#d9a957"/><circle cx="104" cy="7" r="2" fill="#d9a957"/><circle cx="136" cy="7" r="2" fill="#d9a957"/></svg>')
(root / "index.html").write_text(t.replace("{{CREST}}", crest).replace("{{DIVIDER}}", div), encoding="utf-8")

def ver(rel):
    # LF-normalised so Windows (CRLF checkout) and Mac builds stamp the same file the same way
    return hashlib.sha1((root / rel).read_bytes().replace(b"\r\n", b"\n")).hexdigest()[:10]

pat = re.compile(r'((?:src|href)=")((?:js|css)/[\w./-]+\.(?:js|css))(?:\?v=[0-9a-f]+)?(")')
# the site header: src/nav.html replaces the <!-- nav --> … <!-- /nav --> block in every page
nav_block = re.compile(r"<!-- nav -->.*?<!-- /nav -->", re.S)
nav = (root / "src/nav.html").read_text(encoding="utf-8").strip()
for page in ["index.html", "admin.html", "privacy.html", "terms.html", "logger.html", "live.html", "parses.html", "groups.html"]:
    p = root / page
    html = p.read_text(encoding="utf-8")
    assert nav_block.search(html), f"{page} has no <!-- nav --> block for the site header"
    html = nav_block.sub(lambda m: nav, html)
    p.write_text(pat.sub(lambda m: f'{m.group(1)}{m.group(2)}?v={ver(m.group(2))}{m.group(3)}', html), encoding="utf-8")
print("built + versioned")

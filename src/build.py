"""Builds index.html from src/index.template.html and stamps cache-busting versions
(?v=<content hash>) on every local CSS/JS file in index.html, admin.html and privacy.html,
so browsers and GitHub's cache never mix new pages with old scripts."""
import hashlib, pathlib, re
root = pathlib.Path(__file__).resolve().parent.parent
t = (root / "src/index.template.html").read_text()
crest = (root / "crest_transparent.svg").read_text().replace("<svg xmlns", '<svg class="crest-svg" xmlns', 1)
div = ('<svg class="divider" viewBox="0 0 240 14" aria-hidden="true"><path d="M0 7 H100 M140 7 H240" stroke="#d9a957" stroke-opacity=".6"/>'
       '<path d="M120 1 L127 7 L120 13 L113 7 Z" fill="#e2261a" stroke="#d9a957"/><circle cx="104" cy="7" r="2" fill="#d9a957"/><circle cx="136" cy="7" r="2" fill="#d9a957"/></svg>')
(root / "index.html").write_text(t.replace("{{CREST}}", crest).replace("{{DIVIDER}}", div))

def ver(rel):
    return hashlib.sha1((root / rel).read_bytes()).hexdigest()[:10]

pat = re.compile(r'((?:src|href)=")((?:js|css)/[\w./-]+\.(?:js|css))(?:\?v=[0-9a-f]+)?(")')
for page in ["index.html", "admin.html", "privacy.html"]:
    p = root / page
    p.write_text(pat.sub(lambda m: f'{m.group(1)}{m.group(2)}?v={ver(m.group(2))}{m.group(3)}', p.read_text()))
print("built + versioned")

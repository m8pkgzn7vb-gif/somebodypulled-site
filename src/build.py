"""Builds index.html from src/index.template.html (inlines the crest SVG and dividers)."""
import pathlib
root = pathlib.Path(__file__).resolve().parent.parent
t = (root / "src/index.template.html").read_text()
crest = (root / "crest_transparent.svg").read_text().replace("<svg xmlns", '<svg class="crest-svg" xmlns', 1)
div = ('<svg class="divider" viewBox="0 0 240 14" aria-hidden="true"><path d="M0 7 H100 M140 7 H240" stroke="#d9a957" stroke-opacity=".6"/>'
       '<path d="M120 1 L127 7 L120 13 L113 7 Z" fill="#e2261a" stroke="#d9a957"/><circle cx="104" cy="7" r="2" fill="#d9a957"/><circle cx="136" cy="7" r="2" fill="#d9a957"/></svg>')
(root / "index.html").write_text(t.replace("{{CREST}}", crest).replace("{{DIVIDER}}", div))
print("index.html built")

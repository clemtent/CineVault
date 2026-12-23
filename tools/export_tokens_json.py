# -*- coding: utf-8 -*-
"""Écrit design/tokens.json à partir de static_next/css/tokens.css (+ noms et
valeurs de CvColors de cv_tokens.dart) — DESIGN_SYSTEM §10.5.

En attendant tools/gen_tokens.py (sens inverse : tokens.json → CSS + Dart),
tokens.css et cv_tokens.dart font foi ; ce fichier en est l'INVENTAIRE
lisible par machine : chaque jeton --cv-* avec sa valeur par format
(base = compact < 600, medium ≥ 600, expanded ≥ 1024, tv = html.tv,
svh = variante @supports height:1svh, cols = paliers de colonnes) et, pour
les couleurs, la constante Dart correspondante.

Usage : python tools/export_tokens_json.py  (puis check_tokens_parity.py)
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import check_tokens_parity as parity  # noqa: E402

CSS = os.path.join(ROOT, "static_next", "css", "tokens.css")
OUT = os.path.join(ROOT, "design", "tokens.json")


def _blocks(css):
    """[(contexte, corps)] pour chaque bloc qui déclare des --cv-* (1 niveau d'imbrication)."""
    out, i = [], 0
    rx = re.compile(r"([^{}]+)\{")
    while True:
        m = rx.search(css, i)
        if not m:
            break
        head = m.group(1).strip()
        depth, j = 1, m.end()
        while depth and j < len(css):
            depth += {"{": 1, "}": -1}.get(css[j], 0)
            j += 1
        body = css[m.end():j - 1]
        if "{" in body:                           # @media / @supports → blocs internes
            for h2, b2 in _blocks(body):
                out.append((head + " " + h2, b2))
        else:
            out.append((head, body))
        i = j
    return out


def _context(head):
    h = re.sub(r"\s+", " ", head)
    if h.startswith("html.tv"):
        return "tv"
    if "min-width: 600px" in h:
        return "medium"
    if "min-width: 1024px" in h:
        return "expanded"
    if "height: 1svh" in h:
        return "svh"
    if h == ":root":
        return "base"
    return h                                      # densité, rangée épinglée, réduit…


def main():
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass
    css = re.sub(r"/\*.*?\*/", "", open(CSS, encoding="utf-8").read(), flags=re.S)
    tokens = {}
    for head, body in _blocks(css):
        ctx = _context(head)
        for name, val in re.findall(r"(--cv-[\w-]+)\s*:\s*([^;]+);", body):
            val = re.sub(r"\s+", " ", val.strip())
            if name == "--cv-cols" and ctx not in ("base", "tv"):
                w = re.search(r"min-width: (\d+)px", head)
                ctx = "cols@%s" % (w.group(1) if w else "?")
            t = tokens.setdefault(name, {"css": name, "values": {}})
            t["values"].setdefault(ctx, val)
    colors, _ = parity.css_colors(CSS)
    dart = parity.dart_colors(parity.DART) if os.path.exists(parity.DART) else {}
    for key, (rgba, _raw) in colors.items():
        t = tokens.get("--cv-" + key)
        if not t:
            continue
        t["type"] = "color"
        t["rgba"] = list(rgba[:3]) + [round(rgba[3] / 255, 3)]
        dn = parity.camel(key)
        if dn in dart:
            t["dart"] = "CvColors." + dn
            t["dart_value"] = dart[dn][1]
    doc = {
        "$schema_note": "Inventaire des jetons v3 — généré par tools/export_tokens_json.py ; "
                        "ne pas éditer à la main tant que gen_tokens.py n'existe pas.",
        "version": "3.0",
        "sources": ["static_next/css/tokens.css", "flutter_app/lib/src/design/cv_tokens.dart"],
        "formats": {"base": "compact < 600", "medium": ">= 600", "expanded": ">= 1024",
                    "tv": "html.tv (--cv-dp = 100vw / 960)", "svh": "@supports (height: 1svh)"},
        "count": len(tokens),
        "tokens": dict(sorted(tokens.items())),
    }
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as fh:
        json.dump(doc, fh, indent=2, ensure_ascii=False)
        fh.write("\n")
    n_col = sum(1 for t in tokens.values() if t.get("type") == "color")
    n_dart = sum(1 for t in tokens.values() if "dart" in t)
    print("%s : %d jetons (%d couleurs, %d reliées à CvColors)" % (os.path.relpath(OUT, ROOT), len(tokens), n_col, n_dart))


if __name__ == "__main__":
    main()

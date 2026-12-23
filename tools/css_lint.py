# -*- coding: utf-8 -*-
"""Compteurs CSS du design system v3 (DESIGN_SYSTEM §9.4) : ils ne doivent
JAMAIS augmenter.

Par feuille de static_next/css/ (commentaires retirés avant de compter) :
  important       `!important` hors tokens.css     (cible : 0 à terme ; ceux de
                  tokens.css = « mouvement réduit », voulus)
  color_literals  `#rgb[a]`, `#rrggbb[aa]`, `rgb(`, `rgba(`, `hsl(`, `hsla(`
                  (hors tokens.css ; cible 0 dans les feuilles v3 neuves)
  backdrop        déclarations `backdrop-filter` (préfixe -webkit- compris)
  zindex_literal  `z-index: <nombre>` (au lieu de var(--cv-z-*))
  font_size_lit   `font-size: <nombre><unité>` (au lieu de var(--cv-fs-*))
+ global : `legacy_accent` = occurrences de l'ancien cyan #64c8ff dans
  static_next (css, js, html ; bug C1, cible 0).

Usage :
  python tools/css_lint.py                   # compare à tools/css_baseline.json
  python tools/css_lint.py --write-baseline  # (ré)écrit la référence (lot 0,
                                             #  ou après une baisse assumée)
Code de sortie 1 si un compteur dépasse sa référence, ou si une feuille v3
neuve (shell, components, catalog, sections, player, detail réécrite)
contient un !important ou un littéral de couleur, ou si un TOTAL monte.
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CSS_DIR = os.path.join(ROOT, "static_next", "css")
WEB_DIR = os.path.join(ROOT, "static_next")
BASELINE = os.path.join(ROOT, "tools", "css_baseline.json")

EXEMPT_COLORS = {"tokens.css"}               # seule source de valeurs brutes
RX = {
    "important": re.compile(r"!\s*important", re.I),
    "color_literals": re.compile(r"#[0-9a-fA-F]{3,8}\b(?![\w-])|\b(?:rgba?|hsla?)\(", re.I),
    "backdrop": re.compile(r"(?<![\w-])(?:-webkit-)?backdrop-filter\s*:", re.I),
    "zindex_literal": re.compile(r"z-index\s*:\s*-?\d", re.I),
    "font_size_lit": re.compile(r"font-size\s*:\s*[\d.]+(?:px|rem|em|pt|vw|vh)", re.I),
}
# Sélecteurs d'id (#sidebar, #fff n'en est pas un) : on ne compte une couleur
# #xxx que dans une VALEUR (après « : » ou « , » ou « ( » ou espace dans une déclaration).
_DECL = re.compile(r"\{([^{}]*)\}", re.S)


def _strip_comments(css):
    return re.sub(r"/\*.*?\*/", "", css, flags=re.S)


def count_file(path):
    css = _strip_comments(open(path, encoding="utf-8", errors="replace").read())
    name = os.path.basename(path)
    out = {}
    for k, rx in RX.items():
        if k in ("color_literals", "important") and name in EXEMPT_COLORS:
            out[k] = 0
            continue
        if k == "color_literals":
            # uniquement dans les blocs de déclarations (pas dans les sélecteurs #id)
            out[k] = sum(len(rx.findall(body)) for body in _DECL.findall(css))
        else:
            out[k] = len(rx.findall(css))
    out["lines"] = css.count("\n") + 1
    return out


def legacy_accent():
    n = 0
    for dp, dns, fns in os.walk(WEB_DIR):
        dns[:] = [d for d in dns if d not in ("vendor", "lib", "uploads", "fonts")]
        for f in fns:
            if f.endswith((".css", ".js", ".html")):
                with open(os.path.join(dp, f), encoding="utf-8", errors="replace") as fh:
                    # la CLÉ de la table de migration d'app.js (« "#64c8ff": "#4FC3FF" »)
                    # est voulue et permanente : elle ne compte pas.
                    n += len(re.findall(r"#64c8ff\b(?!\"\s*:)", fh.read(), flags=re.I))
    return n


def measure():
    files = {}
    for f in sorted(os.listdir(CSS_DIR)):
        if f.endswith(".css"):
            files[f] = count_file(os.path.join(CSS_DIR, f))
    total = {k: sum(v[k] for v in files.values()) for k in RX}
    return {"files": files, "total": total, "legacy_accent": legacy_accent()}


def main():
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass
    cur = measure()
    print("%-18s %9s %8s %9s %8s %9s %7s" % ("feuille", "important", "couleurs", "backdrop", "z-index", "font-size", "lignes"))
    for f, v in cur["files"].items():
        print("%-18s %9d %8d %9d %8d %9d %7d" % (f, v["important"], v["color_literals"], v["backdrop"],
                                                v["zindex_literal"], v["font_size_lit"], v["lines"]))
    t = cur["total"]
    print("%-18s %9d %8d %9d %8d %9d" % ("TOTAL", t["important"], t["color_literals"], t["backdrop"],
                                        t["zindex_literal"], t["font_size_lit"]))
    print("ancien cyan #64c8ff (css+js+html) :", cur["legacy_accent"])

    if "--write-baseline" in sys.argv:
        with open(BASELINE, "w", encoding="utf-8") as fh:
            json.dump(cur, fh, indent=2, ensure_ascii=False)
        print("Référence écrite :", os.path.relpath(BASELINE, ROOT))
        return 0
    if not os.path.exists(BASELINE):
        print("Pas de référence : lancer avec --write-baseline")
        return 1
    base = json.load(open(BASELINE, encoding="utf-8"))
    bad = []
    for f, v in cur["files"].items():
        b = base["files"].get(f)
        if b:                               # feuille connue : aucun compteur ne monte
            for k in RX:
                if v[k] > b[k]:
                    bad.append("%s : %s %d > %d" % (f, k, v[k], b[k]))
        else:                               # feuille v3 neuve : 0 !important, 0 couleur en dur
            for k in ("important", "color_literals"):
                if v[k] > 0:
                    bad.append("%s (neuve) : %s %d > 0" % (f, k, v[k]))
    # Totaux : un bloc DÉPLACÉ d'une feuille héritée vers une feuille v3 ne doit
    # pas faire monter le flou, les z-index ou les tailles en dur au global.
    for k in RX:
        if cur["total"][k] > base["total"][k]:
            bad.append("TOTAL : %s %d > %d" % (k, cur["total"][k], base["total"][k]))
    if cur["legacy_accent"] > base.get("legacy_accent", 0):
        bad.append("ancien cyan #64c8ff : %d > %d" % (cur["legacy_accent"], base.get("legacy_accent", 0)))
    if bad:
        print("\nÉCHEC — compteurs en hausse :")
        for x in bad:
            print("  " + x)
        return 1
    print("\nOK — aucun compteur n'a augmenté.")
    return 0


if __name__ == "__main__":
    sys.exit(main())

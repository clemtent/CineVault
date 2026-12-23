# -*- coding: utf-8 -*-
"""Parité des jetons de COULEUR web ⇄ APK (DESIGN_SYSTEM §10.5).

Compare les couleurs de static_next/css/tokens.css (:root, --cv-*) à celles de
la classe CvColors de flutter_app/lib/src/design/cv_tokens.dart :
  --cv-surface-1 ⇄ CvColors.surface1, --cv-text-on-light ⇄ textOnLight…
  alias : new → newBadge, new-ep → newEpisode, glass-bg → glassFill.
Les jetons « ombre » d'une seule couleur (--cv-sheen, --cv-inner-outline,
--cv-image-outline) sont comparés par leur couleur.

ÉCHOUE (code 1) si un jeton n'existe que d'un côté ou si une valeur diffère
(alpha toléré à ±1/255 : .92 × 255 = 234,6 → 0xEB). Seules exceptions :
--cv-ambient (variable d'exécution posée par le JS ; côté APK c'est
CvGradients.heroAmbient), --cv-accent-rgb (vérifié à part : = --cv-accent) et
--cv-glass-border (alias de composant de --cv-stroke-2).

Usage :
  python tools/check_tokens_parity.py [--css chemin] [--dart chemin] [-v]
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CSS = os.path.join(ROOT, "static_next", "css", "tokens.css")
DART = os.path.join(ROOT, "flutter_app", "lib", "src", "design", "cv_tokens.dart")

ALIASES = {"new": "newBadge", "new-ink": "newBadgeInk", "new-ep": "newEpisode",
           "new-ep-ink": "newEpisodeInk", "glass-bg": "glassFill"}
# voir l'en-tête ; glass-border = alias de composant de stroke-2 (côté APK,
# CvDecorations.glass() utilise directement CvColors.stroke2)
CSS_ONLY = {"ambient", "accent-rgb", "glass-border"}
SHADOW_COLORS = {"sheen", "inner-outline", "image-outline"}


def camel(kebab):
    if kebab in ALIASES:
        return ALIASES[kebab]
    parts = kebab.split("-")
    return parts[0] + "".join(p[:1].upper() + p[1:] for p in parts[1:])


def _rgba_css(v, env):
    """Valeur CSS → (r, g, b, a255) ou None si ce n'est pas une couleur simple."""
    v = v.strip()
    m = re.fullmatch(r"var\((--cv-[\w-]+)\)", v)
    if m:
        return env.get(m.group(1))
    m = re.fullmatch(r"#([0-9a-fA-F]{6})([0-9a-fA-F]{2})?", v)
    if m:
        h = m.group(1)
        a = int(m.group(2), 16) if m.group(2) else 255
        return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16), a)
    m = re.fullmatch(r"rgba?\((.+)\)", v)
    if m:
        inner = m.group(1)
        mv = re.fullmatch(r"var\(--cv-([\w-]+)-rgb\)\s*,\s*([\d.]+)", inner.strip())
        if mv:                                   # rgba(var(--cv-accent-rgb), .40)
            base = env.get("--cv-" + mv.group(1))
            return base and base[:3] + (round(float(mv.group(2)) * 255),)
        nums = [x.strip() for x in inner.split(",")]
        if len(nums) in (3, 4) and all(re.fullmatch(r"[\d.]+", x) for x in nums):
            a = round(float(nums[3]) * 255) if len(nums) == 4 else 255
            return (int(nums[0]), int(nums[1]), int(nums[2]), a)
    return None


def css_colors(path):
    txt = open(path, encoding="utf-8").read()
    txt = re.sub(r"/\*.*?\*/", "", txt, flags=re.S)
    m = re.search(r":root\s*\{(.*?)\n\}", txt, flags=re.S)   # 1er :root = valeurs de base
    body = m.group(1) if m else ""
    decls = re.findall(r"(--cv-[\w-]+)\s*:\s*([^;]+);", body)
    env, out = {}, {}
    for name, val in decls:                      # ordre du fichier : les alias suivent leur cible
        key = name[len("--cv-"):]
        c = _rgba_css(val, env)
        if c is None and key in SHADOW_COLORS:
            cols = re.findall(r"rgba?\([^)]*\)|#[0-9a-fA-F]{6}\b", val)
            if len(cols) == 1:
                c = _rgba_css(cols[0], env)
        if c is not None:
            env[name] = c
            out[key] = (c, val.strip())
    # --cv-accent-rgb doit valoir la couleur de --cv-accent
    rgb = dict(decls).get("--cv-accent-rgb", "")
    return out, rgb


def dart_colors(path):
    txt = open(path, encoding="utf-8").read()
    m = re.search(r"abstract final class CvColors\s*\{(.*?)\n\}", txt, flags=re.S)
    if not m:
        raise SystemExit("ERREUR : classe CvColors introuvable dans " + path)
    out = {}
    for name, val in re.findall(r"static const Color (\w+)\s*=\s*([^;]+);", m.group(1)):
        val = val.strip()
        mc = re.fullmatch(r"Color\(0x([0-9A-Fa-f]{8})\)", val)
        if mc:
            h = mc.group(1)
            out[name] = ((int(h[2:4], 16), int(h[4:6], 16), int(h[6:8], 16), int(h[0:2], 16)), val)
        elif val in out:
            out[name] = (out[val][0], val)
        else:
            out[name] = (None, val)
    return out


def main():
    try:                                         # console Windows (cp1252)
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass
    args = sys.argv[1:]
    css = args[args.index("--css") + 1] if "--css" in args else CSS
    dart = args[args.index("--dart") + 1] if "--dart" in args else DART
    verbose = "-v" in args
    for p in (css, dart):
        if not os.path.exists(p):
            raise SystemExit("ERREUR : fichier absent : " + p)
    c, accent_rgb = css_colors(css)
    d = dart_colors(dart)
    errors, ok = [], 0
    css_by_dart = {camel(k): k for k in c if k not in CSS_ONLY}
    for dn, (dv, draw) in d.items():
        ck = css_by_dart.get(dn)
        if ck is None:
            errors.append("APK seulement : CvColors.%s = %s" % (dn, draw))
            continue
        cv, craw = c[ck]
        if dv is None or any(abs(a - b) > (1 if i == 3 else 0) for i, (a, b) in enumerate(zip(cv, dv))):
            errors.append("DIFFÉRENT : --cv-%s = %s  ≠  CvColors.%s = %s" % (ck, craw, dn, draw))
        else:
            ok += 1
            if verbose:
                print("  = --cv-%-24s CvColors.%s" % (ck, dn))
    for dn, ck in css_by_dart.items():
        if dn not in d:
            errors.append("WEB seulement : --cv-%s = %s" % (ck, c[ck][1]))
    acc = c.get("accent")
    if acc and [int(x) for x in re.findall(r"\d+", accent_rgb)] != list(acc[0][:3]):
        errors.append("DIFFÉRENT : --cv-accent-rgb (%s) ≠ --cv-accent (%s)" % (accent_rgb, acc[1]))
    print("Parité des couleurs : %d identiques, %d écart(s)  [%s ⇄ %s]"
          % (ok, len(errors), os.path.relpath(css, ROOT), os.path.relpath(dart, ROOT)))
    for e in errors:
        print("  " + e)
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()

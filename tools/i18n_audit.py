"""Vérification de la traduction anglaise (aide, pas une preuve).

  python tools/i18n_audit.py web     [fichiers…]   # static/js (+ index.html)
  python tools/i18n_audit.py flutter [fichiers…]   # flutter_app/lib
  python tools/i18n_audit.py regie   [fichiers…]   # server_console/lib
  python tools/i18n_audit.py server  [fichiers…]   # server.py, livetv.py, music.py, app/core

Rapporte, par fichier :
  MISSING  clé passée à tr()/trn() sans traduction anglaise dans les dictionnaires ;
  FRENCH?  chaîne qui a l'air française, hors tr() et absente des dictionnaires.
Options : --missing (seulement les clés manquantes), --quiet (totaux seulement).
"""
from __future__ import annotations

import ast
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.stdout.reconfigure(encoding="utf-8")

FR_WORDS = re.compile(
    r"[éèêëàâçôûùîïœÉÈÊÀÂÇÔÛÎ]|"
    r"\b(le|la|les|des|du|une|un|et|pour|dans|sur|avec|aucun|aucune|tous|toutes|ton|ta|tes|"
    r"votre|vos|est|sont|pas|plus|au|aux|ce|cette|ces|qui|que|quoi|ici|encore|déjà|jamais|"
    r"toujours|rien|tout|mais|ou|où|sans|chez|depuis|pendant|avant|après|lire|voir|ajouter|"
    r"supprimer|fermer|annuler|ouvrir|choisir|réessayer|connexion|erreur|chargement|"
    r"épisode|épisodes|saison|saisons|séries|série|films|film|musique|titres|chaîne|chaînes|"
    r"lecture|paroles|réglages|paramètres|recherche|bibliothèque|enregistrer|retour)\b",
    re.I,
)


def looks_french(s: str) -> bool:
    t = s.strip()
    if len(t) < 2 or not re.search(r"[A-Za-zÀ-ÿ]", t):
        return False
    if re.fullmatch(r"[\w.\-/:#?&=%]+", t) and not re.search(r"[À-ÿ]", t):
        # identifiants, chemins, URL, clés JSON : seulement si accent
        return False
    if t.startswith(("http", "/api/", "assets/", "package:", "dart:")):
        return False
    return bool(FR_WORDS.search(t))


# ── Dictionnaires ────────────────────────────────────────────────────────────────
KEY_RE = re.compile(r"""^\s*(?:'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)")\s*:""", re.M)


def _unescape(s: str) -> str:
    return (s.replace("\\'", "'").replace('\\"', '"').replace("\\n", "\n")
             .replace("\\$", "$").replace("\\\\", "\\"))


def dict_keys(files: list[Path]) -> set[str]:
    keys: set[str] = set()
    for f in files:
        if not f.exists():
            continue
        for m in KEY_RE.finditer(f.read_text(encoding="utf-8")):
            keys.add(_unescape(m.group(1) if m.group(1) is not None else m.group(2)))
    return keys


def server_keys() -> set[str]:
    p = ROOT / "server_i18n.py"
    try:
        tree = ast.parse(p.read_text(encoding="utf-8"))
    except Exception:
        return set()
    out: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Assign, ast.AnnAssign)):
            tgt = node.targets[0] if isinstance(node, ast.Assign) else node.target
            if isinstance(tgt, ast.Name) and tgt.id == "EN" and isinstance(node.value, ast.Dict):
                for k in node.value.keys:
                    if isinstance(k, ast.Constant) and isinstance(k.value, str):
                        out.add(k.value)
    return out


# ── Chaînes littérales (Dart / JS) ──────────────────────────────────────────────
STR_RE = re.compile(
    r"""(?P<q>'(?:[^'\\\n]|\\.)*'|"(?:[^"\\\n]|\\.)*"|`(?:[^`\\]|\\.)*`)""", re.S)
COMMENT_RE = re.compile(r"//[^\n]*|/\*.*?\*/", re.S)
TR_CALL = re.compile(r"""\b(?:tr|trn|trIf|cvTr|_tr|cvI18n\.tr|cvI18n\.trn)\s*\(\s*$""")


def strip_comments(src: str) -> str:
    # remplace les commentaires par des espaces (garde les numéros de ligne),
    # sans toucher aux chaînes qui contiennent // (URL).
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if c in "'\"`":
            q = c
            j = i + 1
            while j < n and src[j] != q:
                if src[j] == "\\":
                    j += 1
                elif src[j] == "\n" and q != "`":
                    break
                j += 1
            out.append(src[i:j + 1]); i = j + 1; continue
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j < 0 else j
            out.append(" " * (j - i)); i = j; continue
        if src.startswith("/*", i):
            j = src.find("*/", i + 2)
            j = n if j < 0 else j + 2
            out.append(re.sub(r"[^\n]", " ", src[i:j])); i = j; continue
        out.append(c); i += 1
    return "".join(out)


def literals(path: Path):
    src = strip_comments(path.read_text(encoding="utf-8", errors="replace"))
    for m in STR_RE.finditer(src):
        raw = m.group("q")
        body = raw[1:-1]
        before = src[max(0, m.start() - 40):m.start()]
        line = src.count("\n", 0, m.start()) + 1
        # 1er argument de tr( ou n-ième de trn( ; aussi la 2e/3e chaîne de trn(n, 'a', 'b')
        in_tr = bool(TR_CALL.search(before)) or bool(
            re.search(r"\btrn\s*\([^()]*,\s*(?:'[^']*'|\"[^\"]*\"|`[^`]*`)?\s*,?\s*$", before))
        yield line, _unescape(body), in_tr, before


def audit_code(kind: str, files: list[Path], keys: set[str], only_missing: bool, quiet: bool) -> int:
    total_missing = total_fr = 0
    for f in files:
        rows = []
        for line, s, in_tr, before in literals(f):
            if re.search(r"(debugPrint|print|console\.(log|warn|error|debug|info)|log|_log|logger\.\w+)\s*\(\s*$", before):
                continue
            if re.search(r"\bimport\s+$|\bexport\s+$|\bpart\s+$", before):
                continue
            if in_tr:
                if s not in keys and "${" not in s and "$" not in s.replace("\\$", ""):
                    rows.append((line, "MISSING", s)); total_missing += 1
                elif s not in keys:
                    rows.append((line, "MISSING", s + "   (interpolation $ dans une clé tr : utiliser {x})")); total_missing += 1
                continue
            if only_missing:
                continue
            if s in keys:
                continue
            if looks_french(s):
                rows.append((line, "FRENCH?", s)); total_fr += 1
        if rows and not quiet:
            print(f"\n== {f.relative_to(ROOT)}")
            for line, tag, s in rows:
                print(f"  {line:>6}  {tag:8} {s[:160]!r}")
    print(f"\n[{kind}] clés tr() sans anglais : {total_missing} · chaînes françaises hors tr() : {total_fr}")
    return total_missing


def main(argv: list[str]) -> int:
    if not argv:
        print(__doc__); return 2
    kind, rest = argv[0], argv[1:]
    only_missing = "--missing" in rest
    quiet = "--quiet" in rest
    paths = [Path(a) if Path(a).is_absolute() else (Path.cwd() / a) for a in rest if not a.startswith("--")]
    paths = [p.resolve() for p in paths]
    if kind == "web":
        dicts = sorted((ROOT / "static/js/i18n").glob("en-*.js"))
        keys = dict_keys(dicts)
        files = paths or sorted(p for p in (ROOT / "static/js").glob("*.js") if p.name != "i18n.js")
        files = [p for p in files if p.suffix == ".js" and "i18n" not in p.parts]
        return 1 if audit_code("web", files, keys, only_missing, quiet) else 0
    if kind == "flutter":
        dicts = sorted((ROOT / "flutter_app/lib/src/i18n").glob("*.dart"))
        keys = dict_keys(dicts)
        files = paths or sorted((ROOT / "flutter_app/lib").rglob("*.dart"))
        files = [p for p in files if "i18n" not in p.parts and p.name != "i18n.dart"]
        return 1 if audit_code("flutter", files, keys, only_missing, quiet) else 0
    if kind == "regie":
        dicts = sorted((ROOT / "server_console/lib").glob("i18n_*.dart")) + sorted((ROOT / "server_console/lib/i18n").glob("*.dart"))
        keys = dict_keys(dicts)
        files = paths or sorted((ROOT / "server_console/lib").rglob("*.dart"))
        files = [p for p in files if "i18n" not in p.name and "i18n" not in p.parts]
        return 1 if audit_code("regie", files, keys, only_missing, quiet) else 0
    if kind == "server":
        keys = server_keys()
        files = paths or [ROOT / "server.py", ROOT / "livetv.py", ROOT / "music.py", *sorted((ROOT / "app/core").glob("*.py"))]
        n = 0
        for f in files:
            try:
                tree = ast.parse(f.read_text(encoding="utf-8"))
            except Exception as exc:
                print(f"{f}: {exc}"); continue
            rows = []
            for node in ast.walk(tree):
                if isinstance(node, ast.Dict):
                    for k, v in zip(node.keys, node.values):
                        if (isinstance(k, ast.Constant) and k.value in ("error", "message", "reason", "detail", "hint", "warning", "msg")
                                and isinstance(v, ast.Constant) and isinstance(v.value, str)
                                and looks_french(v.value) and v.value not in keys):
                            rows.append((v.lineno, v.value))
            if rows and not quiet:
                print(f"\n== {f.relative_to(ROOT)}")
                for ln, s in sorted(rows):
                    print(f"  {ln:>6}  {s[:160]!r}")
            n += len(rows)
        print(f"\n[server] messages français sans traduction : {n}")
        return 1 if n else 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

"""Aucun nom global lu sans être défini ou importé : un NameError n'attend que son appel.

Beaucoup de tests exécutent des fonctions isolées de server.py en fournissant eux-mêmes
les noms globaux ; ils ne peuvent donc pas voir un import oublié. Analyse statique, rien
n'est importé ni exécuté.
"""
import builtins
from pathlib import Path
import symtable
import unittest

ROOT = Path(__file__).resolve().parents[1]
IMPLICIT = set(dir(builtins)) | {"__file__", "__name__", "__doc__", "__package__",
                                 "__spec__", "__builtins__", "__path__"}


def undefined_names(source, filename):
    top = symtable.symtable(source, filename, "exec")
    defined = IMPLICIT | {s.get_name() for s in top.get_symbols()
                          if s.is_assigned() or s.is_imported() or s.is_namespace()}
    used, tables = set(), [top]
    while tables:
        table = tables.pop()
        tables.extend(table.get_children())
        for symbol in table.get_symbols():
            if symbol.is_declared_global() and symbol.is_assigned():
                defined.add(symbol.get_name())
            if symbol.is_global() and symbol.is_referenced():
                used.add(symbol.get_name())
    return sorted(used - defined)


class ServerNames(unittest.TestCase):
    def test_detects_a_missing_import(self):
        self.assertEqual(undefined_names("def f():\n    return sqlite3.connect(':memory:')\n", "x"), ["sqlite3"])

    def test_server_modules_define_every_global_they_read(self):
        files = [*ROOT.glob("*.py"), *(ROOT / "app").rglob("*.py"), *(ROOT / "server_console").rglob("*.py")]
        missing = {}
        for path in files:
            names = undefined_names(path.read_text(encoding="utf-8-sig"), str(path))
            if names:
                missing[str(path.relative_to(ROOT))] = names
        self.assertEqual(missing, {})


if __name__ == "__main__":
    unittest.main(verbosity=2)

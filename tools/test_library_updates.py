"""Révisions atomiques sur des bases de test ; aucun accès aux vrais catalogues."""
from contextlib import closing
from pathlib import Path
import sqlite3
import sys
import unittest
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import library_updates as updates


class UpdateTests(unittest.TestCase):
    def setUp(self):
        self.folder = Path(__file__).resolve().parents[1]/"logs"/("library-revisions-test-"+uuid.uuid4().hex)
        self.folder.mkdir()
        for name, tables in updates._tables.items():
            with closing(sqlite3.connect(self.folder/name)) as c, c:
                for table in tables:
                    c.execute(f"CREATE TABLE {table}(id INTEGER PRIMARY KEY,title TEXT)")
                c.execute("CREATE TABLE unrelated(id INTEGER PRIMARY KEY)")
        self.rev = updates.Revisions(self.folder)

    def write(self, name, sql):
        with closing(sqlite3.connect(self.folder/name)) as c, c:
            c.execute(sql)

    def test_all_catalogs_insert_update_delete_and_no_change_for_reads(self):
        previous = self.rev.snapshot()
        self.assertEqual(previous, self.rev.snapshot())
        for name, tables in updates._tables.items():
            for table, domain in tables.items():
                before = self.rev.snapshot()
                self.write(name, f"INSERT INTO {table} VALUES(1,'Nouveau')")
                inserted = self.rev.snapshot()
                self.assertNotEqual(before[domain], inserted[domain], table)
                self.assertEqual({k:v for k,v in before.items() if k!=domain}, {k:v for k,v in inserted.items() if k!=domain})
                self.write(name, f"UPDATE {table} SET title='Corrigé'")
                changed = self.rev.snapshot(); self.assertNotEqual(inserted[domain], changed[domain])
                self.write(name, f"DELETE FROM {table}")
                self.assertNotEqual(changed[domain], self.rev.snapshot()[domain])
        before = self.rev.snapshot(); self.write("movies.db", "INSERT INTO unrelated VALUES(1)")
        self.assertEqual(before, self.rev.snapshot())

    def test_rollback_and_restart_keep_committed_revisions(self):
        before = self.rev.snapshot()
        with closing(sqlite3.connect(self.folder/"movies.db")) as c:
            c.execute("INSERT INTO movies VALUES(1,'Annulé')"); c.rollback()
        self.assertEqual(before, self.rev.snapshot())
        self.assertEqual(before, updates.Revisions(self.folder).snapshot())

    def test_authenticated_route_and_download_event(self):
        from flask import Flask
        app = Flask(__name__); user = [None]
        updates.register(app, lambda:user[0], self.folder)
        client = app.test_client()
        self.assertEqual(client.get("/api/library/changes").status_code, 401)
        user[0] = {"id": 1}
        before = client.get("/api/library/changes").json["revisions"]
        updates.bump("youtube")
        response = client.get("/api/library/changes")
        self.assertNotEqual(before.get("youtube"), response.json["revisions"]["youtube"])
        self.assertEqual(response.headers["Cache-Control"], "no-store")


if __name__ == "__main__":
    unittest.main(verbosity=2)

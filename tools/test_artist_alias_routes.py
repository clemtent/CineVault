"""Vraies fonctions de route extraites par AST ; aucun import de music/server."""
import ast
import copy
import json
from pathlib import Path
import re
import sqlite3
import sys
import unittest
import urllib.parse
import uuid

from flask import Flask, jsonify, request
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from music_catalog import equivalent_artist_keys, artist_identity


class ArtistRoutes(unittest.TestCase):
    def setUp(self):
        root=Path(__file__).resolve().parents[1]
        self.base=root/"logs"/("artist-alias-routes-test-"+uuid.uuid4().hex); self.base.mkdir()
        self.db=self.base/"music.sqlite"
        self.names=["(G)I-DLE","(G)I-DLE((여자)아이들)","(여자)아이들 (G)I-DLE","i-dle"]
        rows=json.loads((root/"logs/artist_crates_real_albums_20261015.json").read_text(encoding="utf-8"))
        belongs=lambda row:any(credit["key"]=="idle" or artist_identity(credit["name"])==artist_identity(self.names[0]) for credit in row["artist_credits"])
        self.expected={r["key"] for r in rows if belongs(r)}
        self.member={r["key"] for r in rows if any(credit["key"]=="yuqi" for credit in r["artist_credits"])}
        rows=[r for r in rows if belongs(r) or r["album_artist"].startswith("YUQI")]
        c=self.connect()
        c.executescript("""CREATE TABLE tracks(id TEXT PRIMARY KEY,title TEXT,artist TEXT,album TEXT,duration REAL,has_cover INTEGER,has_lrc INTEGER,track_no INTEGER,disc_no INTEGER,year TEXT,genre TEXT);
            CREATE TABLE track_albums(track_id TEXT,album_key TEXT,album TEXT,artist TEXT,year TEXT,mtime REAL);
            CREATE TABLE track_artists(track_id TEXT,artist_key TEXT,name TEXT);""")
        for row in rows:
            c.execute("INSERT INTO tracks VALUES(?,?,?,?,?,?,?,?,?,?,?)",(row["key"],row["album"],row["artist"],row["album"],120,1,0,1,1,row["year"],"Pop"))
            c.execute("INSERT INTO track_albums VALUES(?,?,?,?,?,?)",(row["key"],row["key"],row["album"],row["artist"],row["year"],1))
            for credit in row["artist_credits"]:
                c.execute("INSERT INTO track_artists VALUES(?,?,?)",(row["key"],credit["key"],credit["name"]))
        c.commit();c.close()
        tree=ast.parse((root/"music.py").read_text(encoding="utf-8"))
        self.app=Flask(__name__)
        env={"app":self.app,"request":request,"jsonify":jsonify,"json":json,"re":re,
             "_conn":self.connect,"equivalent_artist_keys":equivalent_artist_keys,
             # La route ajoute les éditions physiques : leur cache reste dans le dossier du test.
             "_BASE":self.base,
             "_norm_genre":lambda x:x,"_directory_page":lambda data,kind:jsonify(data)}
        functions=[]
        for name in ("_strip_parens","_merge_key","_m_albums","_m_artist_tracks"):
            functions.append(copy.deepcopy(next(n for n in ast.walk(tree) if isinstance(n,ast.FunctionDef) and n.name==name)))
        exec(compile(ast.Module(body=functions,type_ignores=[]),"artist-routes-only","exec"),env)
        self.client=self.app.test_client()

    def connect(self):
        c=sqlite3.connect(self.db);c.row_factory=sqlite3.Row;return c

    def test_all_aliases_return_all_albums_and_tracks(self):
        for name in self.names:
            albums=self.client.get("/api/music/albums?"+urllib.parse.urlencode({"artist":name,"credits":"1"}))
            tracks=self.client.get("/api/music/artist-tracks?"+urllib.parse.urlencode({"name":name}))
            self.assertEqual(albums.status_code,200);self.assertEqual(tracks.status_code,200)
            self.assertEqual({r["key"] for r in albums.json},self.expected)
            self.assertEqual({r["id"] for r in tracks.json},self.expected)
            self.assertEqual(len(tracks.json),16)

    def test_band_member_stays_separate(self):
        tracks=self.client.get("/api/music/artist-tracks?"+urllib.parse.urlencode({"name":"YUQI"}))
        self.assertEqual(tracks.status_code,200)
        self.assertTrue(tracks.json)
        self.assertEqual({r["id"] for r in tracks.json},self.member)
        self.assertNotEqual(self.member,self.expected)


if __name__=="__main__":
    unittest.main(verbosity=2)

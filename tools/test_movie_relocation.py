"""Moved movie links: route integration with isolated database and filesystem."""
import ast
import json
from pathlib import Path
import sqlite3
from types import SimpleNamespace
import unittest
from unittest.mock import Mock
from flask import Flask,jsonify,request
from app.core.media_relocation import relocated_movie,playable_movie_paths
import media_storage

ROOT=Path(__file__).resolve().parents[1]
OLD=r'G:\Spider-Man.2026.mkv'
NEW=r'G:\2026\Spider-Man.2026.mkv'


class RelocationTests(unittest.TestCase):
    def setUp(self):
        self.c=sqlite3.connect(':memory:');self.addCleanup(self.c.close)
        self.c.executescript('CREATE TABLE movies(file_path TEXT PRIMARY KEY,tmdb_id INTEGER,missing INTEGER,video_height INTEGER);'
                             'CREATE TABLE tv_shows(show_key TEXT,tmdb_id INTEGER);'
                             'CREATE TABLE media_moves(old_path TEXT PRIMARY KEY COLLATE NOCASE,new_path TEXT,kind TEXT);')
        self.c.executemany('INSERT INTO movies VALUES(?,?,?,?)',[(OLD,100,1,1080),(NEW,100,0,1080)])
        self.exists=Mock(return_value=True);self.allowed=Mock(side_effect=lambda path,kind:path)
        cache=SimpleNamespace(_conn=lambda:self.c,get_api_cache=lambda *_a,**_k:json.dumps({'movies':[{'tmdb_id':100},{'tmdb_id':200}],'shows':[]}))
        self.env=dict(request=request,jsonify=jsonify,get_cache=lambda:cache,_allowed_media_path=self.allowed,
                      media_storage=SimpleNamespace(exists=self.exists),_media_auth_denied=lambda:None,_library_of_path=lambda path:'movies',
                      media_work=SimpleNamespace(touch_playback=Mock()),_client_ip=lambda:'fixture',json=json)
        tree=ast.parse((ROOT/'server.py').read_text(encoding='utf-8'))
        constants={'_MEDIA_PATH_ROUTES','_MEDIA_AUTH_EXACT','_MEDIA_AUTH_PREFIXES'}
        nodes=[]
        for node in tree.body:
            if isinstance(node,ast.Assign) and any(isinstance(t,ast.Name) and t.id in constants for t in node.targets):nodes.append(node)
            if isinstance(node,ast.FunctionDef) and node.name in {'_canonical_media_path','_media_access_guard','api_trending'}:
                node.decorator_list=[];nodes.append(node)
        exec(compile(ast.Module(body=nodes,type_ignores=[]),'<isolated-media-routes>','exec'),self.env)
        self.app=Flask('moved-film-fixture');self.app.before_request(self.env['_media_access_guard'])
        for i,route in enumerate(self.env['_MEDIA_PATH_ROUTES']):
            self.app.add_url_rule(route,endpoint=str(i),view_func=lambda:jsonify(args=list(request.args.items(multi=True)),range=request.headers.get('Range')))
        self.app.add_url_rule('/api/trending',view_func=self.env['api_trending'])
        self.client=self.app.test_client()

    def test_known_move_and_no_history_or_library_mutation(self):
        before=self.c.total_changes
        self.assertEqual(relocated_movie(self.c,OLD),NEW)
        self.assertEqual(relocated_movie(self.c,OLD.lower().replace('\\','/')),NEW)
        self.assertEqual(self.c.total_changes,before)
        self.assertEqual(self.c.execute('SELECT missing FROM movies WHERE file_path=?',(OLD,)).fetchone()[0],1)

    def test_unknown_or_still_available_files_are_not_redirected(self):
        for path in [NEW,r'G:\Unindexed.mkv',r'G:\..\Spider-Man.2026.mkv']:
            self.assertIsNone(relocated_movie(self.c,path))
        self.c.execute('UPDATE movies SET missing=0 WHERE file_path=?',(OLD,))
        self.assertIsNone(relocated_movie(self.c,OLD))

    def test_identity_filename_and_unique_copy_are_required(self):
        self.c.execute('UPDATE movies SET tmdb_id=200 WHERE file_path=?',(NEW,))
        self.assertIsNone(relocated_movie(self.c,OLD))
        self.c.execute('UPDATE movies SET tmdb_id=100,file_path=? WHERE file_path=?',(r'G:\2026\Different-edition.mkv',NEW))
        self.assertIsNone(relocated_movie(self.c,OLD))
        self.c.executemany('INSERT INTO movies VALUES(?,?,?,?)',[(NEW,100,0,1080),(r'E:\2026\Spider-Man.2026.mkv',100,0,1080)])
        self.assertIsNone(relocated_movie(self.c,OLD))

    def test_all_media_components_share_new_path_and_keep_other_parameters(self):
        for route,spec in self.env['_MEDIA_PATH_ROUTES'].items():
            for param,kind in spec.items():
                if kind!='video':continue
                with self.subTest(route=route,param=param):
                    r=self.client.get(route,query_string=[(param,OLD),('audio','2'),('t','125'),('quality','720p'),('flag','a'),('flag','b')],headers={'Range':'bytes=0-15'})
                    self.assertEqual(r.status_code,200)
                    self.assertIn([param,NEW],r.json['args'])
                    self.assertIn(['audio','2'],r.json['args']);self.assertIn(['t','125'],r.json['args'])
                    self.assertIn(['flag','a'],r.json['args']);self.assertIn(['flag','b'],r.json['args'])
                    self.assertEqual(r.json['range'],'bytes=0-15')

    def test_missing_target_does_not_hide_failure_or_switch_edition(self):
        self.exists.return_value=False
        r=self.client.get('/api/stream/check',query_string={'path':OLD})
        self.assertIn(['path',OLD],r.json['args'])
        self.exists.side_effect=media_storage.Unavailable()
        with self.app.test_request_context('/api/stream/check',query_string={'path':OLD}):
            with self.assertRaises(media_storage.Unavailable):self.env['_media_access_guard']()

    def test_old_episode_links_and_library_boundaries(self):
        old, new = r'F:\Orbit\Orbit.S01E01.mkv', r'O:\Orbit\Orbit.S01E01.mkv'
        self.c.execute("INSERT INTO media_moves VALUES(?,?,'episodes')", (old, new))
        for route in ('/api/stream/check','/api/stream','/api/hls','/api/hls/seg'):
            reply = self.client.get(route,query_string={'path':old,'audio':2})
            self.assertIn(['path', new],reply.json['args'])
            self.assertIn(['audio', '2'],reply.json['args'])
        self.env['_library_of_path'] = lambda p: 'series' if p == old else 'other'
        reply = self.client.get('/api/stream/check',query_string={'path':old})
        self.assertIn(['path', old],reply.json['args'])

    def test_both_paths_and_auth_are_checked_before_opening(self):
        self.allowed.side_effect=lambda path,kind:None if path==NEW else path
        r=self.client.get('/api/stream/check',query_string={'path':OLD})
        self.assertIn(['path',OLD],r.json['args']);self.exists.assert_not_called()
        self.allowed.side_effect=lambda path,kind:None if path==OLD else path
        r=self.client.get('/api/stream/check',query_string={'path':OLD})
        self.assertEqual(r.status_code,403);self.exists.assert_not_called()
        self.env['_media_auth_denied']=lambda:('Login required',401)
        self.allowed.reset_mock()
        r=self.client.get('/api/stream/check',query_string={'path':OLD})
        self.assertEqual(r.status_code,401);self.allowed.assert_not_called()

    def test_trending_never_picks_old_missing_copy_or_claims_deleted_movie(self):
        self.c.execute('INSERT INTO movies VALUES(?,?,?,?)',(r'G:\Deleted.mkv',200,1,2160))
        self.assertEqual(playable_movie_paths(self.c),{100:NEW})
        data=self.client.get('/api/trending').json
        self.assertEqual(data['movies'][0]['file_path'],NEW)
        self.assertTrue(data['movies'][0]['in_library'])
        self.assertFalse(data['movies'][1]['in_library'])
        self.assertEqual(data['movies'][1]['file_path'],'')


if __name__=='__main__':unittest.main()

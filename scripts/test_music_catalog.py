"""Regression tests for music classification and verified recoverable cleanup."""
import os
import hashlib
import json
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
import uuid
from pathlib import Path
from unittest.mock import patch
from flask import Flask
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import music
import music_catalog as catalog

class MusicCatalogTests(unittest.TestCase):
    def setUp(self):
        self.root=Path(__file__).resolve().parent / ("fixture_"+uuid.uuid4().hex)
        assert self.root.resolve().is_relative_to(Path(__file__).resolve().parent)
        self.audio=self.root/"audio"; self.audio.mkdir(parents=True)
        self.old_db,self.old_root=music.MUSIC_DB,music.MUSIC_ROOT
        music.MUSIC_DB=self.root/"music.db"; music.MUSIC_ROOT=str(self.audio)
        self.c=music._conn();music._init_db(self.c);music._migrate_primary(self.c)
    def tearDown(self):
        self.c.close();music.MUSIC_DB=self.old_db;music.MUSIC_ROOT=self.old_root;shutil.rmtree(self.root)
    def add(self,tid,name="Darkside",artist="Alan Walker,Au/Ra",album="Album",data=b"same audio",duration=180):
        p=self.audio/album/(tid+".mp3");p.parent.mkdir(exist_ok=True);p.write_bytes(data)
        self.c.execute("""INSERT INTO tracks(id,path,title,artist,album,album_artist,album_key,track_no,
            disc_no,year,genre,duration,has_cover,has_lrc,mtime,primary_artist,merge_key)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
            (tid,str(p),name,artist,album,"Alan Walker",music._akey("Alan Walker",album),1,1,
             "2024","Pop",duration,0,0,p.stat().st_mtime,"Alan Walker",music._merge_key("Alan Walker")))
        self.c.commit()
        return p
    def sync(self):
        catalog.sync_catalog(self.c,music._merge_key,music._folder_artist)
    def test_credit_names_and_guests(self):
        for raw,want in (("Alan Walker,Au/Ra",["Alan Walker","Au/Ra"]),
                ("Alan Walker/Au/Ra",["Alan Walker","Au/Ra"]),
                ("AC/DC",["AC/DC"]),("Earth, Wind & Fire",["Earth, Wind & Fire"]),
                ("Simon & Garfunkel",["Simon & Garfunkel"]),("(G)I-DLE",["(G)I-DLE"]),
                ("Alan Walker feat. Au/Ra",["Alan Walker","Au/Ra"]),
                (["Alan Walker","Au/Ra"],["Alan Walker","Au/Ra"])):
            self.assertEqual(catalog.artist_names(raw),want)
        self.assertEqual(catalog.track_credits("Alan Walker","Song (with Au/Ra & Tomine Harket)"),
                         ["Alan Walker","Au/Ra","Tomine Harket"])
    def test_collaboration_under_every_artist_and_idempotent(self):
        self.add("one");self.sync();self.sync()
        self.assertEqual(self.c.execute("SELECT COUNT(*) FROM track_artists").fetchone()[0],2)
        self.assertEqual(music._primary("Au/Ra"),"Au/Ra")
        self.assertEqual(self.c.execute("SELECT COUNT(*) FROM track_albums").fetchone()[0],1)
    def test_album_guest_groups_and_carried_playlist_appearance_are_one_release(self):
        raw_keys=[]
        for i,guest in enumerate(("",",Ne-Yo",",Ellie Goulding")):
            performer="Calvin Harris"+guest
            self.add(str(i),name="Song "+str(i),artist=performer,album="18 Months",data=str(i).encode())
            old=hashlib.md5((performer.lower()+"\x0018 months").encode()).hexdigest()[:16]
            raw_keys.append(old)
            self.c.execute("UPDATE tracks SET album_artist=?,album_key=?,year='2012' WHERE id=?",(performer,old,str(i)))
        legacy=hashlib.md5(b'playlist\x0018 months').hexdigest()[:16]
        metadata=dict(self.c.execute("SELECT * FROM tracks WHERE id='0'").fetchone())
        metadata.update(album_artist="2010-2015 playlist",album_key=legacy,year="")
        self.c.execute("INSERT INTO music_duplicates VALUES(?,?,?,?,?,?)",("old-copy","0","old","saved",json.dumps(metadata),1))
        self.c.commit();self.sync();self.sync()
        self.assertEqual(self.c.execute("SELECT COUNT(DISTINCT album_key) FROM track_albums").fetchone()[0],1)
        self.assertEqual(self.c.execute("SELECT COUNT(*) FROM track_albums").fetchone()[0],3)
        self.assertEqual({r[0] for r in self.c.execute("SELECT artist FROM track_albums")},{"Calvin Harris"})
        app=Flask(__name__)
        with patch.object(music.threading.Thread,"start"),patch.object(music,"_artist_cache_load"):
            music.register_music_routes(app,current_user=lambda:{"id":1})
        client=app.test_client()
        for key in raw_keys+[legacy]:
            self.assertEqual({t['id'] for t in client.get('/api/music/album?key='+key).get_json()},{"0","1","2"})
        albums=client.get('/api/music/albums?artist=Ne-Yo').get_json()
        self.assertEqual(len(albums),1);self.assertEqual(albums[0]['tracks'],3)
        self.assertTrue(albums[0]['added_at'])
        self.assertEqual(client.get('/api/music/status').get_json()['albums'],1)
    def test_album_editions_other_artists_compilations_and_band_names_stay_separate(self):
        for i,(owner,title) in enumerate((("Artist One","Album"),("Artist One","Album (Deluxe)"),
                ("Artist Two","Album"),("Various Artists","Compilation"),("Earth, Wind & Fire","Album"))):
            self.add(str(i),artist=owner,album=title,data=str(i).encode())
            self.c.execute("UPDATE tracks SET album_artist=?,album_key=? WHERE id=?",(owner,music._akey(owner,title),str(i)))
        self.c.commit();self.sync()
        self.assertEqual(self.c.execute("SELECT COUNT(DISTINCT album_key) FROM track_albums").fetchone()[0],5)
        self.assertEqual(catalog.canonical_album_artist("Earth, Wind & Fire"),"Earth, Wind & Fire")
        self.assertEqual(catalog.album_key('Artist One','  Album   '),catalog.album_key('artist one','Album'))
    def test_album_artist_directory_pages_sort_filter_and_keep_legacy_contract(self):
        for i in range(1,186):
            self.add(str(i),name='Song '+str(i),artist='Artiste '+str(i),album='Album '+str(i),data=str(i).encode())
            self.c.execute('UPDATE tracks SET album_artist=? WHERE id=?',('Artiste '+str(i),str(i)))
        self.c.commit();self.sync()
        app=Flask(__name__)
        with patch.object(music.threading.Thread,'start'),patch.object(music,'_artist_cache_load'):
            music.register_music_routes(app,current_user=lambda:{'id':1})
        client=app.test_client()
        for kind in ('albums','artists'):
            legacy=client.get('/api/music/'+kind).get_json()
            self.assertIsInstance(legacy,list);self.assertEqual(len(legacy),185)
            pages=[client.get('/api/music/'+kind+f'?limit=60&offset={offset}').get_json() for offset in (0,60,120,180)]
            self.assertEqual([len(p[kind]) for p in pages],[60,60,60,5])
            self.assertEqual(pages[0]['total'],185);self.assertTrue(pages[0]['has_more']);self.assertFalse(pages[-1]['has_more'])
            key='key' if kind=='albums' else 'name'
            self.assertEqual(len({i[key] for p in pages for i in p[kind]}),185)
            self.assertEqual(client.get('/api/music/'+kind+'?limit=oops').status_code,400)
            self.assertEqual(client.get('/api/music/'+kind+'?limit=60&sort=bad').status_code,400)
        albums=client.get('/api/music/albums?limit=60').get_json()['albums']
        self.assertEqual([a['album'] for a in albums[:3]],['Album 1','Album 2','Album 3'])
        self.assertEqual(client.get('/api/music/albums?limit=60&q=Artiste%20185').get_json()['total'],1)
        self.assertEqual(client.get('/api/music/artists?limit=60&q=artiste%20185').get_json()['total'],1)
    def test_verified_cleanup_preserves_references_and_releases(self):
        a=self.add("a",album="Single");b=self.add("b",album="Album")
        self.c.execute("INSERT INTO playlists(id,user_id,name,kind,cover) VALUES(1,1,'P','music','b')")
        self.c.execute("INSERT INTO playlist_items VALUES(1,'b',0,1)")
        self.c.execute("INSERT INTO plays VALUES(1,'b',1)")
        self.c.execute("INSERT INTO music_liked VALUES(1,'b',1)")
        self.c.execute("INSERT INTO track_scores VALUES(1,'b',2)")
        self.c.execute("INSERT INTO dj_recent VALUES('1','b',1)")
        self.c.commit();self.sync()
        report=catalog.clean_duplicates(self.c,str(self.audio),"missing-ffmpeg",music._merge_key)
        self.assertEqual(report["removed"],1)
        keep=self.c.execute("SELECT id FROM tracks").fetchone()[0]
        old="b" if keep=="a" else "a"
        self.assertTrue((a if keep=="a" else b).exists())
        self.assertFalse((b if old=="b" else a).exists())
        self.assertEqual(catalog.resolve_id(self.c,old),keep)
        for table in ("playlist_items","plays","music_liked","track_scores","dj_recent"):
            self.assertEqual(self.c.execute(f"SELECT item_id FROM {table}").fetchone()[0],keep)
        self.assertEqual(self.c.execute("SELECT cover FROM playlists").fetchone()[0],keep)
        self.sync()
        self.assertEqual(self.c.execute("SELECT COUNT(*) FROM track_albums").fetchone()[0],2)
        self.assertEqual(self.c.execute("SELECT COUNT(*) FROM track_artists").fetchone()[0],2)
        self.assertEqual(catalog.clean_duplicates(self.c,str(self.audio),"missing",music._merge_key)["removed"],0)
        saved=list((self.audio/catalog.QUARANTINE).glob("*/*/*.mp3"))
        self.assertEqual(len(saved),1)
    def test_same_title_duration_different_audio_never_removed(self):
        self.add("a",data=b"studio");self.add("b",data=b"different recording")
        self.add("c",name="Darkside (Live)",data=b"studio")
        self.sync()
        r=catalog.clean_duplicates(self.c,str(self.audio),"missing",music._merge_key)
        self.assertEqual(r["removed"],0);self.assertEqual(self.c.execute("SELECT COUNT(*) FROM tracks").fetchone()[0],3)
    def test_failed_move_rolls_back(self):
        a=self.add("a");b=self.add("b");self.sync()
        with patch.object(catalog.shutil,"move",side_effect=OSError("simulated failure")):
            r=catalog.clean_duplicates(self.c,str(self.audio),"missing",music._merge_key)
        self.assertEqual(r["removed"],0);self.assertTrue(a.exists());self.assertTrue(b.exists())
        self.assertEqual(self.c.execute("SELECT COUNT(*) FROM tracks").fetchone()[0],2)
    def test_offline_forced_scan_preserves_database(self):
        self.add("a");self.sync()
        music.MUSIC_ROOT=str(self.root/"offline")
        music._scan_library(force=True)
        self.assertEqual(self.c.execute("SELECT COUNT(*) FROM tracks").fetchone()[0],1)
    def test_routes_all_performers_recordings_and_albums(self):
        self.add("a");self.add("b",data=b"different",album="Second Album");self.sync()
        for i in range(505):
            self.add("extra"+str(i),artist="Other",album="Extra "+str(i),data=b"extra")
        self.sync()
        app=Flask(__name__)
        with patch.object(music.threading.Thread,"start"),patch.object(music,"_artist_cache_load"):
            music.register_music_routes(app,admin_check=lambda:True,current_user=lambda:{"id":1})
        client=app.test_client()
        artists=client.get("/api/music/artists").get_json()
        self.assertEqual({a["name"] for a in artists},{"Alan Walker","Au/Ra","Other"})
        self.assertEqual(client.get("/api/music/status").get_json()["artists"],3)
        self.assertEqual(len(client.get("/api/music/artist-tracks?name=Au%2FRa").get_json()),2)
        self.assertEqual(client.get("/api/music/catalog?artist=Au%2FRa").get_json()["total"],2)
        self.assertEqual(len(client.get("/api/music/albums").get_json()),507)
        self.assertEqual(len(client.get("/api/music/albums?artist=Au%2FRa").get_json()),2)
        self.assertEqual(client.get("/api/music/search?q=Au%2FRa").get_json()["artists"][0]["name"],"Au/Ra")
    def test_entity_previews_keep_all_credits_and_album_appearances_after_dedup(self):
        self.add("a",artist="Alan Walker,Au/Ra",album="Single")
        self.add("b",artist="Alan Walker feat. Au/Ra",album="Album")
        self.sync()
        catalog.clean_duplicates(self.c,str(self.audio),"missing-ffmpeg",music._merge_key)
        app=Flask(__name__)
        with patch.object(music.threading.Thread,"start"),patch.object(music,"_artist_cache_load"):
            music.register_music_routes(app,current_user=lambda:{"id":1})
        client=app.test_client()
        info=client.post("/api/music/entities",json={"ids":["a","b","missing"]}).get_json()
        self.assertEqual(info["a"],info["b"])
        self.assertEqual(set(info["a"]["artists"]),{"Alan Walker","Au/Ra"})
        self.assertEqual({a["album"] for a in info["a"]["albums"]},{"Album","Single"})
        self.assertNotIn("missing",info)
        self.assertEqual(client.post("/api/music/entities",json={"ids":[]}).get_json(),{})
        for invalid in ({"ids":["a"]*101},{"ids":[7]},["a"]):
            self.assertEqual(client.post("/api/music/entities",json=invalid).status_code,400)

    def test_recent_history_pages_are_bounded_stable_and_private(self):
        for i in range(65):
            self.add("r"+str(i),name="Song "+str(i),data=str(i).encode())
            self.c.execute("INSERT INTO plays VALUES(1,?,?)",("r"+str(i),100+i))
        self.c.execute("INSERT INTO plays VALUES(1,'r64',165)")
        self.c.execute("INSERT INTO plays VALUES(2,'r0',999)")
        self.c.execute("INSERT INTO plays VALUES(1,'missing',999)")
        self.c.commit()
        user={"id":1}; app=Flask(__name__)
        with patch.object(music.threading.Thread,"start"),patch.object(music,"_artist_cache_load"):
            music.register_music_routes(app,current_user=lambda:user)
        client=app.test_client()
        first=client.get('/api/music/recent?limit=30&as_of=200').get_json()
        self.assertEqual(len(first['tracks']),30);self.assertEqual(first['total'],65)
        self.assertTrue(first['has_more']);self.assertEqual(first['next_offset'],30)
        self.assertEqual(first['tracks'][0]['id'],'r64')
        # A new play after the cutoff must not shuffle or repeat the next page.
        self.c.execute("INSERT INTO plays VALUES(1,'r0',300)");self.c.commit()
        second=client.get('/api/music/recent?limit=30&offset=30&as_of=200').get_json()
        third=client.get('/api/music/recent?limit=30&offset=60&as_of=200').get_json()
        ids=[t['id'] for batch in (first,second,third) for t in batch['tracks']]
        self.assertEqual(len(ids),65);self.assertEqual(len(set(ids)),65)
        self.assertFalse(third['has_more']);self.assertEqual(len(third['tracks']),5)
        self.assertEqual(len(client.get('/api/music/recent?limit=10000').get_json()['tracks']),60)
        for query in ('offset=bad','limit=bad','as_of=NaN','as_of=-inf'):
            self.assertEqual(client.get('/api/music/recent?'+query).status_code,400)
        user['id']=2
        self.assertEqual([t['id'] for t in client.get('/api/music/recent').get_json()['tracks']],['r0'])
        user.clear()
        self.assertEqual(client.get('/api/music/recent').get_json()['tracks'],[])

    def test_home_has_seven_daily_and_decade_mixes_and_fifteen_recents(self):
        genres=['Dance','Pop','Electro','Rock','Classical','Jazz','Country']
        for decade,genre in zip(range(1950,2020,10),genres):
            for i in range(28):
                tid=f'{decade}-{i}'
                self.add(tid,name='Song '+tid,album='Album '+tid,data=tid.encode())
                self.c.execute("UPDATE tracks SET genre=?,year=?,has_cover=1 WHERE id=?",(genre,str(decade),tid))
                self.c.execute("INSERT INTO plays VALUES(1,?,?)",(tid,100+decade+i))
        self.c.execute("UPDATE tracks SET year='1960' WHERE id LIKE '1950-%' AND CAST(SUBSTR(id,6) AS INTEGER)>=6")
        self.c.commit();self.sync()
        app=Flask(__name__)
        with patch.object(music.threading.Thread,"start"),patch.object(music,"_artist_cache_load"):
            music.register_music_routes(app,current_user=lambda:{'id':1})
        # Keep all genre spelling identical to stored fixture tags.
        with patch.object(music,'_norm_genre',side_effect=lambda value:value):
            home=app.test_client().get('/api/music/home').get_json()
        self.assertEqual(len(home['daily_mixes']),7)
        self.assertEqual([m['kind'] for m in home['daily_mixes']],[f'daily{i}' for i in range(1,8)])
        self.assertEqual(len(home['decade_mixes']),7)
        self.assertEqual(len(home['recent']),15)
        self.assertEqual(len(home['recent'][6:]),9)
        tracks=app.test_client().get('/api/music/mix?kind=daily7&value=Country').get_json()
        self.assertTrue(tracks)

    @unittest.skipUnless(Path(music.FFMPEG).is_file(),"ffmpeg unavailable")
    def test_audio_packets_ignore_tags_but_preserve_different_recordings(self):
        base=self.audio/"tone.m4a"
        cmd=[music.FFMPEG,"-v","error","-f","lavfi","-i","sine=frequency=440:duration=1","-c:a","aac","-y",str(base)]
        subprocess.run(cmd,check=True,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        a=self.add("a",album="One",data=base.read_bytes())
        b=self.add("b",album="Two",data=base.read_bytes())
        # Actual containers remain m4a despite the fixture extension.
        from mutagen.mp4 import MP4
        for path,label in ((a,"first"),(b,"second")):
            m=MP4(str(path));m["\xa9nam"]=[label];m.save()
        self.sync()
        report=catalog.clean_duplicates(self.c,str(self.audio),music.FFMPEG,music._merge_key)
        self.assertEqual(report["removed"],1)

if __name__=="__main__":unittest.main(verbosity=2)

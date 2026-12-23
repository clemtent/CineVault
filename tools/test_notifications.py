"""Comptes et bibliothèques isolés : aucun import du serveur, aucun téléchargement."""
import json
from pathlib import Path
import sqlite3
import time
import sys
import unittest
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from flask import Flask, request
from notifications import NotificationStore, register
from notification_targets import resolve


class NotificationsTest(unittest.TestCase):
    def test_locked_optional_music_database_does_not_abort_startup_and_can_retry(self):
        with sqlite3.connect(self.music) as locked:
            locked.execute('BEGIN EXCLUSIVE')
            start=time.monotonic()
            store=NotificationStore(self.users,self.music)
            self.assertLess(time.monotonic()-start,1.)
            self.assertGreater(store._clips_retry_at,time.monotonic())
            self.assertFalse(store.install_clips())
            locked.rollback()
        store._clips_retry_at=0
        self.assertTrue(store.install_clips())
        with sqlite3.connect(self.music) as c:
            c.execute("INSERT INTO mv_requests VALUES(19,1,'pending','Clip après reprise','')")
        store.sync_clips(1)
        with store.connect() as c:
            self.assertTrue(c.execute("SELECT 1 FROM cv_notifications WHERE user_id=1 AND source='clip_request'").fetchone())

    def setUp(self):
        self.root = Path(__file__).resolve().parents[1]/"logs"/("notices-test-"+uuid.uuid4().hex)
        self.root.mkdir()
        self.users, self.music = self.root/"users.db", self.root/"music.db"
        with sqlite3.connect(self.users) as c:
            c.executescript("""CREATE TABLE users(id INTEGER PRIMARY KEY,username TEXT UNIQUE);
              INSERT INTO users VALUES(1,'alice'),(2,'bob'),(3,'admin');
              CREATE TABLE movie_requests(id INTEGER PRIMARY KEY,user_id INTEGER,media_type TEXT,tmdb_id INTEGER,
              season INTEGER,episode INTEGER,poster_path TEXT,year INTEGER,overview TEXT,status TEXT,title TEXT,admin_note TEXT);
              """)
        with sqlite3.connect(self.music) as c:
            c.executescript("""CREATE TABLE mv_requests(id INTEGER PRIMARY KEY,user_id INTEGER,status TEXT,query TEXT,note TEXT);
              CREATE TABLE videos(id TEXT,path TEXT,artist TEXT,title TEXT);
              CREATE TABLE tracks(id TEXT,path TEXT,title TEXT,artist TEXT,album TEXT,album_key TEXT,duration REAL,has_cover INTEGER);
              CREATE TABLE clip_src(yt_id TEXT,path TEXT);""")
        self.app=Flask(__name__)
        def user():
            uid=request.headers.get("X-Test-User")
            return {"id":int(uid),"is_admin":uid=="3"} if uid else None
        self.idx={"movie":{},"tv":{},"eps":{}}
        self.store=register(self.app,user,self.users,self.music,resolver=lambda u,n:resolve(u,n,library_index=lambda:self.idx,music_db=self.music,video_root=self.root/"youtube"))
        self.client=self.app.test_client()

    def call(self,path="",uid=1,method="GET",data=None):
        return self.client.open("/api/notifications"+path,method=method,headers={"X-Test-User":str(uid)} if uid else {},json=data)

    def movie(self,uid=1,status="pending",rid=1,kind="movie",season=0,episode=0):
        with sqlite3.connect(self.users) as c:
            c.execute("INSERT INTO movie_requests VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",(rid,uid,kind,100+rid,season,episode,"/p.jpg",2025,"Résumé",status,"Film personnel "+str(rid),""))

    def job(self,uid=1,kind="video",status="running",token="test",**fields):
        j={"_notice_owners":[uid],"_notice_token":token,"kind":kind,"status":status,"title":"Téléchargement personnel","pct":23,"phase":"en cours",**fields}
        self.store.job_event(j)
        return j

    def test_private_even_admin_and_no_cache(self):
        self.movie();self.movie(2,rid=2)
        a=self.call().json["items"][0];b=self.call(uid=2).json["items"][0]
        self.assertEqual(self.call(uid=3).json["items"],[])
        self.assertEqual(self.call(uid=None).status_code,401)
        self.assertEqual(self.call("?user_id=2").json["items"],[a])
        for uid in (2,3):
            self.assertEqual(self.call(f'/{a["id"]}/target',uid=uid).status_code,404)
            self.assertEqual(self.call(f'/{a["id"]}',uid=uid,method="DELETE").status_code,404)
            self.call("/read",uid=uid,method="POST",data={"ids":[a["id"]]})
        self.assertIsNone(self.store.item(1,a["id"])["read_at"])
        self.assertEqual(self.call().headers["Cache-Control"],"private, no-store")
        self.assertNotEqual(a["id"],b["id"])

    def test_requests_all_states_and_transactions(self):
        self.movie()
        for status in ("accepted","added","refused","not_found"):
            with sqlite3.connect(self.users) as c:c.execute("UPDATE movie_requests SET status=?,admin_note='Une note' WHERE id=1",(status,))
        states=[i["state"] for i in self.call().json["items"]]
        self.assertEqual(states,["not_found","refused","added","accepted","pending"])
        with sqlite3.connect(self.users) as c:
            c.execute("UPDATE movie_requests SET status='accepted' WHERE id=1");c.rollback()
        self.assertEqual(self.call().json["total"],5)
        rev=self.call().json["revision"]
        self.assertTrue(self.call(f"?revision={rev}").json["unchanged"])

    def test_clip_outbox_owner_dedup_and_refusal(self):
        with sqlite3.connect(self.music) as c:c.execute("INSERT INTO mv_requests VALUES(9,1,'pending','Artiste - Clip','')")
        self.assertEqual(self.call().json["total"],1)
        self.assertEqual(self.call(uid=2).json["total"],0)
        self.job(kind="clip",req_id=9)
        with sqlite3.connect(self.music) as c:c.execute("UPDATE mv_requests SET status='done' WHERE id=9")
        self.job(kind="clip",status="done",req_id=9,result="clip-id")
        done=self.call().json["items"]
        self.assertEqual(len(done),1);self.assertEqual(done[0]["target"]["result"],"clip-id")
        self.assertFalse(self.call().json["active"])
        with sqlite3.connect(self.music) as c:c.execute("INSERT INTO mv_requests VALUES(10,2,'pending','Autre clip','')")
        self.call(uid=2)
        with sqlite3.connect(self.music) as c:c.execute("UPDATE mv_requests SET status='refused' WHERE id=10")
        bob=self.call(uid=2).json
        self.assertEqual(bob["total"],1);self.assertEqual(bob["items"][0]["state"],"refused");self.assertFalse(bob["active"])

    def test_progress_subscribers_and_restarts(self):
        job=self.job()
        self.store.live=lambda uid,token:job if uid in job["_notice_owners"] else None
        item=self.call().json["items"][0]
        self.assertEqual(item["progress"]["pct"],23)
        job["_notice_owners"].append(2);self.store.job_event(job)
        self.assertEqual(self.call(uid=2).json["total"],1)
        job.update(status="done",result="result");self.store.job_event(job);self.store.job_event(job)
        for uid in (1,2):self.assertEqual(self.call(uid=uid).json["total"],1)
        self.job(token="unfinished")
        restarted=NotificationStore(self.users,self.music)
        self.assertEqual({i["state"] for i in restarted.snapshot(1)["items"]},{"done","interrupted"})
        self.assertEqual(self.call(uid=3).json["total"],0)

    def test_deleted_notices_stay_deleted_and_clear_has_ceiling(self):
        job=self.job(status="done");item=self.call().json["items"][0]
        self.call(f'/{item["id"]}',method="DELETE");self.store.job_event(job)
        self.assertEqual(self.call().json["total"],0)
        self.movie(rid=1);first=self.call().json["items"][0]["id"]
        self.movie(rid=2)
        self.assertEqual(self.call(method="DELETE",data={"through_id":first}).status_code,200)
        self.assertEqual(self.call().json["total"],1)
        self.assertEqual(NotificationStore(self.users,self.music).snapshot(1)["total"],1)

    def test_auto_service_ignored_and_names_supported(self):
        self.store.job_event({"kind":"video","status":"done","user":"auto-youtube","title":"Auto"})
        self.assertEqual(self.call().json["total"],0)
        self.store.job_event({"kind":"track","status":"done","user":"alice","title":"Ma musique"})
        self.assertEqual(self.call().json["items"][0]["target"]["kind"],"track")

    def test_youtube_auth_error_and_legacy_ansi_are_readable(self):
        error="\x1b[0;31mERROR:\x1b[0m [youtube] aV81SqB6HQg: Connectez-vous pour confirmer que vous n'êtes pas un robot"
        self.job(status="error",error=error,yt_id="aV81SqB6HQg")
        item=self.call().json["items"][0]
        self.assertEqual(item["state"],"auth_required")
        self.assertIn("session valide",item["body"])
        self.assertNotIn("\x1b",item["body"])
        with sqlite3.connect(self.users) as c:
            c.execute("UPDATE cv_notifications SET state='error',body=?,target=? WHERE id=?",(error,json.dumps({"kind":"youtube","yt_id":""}),item["id"]))
        self.assertEqual(self.call().json["items"][0]["state"],"auth_required")
        self.assertEqual(self.call().json["items"][0]["target"]["yt_id"],"aV81SqB6HQg")
        self.assertNotIn("\x1b",self.call(f'/{item["id"]}/target').json["notification"]["body"])

    def test_clear_all_includes_unloaded_pages_and_preserves_other_accounts(self):
        for rid in range(1,87):self.movie(rid=rid)
        self.movie(uid=2,rid=100)
        snapshot=self.call().json
        self.assertEqual(len(snapshot["items"]),40)
        ceiling=snapshot["items"][0]["id"]
        self.movie(rid=101)
        self.call(method="DELETE",data={"through_id":ceiling})
        self.assertEqual(self.call().json["total"],1)
        self.assertEqual(self.call(uid=2).json["total"],1)

    def test_targets_exact_media_and_episode(self):
        self.movie(kind="tv",season=2,episode=7)
        self.idx["tv"][101]="show-key";self.idx["eps"][(101,2)]={6}
        nid=self.call().json["items"][0]["id"]
        self.assertFalse(self.call(f"/{nid}/target").json["target"]["available"])
        self.idx["eps"][(101,2)].add(7)
        target=self.call(f"/{nid}/target").json["target"]
        self.assertEqual((target["show_key"],target["season"],target["episode"],target["available"]),("show-key",2,7,True))
        self.movie(rid=2,kind="tv",season=0,episode=3)
        self.idx["tv"][102]="show-special"
        special=self.call().json["items"][0]["id"]
        self.assertFalse(self.call(f"/{special}/target").json["target"]["available"])
        self.idx["eps"][(102,0)]={3}
        self.assertTrue(self.call(f"/{special}/target").json["target"]["available"])
        media=self.root/"track.m4a";media.write_bytes(b"fixture")
        with sqlite3.connect(self.music) as c:
            c.execute("INSERT INTO tracks VALUES(?,?,?,?,?,?,?,?)",("track-id",str(media),"Titre","Artiste","Album","album-key",234,1))
            c.execute("INSERT INTO videos VALUES(?,?,?,?)",("clip-id",str(media),"Artiste","Clip"))
            c.execute("INSERT INTO clip_src VALUES(?,?)",("abcdefghijk",str(media)))
        for kind, fields in (("track",{"result":"track-id"}),("clip",{"yt_id":"abcdefghijk"})):
            self.job(kind=kind,status="done",token=kind,**fields)
            nid=self.call().json["items"][0]["id"]
            self.assertTrue(self.call(f"/{nid}/target").json["target"]["available"])
        outside=self.root/"outside.mp4";outside.write_bytes(b"fixture")
        self.job(status="done",token="outside",result=str(outside))
        nid=self.call().json["items"][0]["id"]
        self.assertFalse(self.call(f"/{nid}/target").json["target"]["available"])
        youtube=self.root/"youtube";youtube.mkdir();video=youtube/"video.mp4";video.write_bytes(b"fixture")
        self.job(status="done",token="inside",result=str(video))
        nid=self.call().json["items"][0]["id"]
        self.assertEqual(self.call(f"/{nid}/target").json["target"]["file_path"],str(video))

    def test_pagination_and_validation(self):
        for i in range(1,46):self.movie(rid=i)
        d=self.call().json;self.assertEqual(len(d["items"]),40)
        self.assertEqual(len(self.call(f'?before={d["next_before"]}').json["items"]),5)
        for data in ([],{"through_id":True},{"ids":[False]},{"ids":[-1]}):self.assertEqual(self.call("/read",method="POST",data=data).status_code,400)
        self.assertEqual(self.call(method="DELETE",data={}).status_code,400)
        self.assertEqual(self.call("?before=oops").status_code,400)

    def test_real_queue_hooks_deduplicate_subscribers_and_cancel(self):
        from unittest.mock import patch
        import ytdl
        with patch.object(ytdl,"_jobs",[]), patch.object(ytdl,"_handlers",{"video":lambda j:None}), patch.object(ytdl,"_ensure_worker"), patch.object(ytdl,"_notice_callback",self.store.job_event):
            first=ytdl.submit("video",user="alice",notify_user_id=1,query="La même vidéo")
            second=ytdl.submit("video",user="bob",notify_user_id=2,query="La même vidéo")
            self.assertEqual(first["id"],second["id"])
            self.assertFalse(any(k.startswith("_") or k=="notify_user_id" for k in second))
            for uid in (1,2):self.assertEqual(self.store.snapshot(uid)["total"],1)
            self.assertTrue(ytdl.cancel(first["id"],user="alice"))
            for uid in (1,2):self.assertEqual([i["state"] for i in self.store.snapshot(uid)["items"]],["cancelled"])
            self.assertEqual(self.store.snapshot(3)["total"],0)
        with patch.object(ytdl,"_notice_callback",lambda job:self.assertTrue(ytdl._lock._is_owned())):
            ytdl._notify({})

    def test_real_worker_completion_and_not_found_are_persisted(self):
        from unittest.mock import Mock, patch
        import ytdl
        for state in ("done","not_found"):
            job={"id":1,"key":"key","_notice_owners":[1],"_notice_token":state,"kind":"video","status":"queued","title":"Vidéo","pct":0}
            def handler(j):
                if state=="not_found":raise ValueError("Aucune vidéo trouvée")
                j["result"]="fixture.mp4"
            wake=Mock();wake.wait.side_effect=StopIteration
            with patch.object(ytdl,"_jobs",[job]),patch.object(ytdl,"_handlers",{"video":handler}),patch.object(ytdl,"_wake",wake),patch.object(ytdl,"_notice_callback",self.store.job_event),patch("library_updates.bump"):
                with self.assertRaises(StopIteration):ytdl._loop(1)
            self.assertIn(state,[i["state"] for i in self.store.snapshot(1)["items"]])
        self.assertFalse(self.store.snapshot(1)["active"])


if __name__=="__main__":unittest.main()

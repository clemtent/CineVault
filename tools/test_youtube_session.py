"""Session et erreurs isolées : aucun compte réel, réseau ni import serveur."""
from contextlib import redirect_stderr
import io
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
import uuid

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from flask import Flask, request
import youtube_session as session
from download_errors import describe

COOKIES="# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tTRUE\t2100000000\tSID\tfixture-not-a-real-session\n"


class YoutubeSessionTest(unittest.TestCase):
    def setUp(self):
        self.root=Path(__file__).resolve().parents[1]/"logs"/("youtube-session-test-"+uuid.uuid4().hex)
        self.root.mkdir()
        self.file=self.root/"session.txt"
        self.config=patch.dict(os.environ,{"CV_YTDLP_COOKIEFILE":str(self.file)})
        self.config.start();self.addCleanup(self.config.stop)
        self.app=Flask(__name__);self.calls=[]
        session.register(self.app,lambda:request.headers.get("X-Test-User"),lambda u:u=="admin",lambda:self.calls.append(1) or 3)
        self.client=self.app.test_client()

    def call(self,method="GET",data=None,user="admin"):
        return self.client.open("/api/admin/youtube-session",method=method,json=data,headers={"X-Test-User":user})

    def test_admin_only_and_session_values_never_returned(self):
        for method in ("GET","POST","DELETE"):
            self.assertEqual(self.call(method,{"cookies":COOKIES},"member").status_code,403)
        self.assertFalse(self.call().json["configured"])
        result=self.call("POST",{"cookies":COOKIES})
        self.assertEqual(result.status_code,200)
        self.assertTrue(result.json["configured"])
        self.assertEqual(result.json["resumed"],3)
        self.assertNotIn("fixture-not-a-real-session",result.text)
        self.assertNotIn(str(self.file),result.text)
        self.assertEqual(result.headers["Cache-Control"],"private, no-store")
        self.assertEqual(session.options(),{"cookiefile":str(self.file)})
        self.assertFalse(self.call("DELETE").json["configured"])
        self.assertFalse(self.file.exists())

    def test_invalid_foreign_expired_and_oversized_export_keep_previous_session(self):
        self.call("POST",{"cookies":COOKIES});before=self.file.read_bytes()
        stderr=io.StringIO()
        with redirect_stderr(stderr):
            for content in (None,"bad\nsecret-value",COOKIES.replace(".youtube.com",".other.test"),COOKIES.replace("2100000000","100"),COOKIES.replace("2100000000","secret-value"),"x"*(session.MAX_BYTES+1)):
                self.assertEqual(self.call("POST",{"cookies":content}).status_code,400)
                self.assertEqual(self.file.read_bytes(),before)
        self.assertEqual(stderr.getvalue(),"")
        self.assertEqual(self.calls,[1])

    def test_error_messages_are_classified_and_idempotent(self):
        for message in ("\x1b[0;31mERROR:\x1b[0m [youtube] aV81SqB6HQg: Sign in to confirm you’re not a bot","Connectez-vous pour confirmer que vous n'êtes pas un robot"):
            info=describe(message)
            self.assertEqual(info["code"],"youtube_auth");self.assertFalse(info["retryable"])
            self.assertEqual(describe(info["message"]),info)
        limited=describe("HTTP Error 429: Too Many Requests")
        self.assertEqual(describe(limited["message"]),limited)
        self.assertEqual(describe("Aucune vidéo trouvée")["code"],"not_found")

    def test_session_options_still_use_highest_quality_and_subprocess(self):
        import ytdl
        session.save(COOKIES)
        opts=ytdl.base_opts()
        self.assertEqual(opts["cookiefile"],str(self.file));self.assertTrue(opts["no_color"])
        self.assertNotIn("fixture-not-a-real-session",str(opts))
        self.assertEqual(ytdl.YoutubeDL.__module__,"media_work")


if __name__=="__main__":unittest.main()

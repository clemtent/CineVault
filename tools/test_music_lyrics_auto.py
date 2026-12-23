"""Tests isolés : aucune base réelle, aucun import serveur, aucun modèle chargé."""
from contextlib import contextmanager,closing
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from app.core import music_lyrics_auto as auto
from app.core.music_lyrics_generate import measured_lines,align_known
from app.core.lyrics_timing import plain_lyrics,empty_lyrics


@contextmanager
def fake_lock(*args):yield True


class AutomaticLyricsTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='cv-lyrics-auto-')
        self.root=Path(self.temp.name);(self.root/'cache').mkdir()
        self.media=self.root/'song.mp3';self.media.write_bytes(b'audio fixture')
        self.track={'id':'song','path':str(self.media),'duration':20,'title':'Song','artist':'Artist','primary_artist':'Artist','album':'Album'}
        with closing(sqlite3.connect(self.root/'cache/music.db')) as db:
            db.execute('CREATE TABLE tracks(id,path,duration,title,artist,primary_artist,album)')
            db.execute('INSERT INTO tracks VALUES(:id,:path,:duration,:title,:artist,:primary_artist,:album)',self.track)
            db.commit()
        self.lock=patch('app.core.music_lyrics_alignment.LyricsAlignment._file_lock',fake_lock);self.lock.start()

    def tearDown(self):self.lock.stop();self.temp.cleanup()

    def result(self):
        return {'state':'ready','device':'cuda','payload':{'synced':True,'sync_level':'word','source':'local_gpu_transcription','estimated':True,'lines':[{'t':1,'end':2,'text':'Hello world','words':[{'text':'Hello','t':1,'end':1.4},{'text':'world','t':1.5,'end':2}]}]}}

    def test_idempotent_queue_empty_source_and_cache(self):
        auto.request(self.track,self.media,root=self.root)
        auto.request(self.track,self.media,empty_lyrics(),root=self.root)
        with auto.connection(self.root) as db:self.assertEqual(db.execute('SELECT COUNT(*) FROM jobs').fetchone()[0],1)
        self.assertEqual(auto.run_once(self.root,runner=lambda *_:self.result()),'ready')
        self.assertTrue(auto.get_cached(self.track,self.media,empty_lyrics(),root=self.root)['estimated'])
        self.assertFalse(auto.request(self.track,self.media,root=self.root)['pending'])

    def test_media_change_invalidates_cache(self):
        auto.request(self.track,self.media,root=self.root);auto.run_once(self.root,runner=lambda *_:self.result())
        self.media.write_bytes(b'changed audio')
        self.assertIsNone(auto.get_cached(self.track,self.media,root=self.root))
        self.assertTrue(auto.request(self.track,self.media,root=self.root)['pending'])

    def test_playback_preserves_queue(self):
        auto.request(self.track,self.media,root=self.root);auto.pause_for(root=self.root)
        self.assertEqual(auto.run_once(self.root,runner=lambda *_:self.fail('GPU démarré pendant lecture')),'playback')
        self.assertEqual(auto.status(self.root)['counts'],{'queued':1})

    def test_runtime_failure_is_bounded_and_retryable(self):
        auto.request(self.track,self.media,root=self.root)
        self.assertEqual(auto.run_once(self.root,runner=lambda *_:{'state':'failed'}),'deferred')
        with auto.connection(self.root) as db:
            db.execute('UPDATE jobs SET next_run=0,attempts=2')
        self.assertEqual(auto.run_once(self.root,runner=lambda *_:{'state':'failed'}),'needs_review')

    def test_known_text_not_replaced_on_partial_alignment(self):
        source=plain_lyrics('Texte exact d’origine')
        with patch.object(auto,'source_for',return_value=source):
            auto.request(self.track,self.media,source,root=self.root)
            self.assertEqual(auto.run_once(self.root,runner=lambda *_:{'state':'needs_review','reason':'known_text_alignment_incomplete'}),'needs_review')
        self.assertIsNone(auto.get_cached(self.track,self.media,source,root=self.root))

    def test_missing_track_does_not_starve_queue(self):
        auto.request(self.track,self.media,root=self.root)
        with closing(sqlite3.connect(self.root/'cache/music.db')) as db:
            db.execute('DELETE FROM tracks');db.commit()
        self.assertEqual(auto.run_once(self.root,runner=lambda *_:self.fail()),'missing')
        self.assertEqual(auto.status(self.root)['counts'],{'unsupported':1})

    def test_original_lyrics_are_skipped(self):
        with patch.object(auto,'source_for',return_value={'synced':True,'lines':[{'t':1,'text':'Original'}]}):
            self.assertEqual(auto.discover(self.root)['original'],1)
        self.assertEqual(auto.status(self.root)['counts'],{})

    def test_no_reliable_vocals_is_terminal_without_fake_lyrics(self):
        auto.request(self.track,self.media,root=self.root)
        self.assertEqual(auto.run_once(self.root,runner=lambda *_:{'state':'no_vocals','reason':'no_reliable_vocals'}),'no_vocals')
        self.assertIsNone(auto.get_cached(self.track,self.media,root=self.root))

    def test_source_words_must_all_have_real_intervals(self):
        auto.request(self.track,self.media,root=self.root)
        data=self.result();data['payload']['lines'][0]['words'].pop()
        self.assertEqual(auto.run_once(self.root,runner=lambda *_:data),'failed')

    def test_confidence_silence_repetition_and_bad_times(self):
        def segment(**kwargs):
            return {'no_speech_prob':.01,'avg_logprob':-.1,'compression_ratio':1,'words':[{'word':'Hello','start':1,'end':1.4,'probability':.9},{'word':'world','start':1.5,'end':2,'probability':.9}],**kwargs}
        self.assertEqual(len(measured_lines([segment()],20)),1)
        self.assertEqual(measured_lines([segment(no_speech_prob=.9)],20),[])
        self.assertEqual(measured_lines([segment(avg_logprob=-2)],20),[])
        self.assertEqual(measured_lines([segment(compression_ratio=4)],20),[])
        self.assertEqual(measured_lines([segment()],1),[])
        self.assertEqual(measured_lines([segment(words=[{'word':'Hello','start':1,'end':2,'probability':.01}])],20),[])

    def test_child_output_cannot_escape_duration_or_rewrite_known_words(self):
        payload=self.result()['payload'];self.assertTrue(auto.valid_payload(payload,self.track,None))
        payload['lines'][0]['words'][-1]['end']=1000
        self.assertFalse(auto.valid_payload(payload,self.track,None))
        payload=self.result()['payload'];payload['source']='local_gpu_alignment'
        self.assertFalse(auto.valid_payload(payload,self.track,plain_lyrics('A different original')))
        self.assertTrue(auto.valid_payload(payload,self.track,plain_lyrics('Hello world')))

    def test_unknown_duration_is_measured_from_audio_without_media_mutation(self):
        track={**self.track,'duration':0}
        self.assertTrue(auto.request(track,self.media,root=self.root)['pending'])
        payload=self.result()['payload']
        self.assertFalse(auto.valid_payload(payload,track,None))
        payload['duration']=20
        self.assertTrue(auto.valid_payload(payload,track,None))
        self.assertTrue(auto.request({**track,'duration':1000},self.media,root=self.root)['pending'])


if __name__=='__main__':unittest.main()

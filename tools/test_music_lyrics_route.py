"""Real lyric view/provider extracted by AST; temporary SQLite, no music import/GPU.

Run with ``python -m unittest tools.test_music_lyrics_route``. All media and
database paths are test-owned; source sidecars are parsed by the real parser.
"""
from __future__ import annotations

import ast
import copy
from pathlib import Path
import sqlite3
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock,patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from flask import Flask, jsonify
from app.core.lyrics_timing import (
    LyricsFormatError, empty_lyrics, parse_lrc, parse_ttml, plain_lyrics,
    read_sidecar_lyrics,
)
from app.core.music_lyrics_alignment import completion

TREE = ast.parse((ROOT / "music.py").read_text(encoding="utf-8"))
REGISTER = next(n for n in TREE.body if isinstance(n, ast.FunctionDef) and n.name == "register_music_routes")
VIEW = next(n for n in REGISTER.body if isinstance(n, ast.FunctionDef) and n.name == "_m_lyrics")
PROVIDER = next(n for n in TREE.body if isinstance(n, ast.FunctionDef) and n.name == "_lyrics_alignment_candidates")
LRC = "[00:01]One phrase\n[00:05]Next phrase"
ENHANCED = "[00:01]<00:01>One <00:02>phrase<00:04>"
TTML = '<tt><body><p begin="1s" end="5s"><span begin="1s" end="2s">One </span><span begin="2s" end="5s">phrase</span></p></body></tt>'


def compile_function(node, scope):
    module = ast.Module(body=[copy.deepcopy(node)], type_ignores=[])
    exec(compile(ast.fix_missing_locations(module), "<isolated music lyric function>", "exec"), scope)
    return scope[node.name]


class IsolatedFixture(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="cv-lyrics-route-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.database = self.root / "music.sqlite"
        self.media = self.root / "track.m4a"
        self.media.write_bytes(b"temporary media marker; never decoded")
        with sqlite3.connect(self.database) as c:
            c.execute("CREATE TABLE tracks (id TEXT PRIMARY KEY,path TEXT,title TEXT,primary_artist TEXT,artist TEXT,album TEXT,duration REAL)")
            c.execute("INSERT INTO tracks VALUES (?,?,?,?,?,?,?)", ("track", str(self.media), "Title", "Primary Singer", "Singer and Guest", "Album", 180))
        c.close()
        self.connections = []
        self.addCleanup(lambda: [c.close() for c in self.connections])
        self.connection_calls = []
        self.catalog = Mock(spec=["get_cached", "request"])
        self.catalog.get_cached.return_value = None
        self.catalog.request.return_value = False
        self.alignment = Mock(spec=["get_cached", "request", "completion"])
        self.alignment.completion.side_effect = completion
        self.alignment.get_cached.return_value = None
        self.alignment.request.return_value = {"state": "running", "pending": True, "alignment": "estimated"}
        self.reader = Mock(wraps=read_sidecar_lyrics)
        self.online = Mock(return_value="Static words\nAnother static line")
        self.automatic=Mock()
        self.automatic.get_cached.return_value=None
        self.automatic.source_for.return_value=None
        self.automatic.request.return_value={'state':'queued','pending':True,'completed':False,'retry_after':8}
        for name in ('get_cached','source_for','request'):
            replacement=patch('app.core.music_lyrics_auto.'+name,getattr(self.automatic,name))
            replacement.start();self.addCleanup(replacement.stop)
        self.scope = {
            "Path": Path, "jsonify": jsonify, "empty_lyrics": empty_lyrics,
            "plain_lyrics": plain_lyrics, "LyricsFormatError": LyricsFormatError,
            "read_sidecar_lyrics": self.reader, "_lyrics_catalog": self.catalog,
            "_lyrics_alignment": self.alignment, "_fallback_lyrics": self.online,
            "_path_of": Mock(side_effect=lambda tid: str(self.media) if tid == "track" else None),
            "_conn": Mock(side_effect=self.route_connection), "MUSIC_DB": self.database,
            "sqlite3": SimpleNamespace(connect=self.read_connection, Row=sqlite3.Row),
        }
        self.app = Flask(__name__)
        self.app.testing = True
        self.scope["app"] = self.app
        compile_function(VIEW, self.scope)
        self.client = self.app.test_client()
        self.provider = compile_function(PROVIDER, self.scope)

    def read_connection(self, database, *args, **kwargs):
        # Fail before opening any path if an extracted function escapes this test.
        self.assertEqual(database, self.database.as_uri() + "?mode=ro")
        self.assertTrue(kwargs.get("uri"))
        c = sqlite3.connect(database, *args, **kwargs)
        c.row_factory = sqlite3.Row
        self.connections.append(c)
        self.connection_calls.append((database, dict(kwargs)))
        return c

    def route_connection(self):
        return self.read_connection(self.database.as_uri() + "?mode=ro", uri=True)

    def local(self, suffix=".lrc", text=LRC):
        self.media.with_suffix(suffix).write_text(text, encoding="utf-8")
        return read_sidecar_lyrics(self.media)

    def get(self, tid="track"):
        before = self.database.read_bytes()
        response = self.client.get("/api/music/lyrics/" + tid)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(self.database.read_bytes(), before)
        return response.get_json()

    def assert_source_equal(self, data, expected):
        self.assertEqual({key: data[key] for key in expected}, expected)


class RouteTests(IsolatedFixture):
    def test_local_ttml_precedes_every_lookup_and_inference(self):
        expected = self.local(".ttml", TTML)
        self.local(".lrc", ENHANCED)
        self.catalog.get_cached.return_value = {"source": "must_not_win"}
        data = self.get(); self.assert_source_equal(data, expected)
        self.assertTrue(data['alignment_status']['completed'])
        self.scope["_conn"].assert_not_called()
        self.catalog.get_cached.assert_not_called()
        self.catalog.request.assert_not_called()
        self.alignment.get_cached.assert_not_called()
        self.alignment.request.assert_not_called()
        self.online.assert_not_called()

    def test_even_line_ttml_keeps_local_priority_and_requests_missing_word_timings(self):
        expected = self.local(".ttml", '<tt><body><p begin="1s" end="5s">One phrase</p></body></tt>')
        self.assertEqual(expected["sync_level"], "line")
        self.alignment.request.return_value["completed"] = False
        data = self.get(); self.assert_source_equal(data, expected)
        self.assertFalse(data['alignment_status']['completed'])
        self.assertEqual(data['alignment_status']['state'], 'running')
        self.assertTrue(data['alignment_pending'])
        self.alignment.request.assert_called_once()
        self.assertEqual(self.alignment.request.call_args.args[2], expected)
        self.catalog.get_cached.assert_not_called()

    def test_enhanced_lrc_keeps_genuine_word_timings_without_any_lookup(self):
        expected = self.local(text=ENHANCED)
        self.assertEqual(expected["sync_level"], "word")
        data = self.get(); self.assert_source_equal(data, expected)
        self.assertTrue(data['alignment_status']['completed'])
        self.catalog.get_cached.assert_not_called()
        self.alignment.request.assert_not_called()
        self.scope["_conn"].assert_not_called()

    def test_cached_community_words_precede_estimated_alignment(self):
        self.local()
        community = parse_ttml(TTML)
        community["source"] = "amll_community"
        self.catalog.get_cached.return_value = community
        self.alignment.get_cached.return_value = {"source": "must_not_win"}
        data = self.get(); self.assert_source_equal(data, community)
        self.assertTrue(data['alignment_status']['completed'])
        self.catalog.request.assert_not_called()
        self.alignment.get_cached.assert_not_called()
        self.alignment.request.assert_not_called()
        self.online.assert_not_called()

    def test_cached_estimate_keeps_provenance_and_avoids_reinference(self):
        self.local()
        aligned = parse_lrc(ENHANCED)
        aligned.update(source="local_alignment", alignment="estimated", confidence_calibrated=False,
                       alignment_confidence=.81, timing_provenance="local_audio_alignment")
        self.alignment.get_cached.return_value = aligned
        self.alignment.request.return_value = {"state": "ready", "pending": False, "completed": True,
                                               "aligned_lines": 1, "total_lines": 1, "passes": 1}
        self.catalog.request.return_value = True
        data = self.get()
        for key, value in aligned.items():
            self.assertEqual(data[key], value)
        self.assertTrue(data["rich_pending"])
        self.assertFalse(data["alignment_pending"])
        self.assertTrue(data["alignment_status"]["completed"])
        self.alignment.request.assert_called_once()
        self.online.assert_not_called()
        self.assertEqual(self.media.read_bytes(), b"temporary media marker; never decoded")
        self.assertEqual(self.media.with_suffix(".lrc").read_text(encoding="utf-8"), LRC)

    def test_local_lrc_stays_unchanged_while_both_lookups_are_pending(self):
        local = self.local()
        self.catalog.request.return_value = True
        data = self.get()
        self.assertEqual(data["lines"], local["lines"])
        self.assertEqual(data["sync_level"], "line")
        self.assertEqual(data["source"], "sidecar_lrc")
        self.assertTrue(data["rich_pending"])
        self.assertTrue(data["alignment_pending"])
        self.assertEqual(data["alignment_status"]["state"], "running")
        track = self.alignment.request.call_args.args[0]
        self.assertEqual(track["primary_artist"], "Primary Singer")
        self.assertEqual(self.alignment.request.call_args.args[1], str(self.media))
        self.assertEqual(self.alignment.request.call_args.args[2], local)
        self.assertTrue(all("words" not in row for row in data["lines"]))
        self.online.assert_not_called()

    def test_partial_cached_estimate_keeps_its_words_while_resuming_missing_lines(self):
        local = self.local()
        partial = copy.deepcopy(local)
        partial.update(source='local_alignment', alignment='estimated', sync_level='word', completed=False)
        partial['lines'][0]['words'] = [{'t': 1, 'end': 2, 'text': 'One'}, {'t': 2, 'end': 3, 'text': ' phrase'}]
        self.alignment.get_cached.return_value = partial
        self.alignment.request.return_value = {'state': 'partial', 'completed': False, 'pending': True,
            'aligned_lines': 1, 'total_lines': 2, 'passes': 1, 'planned_pass': 2}
        data = self.get()
        self.assert_source_equal(data, partial)
        self.assertTrue(data['alignment_pending'])
        self.assertFalse(data['alignment_status']['completed'])
        self.assertEqual(data['alignment_status']['aligned_lines'], 1)
        self.alignment.request.assert_called_once()
        self.assertEqual(self.media.with_suffix('.lrc').read_text(encoding='utf-8'), LRC)

    def test_disabled_alignment_keeps_usable_lrc_without_false_pending(self):
        self.local()
        self.alignment.request.return_value = {"state": "disabled", "pending": False, "reason": "runtime_missing"}
        data = self.get()
        self.assertFalse(data["alignment_pending"])
        self.assertEqual(data["alignment_status"]["reason"], "runtime_missing")
        self.assertEqual(data["sync_level"], "line")

    def test_online_plain_fallback_queues_gpu_without_blocking(self):
        data = self.get()
        self.assertEqual(data["sync_level"], "none")
        self.assertFalse(data["synced"])
        self.assertTrue(all(row["t"] == -1 and "words" not in row for row in data["lines"]))
        self.alignment.get_cached.assert_not_called()
        self.alignment.request.assert_not_called()
        self.online.assert_called_once_with("Primary Singer", "Title")
        self.automatic.request.assert_called_once()
        self.assertTrue(data['alignment_pending'])

    def test_plain_local_sidecar_queues_gpu_preserving_text(self):
        local = self.local(text="Static local text")
        data = self.get()
        self.assertEqual(data["lines"], local["lines"])
        self.assertFalse(data["synced"])
        self.alignment.get_cached.assert_not_called()
        self.alignment.request.assert_not_called()
        self.automatic.request.assert_called_once()
        self.assertTrue(data['alignment_pending'])

    def test_ready_generated_words_are_returned_without_changing_original_file(self):
        self.automatic.get_cached.return_value={'source':'local_gpu_transcription','estimated':True,'synced':True,'sync_level':'word','plain':'Measured words','lines':[{'t':1,'text':'Measured words','words':[{'t':1,'end':2,'text':'Measured'},{'t':2,'end':3,'text':'words'}]}]}
        self.automatic.request.return_value={'state':'ready','pending':False,'completed':True}
        before=self.media.read_bytes();data=self.get()
        self.assertEqual(data['source'],'local_gpu_transcription');self.assertTrue(data['estimated'])
        self.assertEqual(self.media.read_bytes(),before);self.assertFalse(data['alignment_pending'])

    def test_missing_media_avoids_database_network_and_inference(self):
        self.local()
        self.media.unlink()
        self.assertEqual(self.get(), empty_lyrics())
        self.assertEqual(self.get("unknown"), empty_lyrics())
        self.scope["_conn"].assert_not_called()
        self.catalog.get_cached.assert_not_called()
        self.alignment.request.assert_not_called()
        self.online.assert_not_called()

    def test_invalid_plain_fallback_returns_empty_without_inference(self):
        self.online.return_value = "\0invalid"
        self.assertEqual(self.get(), {**empty_lyrics(), "rich_pending": False,'alignment_pending':True,'alignment_status':self.automatic.request.return_value})
        self.alignment.request.assert_not_called()


class CandidateProviderTests(IsolatedFixture):
    def setUp(self):
        super().setUp()
        with sqlite3.connect(self.database) as c:
            c.execute("DELETE FROM tracks")
        c.close()

    def add_candidate(self, number, kind="line"):
        tid = f"{number:03}"
        media = self.root / (tid + ".m4a")
        media.write_bytes(b"test media, no decoder")
        if kind in ("line", "missing"):
            media.with_suffix(".lrc").write_text(LRC, encoding="utf-8")
        elif kind == "word":
            media.with_suffix(".lrc").write_text(ENHANCED, encoding="utf-8")
        elif kind == "ttml":
            media.with_suffix(".ttml").write_text(TTML, encoding="utf-8")
        elif kind == "plain":
            media.with_suffix(".lrc").write_text("Static words", encoding="utf-8")
        if kind == "missing":
            media.unlink()
        with sqlite3.connect(self.database) as c:
            c.execute("INSERT INTO tracks VALUES (?,?,?,?,?,?,?)", (tid, str(media), "Title " + tid, "Singer", "Singer", "Album", 100))
        c.close()

    def test_each_read_only_page_is_bounded_to_24_rows_and_cursor_progresses(self):
        for i in range(1, 31):
            self.add_candidate(i)
        before = self.database.read_bytes()
        first = self.provider()
        self.assertEqual(len(first["candidates"]), 24)
        self.assertEqual(self.reader.call_count, 24)
        self.assertEqual(first["cursor"], "024")
        self.assertFalse(first["done"])
        self.reader.reset_mock()
        second = self.provider(first["cursor"])
        self.assertEqual(len(second["candidates"]), 6)
        self.assertEqual(self.reader.call_count, 6)
        self.assertEqual(second["cursor"], "030")
        self.assertTrue(second["done"])
        self.assertEqual(self.database.read_bytes(), before)
        self.assertTrue(all(uri.endswith("?mode=ro") and options["uri"] and options["timeout"] == 5 for uri, options in self.connection_calls))
        self.alignment.request.assert_not_called()

    def test_no_eligible_rows_still_advance_cursor_to_completion(self):
        for i in range(1, 38):
            self.add_candidate(i, "plain" if i % 2 else "none")
        first = self.provider()
        self.assertEqual(first['cursor'], '024'); self.assertFalse(first['done']); self.assertEqual(first['candidates'], [])
        self.assertEqual(first['total'], 37); self.assertEqual(len(first['observed']), 24)
        self.assertTrue(all(item['state'] == 'needs_lyrics' for item in first['observed']))
        second = self.provider(first["cursor"])
        self.assertEqual(second['cursor'], '037'); self.assertTrue(second['done']); self.assertEqual(second['candidates'], [])
        self.assertEqual(len(second['observed']), 13)
        self.assertEqual(self.provider(second["cursor"])['observed'], [])
        self.alignment.request.assert_not_called()

    def test_community_word_skips_do_not_stall_cursor_or_hide_later_rows(self):
        for i in range(1, 51):
            self.add_candidate(i)
        self.catalog.get_cached.side_effect = lambda track: parse_ttml(TTML) if track["id"] < "049" else None
        first = self.provider()
        second = self.provider(first["cursor"])
        third = self.provider(second["cursor"])
        self.assertEqual((first["cursor"], second["cursor"], third["cursor"]), ("024", "048", "050"))
        self.assertEqual(first["candidates"], [])
        self.assertEqual(second["candidates"], [])
        self.assertEqual([row["track"]["id"] for row in third["candidates"]], ["049", "050"])
        self.assertTrue(third["done"])
        self.assertEqual(self.catalog.get_cached.call_count, 50)

    def test_word_sources_plain_and_absent_media_are_not_inference_candidates(self):
        for number, kind in enumerate(("line", "word", "ttml", "plain", "none", "missing"), 1):
            self.add_candidate(number, kind)
        data = self.provider()
        self.assertEqual([row["track"]["id"] for row in data["candidates"]], ["001"])
        self.assertEqual(data["cursor"], "006")
        self.assertTrue(data["done"])
        self.assertEqual(self.catalog.get_cached.call_count, 3)
        states = {item['id']: item['state'] for item in data['observed']}
        self.assertEqual(states['002'], 'completed'); self.assertEqual(states['003'], 'completed')
        self.assertEqual(states['004'], 'needs_lyrics'); self.assertEqual(states['005'], 'needs_lyrics')
        self.assertEqual(states['006'], 'unsupported')
        self.alignment.request.assert_not_called()

    def test_absent_database_returns_done_without_opening_any_connection(self):
        self.scope["MUSIC_DB"] = self.root / "absent.sqlite"
        self.assertEqual(self.provider("017"), {"cursor": "017", "done": True, "total": 0, "candidates": [], "observed": []})
        self.assertEqual(self.connection_calls, [])
        self.reader.assert_not_called()

    def test_partial_word_sources_are_candidates_without_being_called_completed(self):
        self.add_candidate(1, 'ttml')
        self.add_candidate(2, 'line')
        self.add_candidate(3, 'line')
        partial = parse_lrc(LRC)
        partial['sync_level'] = 'word'
        partial['lines'][0]['words'] = [{'t': 1, 'end': 2, 'text': 'One'}, {'t': 2, 'end': 3, 'text': ' phrase'}]
        local = self.root / '001.m4a'
        self.reader.side_effect = lambda path: partial if Path(path) == local else read_sidecar_lyrics(path)
        self.catalog.get_cached.side_effect = lambda track: partial if track['id'] == '002' else None
        expected_partial = copy.deepcopy(partial)
        data = self.provider()
        self.assertEqual([item['track']['id'] for item in data['candidates']], ['001', '002', '003'])
        self.assertEqual(data['observed'], [])
        self.assertEqual([item['lyrics'] for item in data['candidates'][:2]], [expected_partial, expected_partial])
        self.assertEqual(partial, expected_partial)
        self.assertEqual(data['total'], 3)

    def test_exact_inventory_lookup_reads_only_requested_new_track(self):
        for number in range(1, 31): self.add_candidate(number)
        data = self.provider({'track_id': '030'})
        self.assertEqual([item['track']['id'] for item in data['candidates']], ['030'])
        self.assertEqual(self.reader.call_count, 1)
        self.assertEqual(data['scanned'], 1); self.assertEqual(data['total'], 30)
        self.reader.reset_mock()
        self.assertEqual(self.provider({'track_id': 'absent'})['candidates'], [])
        self.reader.assert_not_called()
        self.assertEqual(self.provider({'track_id': 'x' * 201})['candidates'], [])


if __name__ == "__main__":
    unittest.main()

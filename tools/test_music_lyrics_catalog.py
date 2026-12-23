"""Isolated public-catalog tests. No real service, media or production DB is used."""
from __future__ import annotations

from concurrent.futures import wait
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.core import music_lyrics_catalog as catalog

FILE_A = "1707033916660-39523898-506d891b.ttml"
FILE_B = "1707033916661-39523898-506d891c.ttml"
TRACK = {"id": "local-md5", "title": "Étoile", "artist": "Artiste", "primary_artist": "Artiste", "album": "Album", "duration": 10}


def entry(file=FILE_A, title="Étoile", artist="Artiste", album="Album", duration=None, isrc=None):
    values = [["musicName", [title]], ["artists", [artist]], ["album", [album]], ["ttmlAuthorGithubLogin", ["Author-one"]]]
    if duration is not None:
        values.append(["duration_ms", [duration * 1000]])
    if isrc:
        values.append(["isrc", [isrc]])
    return {"metadata": values, "rawLyricFile": file}


def index(*entries):
    return "\n".join(json.dumps(value, ensure_ascii=False) for value in entries).encode("utf-8")


def ttml(end=6):
    return (f'<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1s" end="{end}s">'
            f'<span begin="0s" end="2s">Bonjour</span> <span begin="2s" end="{end - 1}s">monde</span>'
            '</p></div></body></tt>').encode("utf-8")


class CatalogTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="cv-catalog-test-")
        self.root = Path(self.temp.name) / "catalog"
        self.now = time.time()
        self.instances = []
        self.calls = []

    def tearDown(self):
        for instance in self.instances:
            if instance._executor:
                instance._executor.shutdown(wait=True)
        self.temp.cleanup()

    def instance(self, metadata=None, lyrics=None, fetcher=None, root=None):
        def fetch(url, limit):
            self.calls.append((url, limit))
            return metadata if url == catalog.INDEX_URL else lyrics
        value = catalog.LyricsCatalog(root or self.root, fetcher=fetcher or fetch, clock=lambda: self.now)
        self.instances.append(value)
        return value

    def drain(self, instance):
        with instance._lock:
            jobs = list(instance._pending.values())
        done, pending = wait(jobs, timeout=3)
        self.assertFalse(pending)
        for job in done:
            job.result()

    def test_import_and_reads_create_no_workers_or_folders(self):
        instance = self.instance()
        self.assertIsNone(catalog._catalog._executor)
        self.assertIsNone(instance._executor)
        self.assertIsNone(instance.get_cached(TRACK))
        self.assertEqual(instance.status(TRACK)["reason"], "not_requested")
        self.assertFalse(self.root.exists())
        self.assertFalse(instance.request({**TRACK, "duration": 0}))
        self.assertIsNone(instance._executor)

    def test_exact_normalized_metadata_yields_real_words_and_attribution(self):
        instance = self.instance(index(entry(duration=10)), ttml())
        self.assertTrue(instance.request({**TRACK, "title": "ETOILE!"}))
        self.drain(instance)
        result = instance.get_cached({**TRACK, "title": "ETOILE!"})
        self.assertEqual(result["source"], "amll_community")
        self.assertEqual(result["sync_level"], "word")
        self.assertEqual(len(result["lines"][0]["words"]), 2)
        self.assertEqual(result["license"], "CC0-1.0")
        self.assertEqual(result["catalog_match"]["duration"], "metadata")
        self.assertEqual(result["attribution"]["authors"][0]["url"], "https://github.com/Author-one")
        self.assertTrue(result["source_url"].endswith("/raw-lyrics/" + FILE_A))
        result["lines"].clear()
        self.assertTrue(instance.get_cached(TRACK)["lines"], "Callers cannot mutate the shared cache")
        self.assertFalse(instance.request(TRACK))
        self.assertEqual(len(self.calls), 2)

    def test_cache_survives_a_new_instance_without_network(self):
        instance = self.instance(index(entry()), ttml())
        instance.request(TRACK); self.drain(instance)
        second = self.instance(fetcher=lambda *_: self.fail("Offline cache must not fetch"))
        result = second.get_cached(TRACK)
        self.assertIsNotNone(result)
        self.assertEqual(result["catalog_match"]["duration"], "bounds_only")
        self.assertEqual(second.status(TRACK)["reason"], "available")

    def test_versions_are_never_removed_from_the_matching_key(self):
        instance = self.instance(index(entry(title="Étoile (Remix)")), ttml())
        instance.request(TRACK); self.drain(instance)
        self.assertIsNone(instance.get_cached(TRACK))
        self.assertEqual(instance.status(TRACK)["reason"], "not_found")
        self.assertEqual(len(self.calls), 1)
        for suffix in ("Live", "Remastered", "Acoustic", "Sped Up", "Radio Edit"):
            self.assertNotEqual(catalog._norm("Étoile " + suffix), catalog._norm("Étoile"))

    def test_historical_duplicate_submissions_are_ambiguous(self):
        instance = self.instance(index(entry(), entry(FILE_B)), ttml())
        instance.request(TRACK); self.drain(instance)
        self.assertEqual(instance.status(TRACK)["reason"], "ambiguous")
        self.assertEqual(len(self.calls), 1, "An ambiguous file must never be downloaded")

    def test_album_and_isrc_filter_versions_without_first_match_bias(self):
        instance = self.instance(index(entry(album="Other"), entry(FILE_B, isrc="CAAAA2600001", duration=10)), ttml())
        track = {**TRACK, "isrc": "CA-AAA-26-00001"}
        instance.request(track); self.drain(instance)
        self.assertTrue(instance.get_cached(track)["source_url"].endswith(FILE_B))
        mismatch = {**TRACK, "isrc": "CAZZZ2600001"}
        instance.request(mismatch); self.drain(instance)
        self.assertEqual(instance.status(mismatch)["reason"], "isrc_mismatch")
        wrong_album = {**TRACK, "album": "Not this version"}
        instance.request(wrong_album); self.drain(instance)
        self.assertEqual(instance.status(wrong_album)["reason"], "album_mismatch")

    def test_duration_metadata_is_strict_but_last_lyric_is_not_total_duration(self):
        instance = self.instance(index(entry(duration=30)), ttml())
        instance.request(TRACK); self.drain(instance)
        self.assertEqual(instance.status(TRACK)["reason"], "duration_mismatch")
        self.assertEqual(len(self.calls), 1)
        record = catalog._metadata(entry())
        result = instance._payload(record, ttml().decode(), {"duration": 200, "album": "album"})
        self.assertEqual(result["catalog_match"]["duration"], "bounds_only", "A long instrumental outro is not a timing error")
        bounds = self.instance(index(entry()), ttml(end=30), root=Path(self.temp.name) / "other")
        bounds.request(TRACK); self.drain(bounds)
        self.assertEqual(bounds.status(TRACK)["reason"], "duration_mismatch")

    def test_negative_results_are_cached_across_instances_and_expire(self):
        instance = self.instance(index(entry(title="Other song")), ttml())
        instance.request(TRACK); self.drain(instance)
        self.assertFalse(instance.request(TRACK))
        second = self.instance(index(entry(title="Other song")), ttml())
        self.assertFalse(second.request(TRACK))
        self.assertEqual(len(self.calls), 1)
        self.now += catalog.NEGATIVE_TTL + 1
        self.assertTrue(second.request(TRACK)); self.drain(second)
        self.assertEqual(len(self.calls), 2)

    def test_parser_upgrade_retries_only_old_invalid_ttml_then_keeps_the_new_result(self):
        old = self.instance(index(entry()), b'<not-ttml/>')
        old.request(TRACK); self.drain(old)
        path = next(self.root.glob('track-*.json'))
        saved = json.loads(path.read_text(encoding='utf-8'))
        self.assertEqual(saved['reason'], 'invalid_ttml')
        saved.pop('parser_revision')  # Existing production cache from the older parser.
        path.write_text(json.dumps(saved), encoding='utf-8')
        before = path.read_bytes()
        apple = b'<tt xmlns:itunes="http://itunes.apple.com/lyric-ttml-extensions"><body dur="10.000"><p begin="1.000" end="6.000"><span begin="1.000" end="3.000">Bonjour</span> <span begin="3.000" end="6.000">monde</span></p></body></tt>'
        upgraded = self.instance(index(entry()), apple)
        self.assertIsNone(upgraded.get_cached(TRACK))
        self.assertEqual(path.read_bytes(), before, 'Read-only cache inspection never deletes or edits the old negative')
        self.assertTrue(upgraded.request(TRACK)); self.drain(upgraded)
        payload = upgraded.get_cached(TRACK)
        self.assertEqual(payload['sync_level'], 'word')
        self.assertEqual([word['t'] for word in payload['lines'][0]['words']], [1, 3])
        self.assertEqual(json.loads(path.read_text(encoding='utf-8'))['parser_revision'], catalog.PARSER_REVISION)
        calls = len(self.calls)
        self.assertFalse(upgraded.request(TRACK))
        self.assertEqual(len(self.calls), calls)

    def test_still_invalid_source_is_retried_only_once_for_each_parser_revision(self):
        first = self.instance(index(entry()), b'<not-ttml/>')
        first.request(TRACK); self.drain(first)
        path = next(self.root.glob('track-*.json'))
        saved = json.loads(path.read_text(encoding='utf-8')); saved['parser_revision'] = catalog.PARSER_REVISION - 1
        path.write_text(json.dumps(saved), encoding='utf-8')
        second = self.instance(index(entry()), b'<not-ttml/>')
        self.assertTrue(second.request(TRACK)); self.drain(second)
        calls = len(self.calls)
        third = self.instance(index(entry()), b'<not-ttml/>')
        self.assertFalse(third.request(TRACK))
        self.assertEqual(third.status(TRACK)['reason'], 'invalid_ttml')
        self.assertEqual(len(self.calls), calls)

    def test_old_positive_payload_is_reparsed_from_source_without_refetching_or_writing(self):
        instance = self.instance(index(entry()), ttml())
        instance.request(TRACK); self.drain(instance)
        key = catalog._key(catalog._track(TRACK))
        instance._memory[key]['parser_revision'] = catalog.PARSER_REVISION - 1
        instance._memory[key]['payload']['lines'][0]['text'] = 'Old contaminated payload'
        files_before = {path.name: path.read_bytes() for path in self.root.glob('*.json')}
        calls = len(self.calls)
        result = instance.get_cached(TRACK)
        self.assertEqual(result['lines'][0]['text'], 'Bonjour monde')
        self.assertEqual(instance._memory[key]['parser_revision'], catalog.PARSER_REVISION)
        self.assertEqual({path.name: path.read_bytes() for path in self.root.glob('*.json')}, files_before)
        self.assertEqual(len(self.calls), calls)

    def test_valid_stale_index_is_used_during_outage_with_a_global_backoff(self):
        instance = self.instance(index(entry()), ttml())
        instance.request(TRACK); self.drain(instance)
        self.now += catalog.INDEX_TTL + 1
        for path in self.root.glob("track-*.json"):
            path.unlink()
        requests = []
        def outage(url, limit):
            requests.append(url)
            if url == catalog.INDEX_URL:
                raise OSError("offline metadata")
            return ttml()
        second = self.instance(fetcher=outage)
        second.request(TRACK); self.drain(second)
        self.assertIsNotNone(second.get_cached(TRACK))
        other = {**TRACK, "title": "Unlisted"}
        second.request(other); self.drain(second)
        self.assertEqual(requests.count(catalog.INDEX_URL), 1)

    def test_expired_stale_index_is_not_used_forever(self):
        instance = self.instance(index(entry()), ttml())
        instance.request(TRACK); self.drain(instance)
        self.now += catalog.INDEX_STALE + 1
        second = self.instance(fetcher=lambda *_: (_ for _ in ()).throw(OSError("offline")))
        unseen = {**TRACK, "title": "Étoile (Live)"}
        second.request(unseen); self.drain(second)
        self.assertIsNone(second.get_cached(unseen))
        self.assertEqual(second.status(unseen)["reason"], "network")

    def test_positive_ttml_survives_expiry_and_repository_disappearance(self):
        instance = self.instance(index(entry()), ttml())
        instance.request(TRACK); self.drain(instance)
        saved = {path.name: path.read_bytes() for path in self.root.glob("track-*.json")}
        self.now += catalog.POSITIVE_TTL * 20
        second = self.instance(fetcher=lambda *_: self.fail("An offline validated TTML must not need its upstream"))
        self.assertIsNotNone(second.get_cached(TRACK))
        self.assertTrue(second.status(TRACK)["available"])
        self.assertFalse(second.request(TRACK))
        second._prune()
        self.assertEqual(saved, {path.name: path.read_bytes() for path in self.root.glob("track-*.json")})

    def test_worker_is_single_flight_and_queue_is_bounded(self):
        gate, entered = threading.Event(), threading.Event()
        def blocking(url, limit):
            self.calls.append(url)
            if url == catalog.INDEX_URL:
                entered.set(); self.assertTrue(gate.wait(2)); return index(entry())
            return ttml()
        instance = self.instance(fetcher=blocking)
        try:
            self.assertTrue(instance.request(TRACK)); self.assertTrue(entered.wait(1))
            for _ in range(10):
                self.assertTrue(instance.request(TRACK))
            for number in range(catalog.MAX_PENDING - 1):
                self.assertTrue(instance.request({**TRACK, "title": "Queued " + str(number)}))
            self.assertFalse(instance.request({**TRACK, "title": "Overflow"}))
            self.assertEqual(instance.status()["pending"], catalog.MAX_PENDING)
            self.assertEqual(len(self.calls), 1)
        finally:
            gate.set()
        self.drain(instance)
        self.assertEqual(self.calls.count(catalog.INDEX_URL), 1)

    def test_raw_paths_are_exact_and_xml_entities_are_rejected(self):
        self.assertIsNotNone(catalog._metadata(entry(file="1734019919000-177028641-25ctfwny.ttml")), "Upstream random IDs are alphanumeric, not only hex")
        bad = entry(file="../outside.ttml")
        instance = self.instance(index(bad, entry()), b'<!DOCTYPE tt [<!ENTITY x SYSTEM "file:///never-read">]><tt>&x;</tt>')
        instance.request(TRACK); self.drain(instance)
        self.assertIsNone(instance.get_cached(TRACK))
        self.assertEqual(instance.status(TRACK)["reason"], "invalid_ttml")
        self.assertEqual(self.calls[-1][0], catalog.RAW_BASE + "raw-lyrics/" + FILE_A)
        for url in ("https://example.com/", catalog.RAW_BASE + "raw-lyrics/../secret", catalog.RAW_BASE + "raw-lyrics/" + FILE_A + "?x=1", catalog.INDEX_URL.replace("https:", "http:")):
            with self.assertRaises(catalog.CatalogError), mock.patch.object(catalog.urllib.request, "build_opener", side_effect=AssertionError("Network must not start")):
                catalog._fetch(url, 100)

    def test_oversized_responses_are_bounded_and_redirects_disabled(self):
        class Response(io.BytesIO):
            status = 200
            headers = {}
        opener = mock.Mock()
        opener.open.return_value = Response(b"x" * 50)
        with mock.patch.object(catalog.urllib.request, "build_opener", return_value=opener):
            with self.assertRaises(catalog.CatalogError):
                catalog._fetch(catalog.INDEX_URL, 16)
        self.assertEqual(opener.open.call_args.kwargs["timeout"], 12)
        self.assertIsNone(catalog._NoRedirect().redirect_request(None, None, 302, "", {}, "https://elsewhere.test"))

    def test_cache_budget_only_prunes_owned_files(self):
        self.root.mkdir()
        foreign = self.root / "keep-me.json"; foreign.write_text("important")
        folder = self.root / "unrelated"; folder.mkdir()
        index_file = self.root / "index.json"; index_file.write_text("metadata")
        own = []
        for number in range(4):
            path = self.root / ("track-" + str(number) * 64 + ".json")
            path.write_bytes(b"x" * 100); os.utime(path, (self.now + number, self.now + number)); own.append(path)
        instance = self.instance()
        with mock.patch.object(catalog, "MAX_ENTRIES", 2), mock.patch.object(catalog, "MAX_CACHE_BYTES", 210):
            instance._prune()
        self.assertEqual(sum(path.exists() for path in own), 2)
        self.assertTrue(foreign.exists()); self.assertTrue(folder.is_dir()); self.assertTrue(index_file.exists())

    def test_symlink_cache_is_never_written_or_followed(self):
        outside = Path(self.temp.name) / "outside"; outside.mkdir()
        try:
            self.root.symlink_to(outside, target_is_directory=True)
        except (OSError, NotImplementedError):
            self.skipTest("OS does not allow test symlinks")
        instance = self.instance()
        self.assertFalse(instance._safe_root(create=True))
        instance._write("index.json", {"x": 1}, 100)
        self.assertEqual(list(outside.iterdir()), [])


if __name__ == "__main__":
    unittest.main()

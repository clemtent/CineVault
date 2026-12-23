"""Isolated autosync orchestration tests. Never starts inference or a real server."""
from __future__ import annotations

import copy
import gzip
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

from app.core import music_lyrics_alignment as align


class AutosyncTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='cv-autosync-test-')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name).resolve()
        self.project = self.base / 'project'
        (self.project / 'app/data').mkdir(parents=True)
        self.cache = self.base / 'lyrics-timing'
        self.runtime, self.model = self.base / 'runtime', self.base / 'model'
        self.runtime.mkdir(); self.model.mkdir()
        self.config = {'version': 1, 'enabled': True, 'cache_root': str(self.cache), 'runtime_path': str(self.runtime), 'model_path': str(self.model)}
        (self.project / 'app/data/music_lyrics_alignment.json').write_text(json.dumps(self.config), encoding='utf-8')
        self.now = time.time()
        self.calls = []
        self.logs = []
        self.track, self.media, self.source = self.fixture('A')

    def fixture(self, name):
        path = self.base / (name + '.mp3')
        path.write_bytes(b'Fixture media, never decoded')
        track = {'id': name, 'path': str(path), 'title': 'Fixture', 'artist': 'Test', 'duration': 10, 'lang': 'fr'}
        source = {'source': 'sidecar_lrc', 'sync_level': 'line', 'synced': True, 'lrc': '[00:01]Bonjour monde', 'lines': [
            {'t': 0, 'end': 1, 'text': ''}, {'t': 1, 'end': 4, 'text': 'Bonjour monde'}, {'t': 5, 'end': 9, 'text': 'Oh, lumière.'}]}
        return track, str(path), source

    def success(self, job):
        self.calls.append(job['track']['id'])
        lines = copy.deepcopy(job['source']['lines'])
        for line in lines:
            words = line['text'].split()
            if words:
                line['words'] = [{'t': line['t'] + i * .4, 'end': line['t'] + i * .4 + .3, 'text': (' ' if i else '') + word} for i, word in enumerate(words)]
        return {'ok': True, 'state': 'ready', 'lines': lines, 'accepted_lines': 999999}

    def instance(self, runner=None, busy=None, provider=None):
        return align.LyricsAlignment(self.project, runner=runner or self.success, clock=lambda: self.now, busy=busy, candidate_provider=provider,
                                     logger=self.logs.append)

    def request(self, service, fixture=None, **kwargs):
        return service.request(*(fixture or (self.track, self.media, self.source)), **kwargs)

    def test_import_and_absent_or_disabled_config_are_inert(self):
        self.assertIsNone(align._service)
        absent = align.LyricsAlignment(self.base / 'missing')
        self.assertFalse(absent.start())
        self.assertEqual(self.request(absent)['state'], 'disabled')
        self.assertIsNone(absent.get_cached(self.track, self.media, self.source))
        self.assertFalse(self.cache.exists())
        self.config['enabled'] = False
        (self.project / 'app/data/music_lyrics_alignment.json').write_text(json.dumps(self.config))
        self.assertFalse(self.instance().start())
        self.assertFalse(self.cache.exists())

    def test_blank_lrc_boundaries_are_kept_and_cache_is_compressed_and_persistent(self):
        service = self.instance()
        self.assertTrue(self.request(service)['pending'])
        self.assertTrue(service.run_once())
        payload = service.get_cached(self.track, self.media, self.source)
        self.assertEqual(payload['lines'][0], self.source['lines'][0])
        self.assertEqual(payload['alignment'], 'estimated')
        self.assertFalse(payload['confidence_calibrated'])
        self.assertEqual(payload['alignment_metrics']['accepted_lines'], 2)
        self.assertEqual(payload['alignment_metrics']['word_count'], 4)
        self.assertEqual([row['text'] for row in payload['lines']], [row['text'] for row in self.source['lines']])
        self.assertTrue(next(self.cache.glob('entry-*.json.gz')).read_bytes().startswith(b'\x1f\x8b'))
        payload['lines'][1]['text'] = 'Caller mutation'
        second = self.instance(runner=lambda _: self.fail('Cached result must not infer'))
        self.assertEqual(second.get_cached(self.track, self.media, self.source)['lines'][1]['text'], 'Bonjour monde')
        self.assertEqual(self.request(second)['state'], 'ready')
        self.assertEqual(self.calls, ['A'])

    def test_fingerprint_invalidates_media_source_duration_but_keeps_completed_across_methods(self):
        service = self.instance(); self.request(service); self.assertTrue(service.run_once())
        self.assertIsNotNone(service.get_cached(self.track, self.media, self.source))
        changed = copy.deepcopy(self.source); changed['lines'][1]['text'] = 'Texte changé'
        self.assertIsNone(service.get_cached(self.track, self.media, changed))
        changed = copy.deepcopy(self.source); changed['lines'][1]['t'] = 1.1
        self.assertIsNone(service.get_cached(self.track, self.media, changed))
        self.assertIsNone(service.get_cached({**self.track, 'duration': 11}, self.media, self.source))
        key = service._job(self.track, self.media, self.source)['key']
        with mock.patch.object(align, 'ENGINE_REVISION', 'next-engine'):
            self.assertEqual(service._job(self.track, self.media, self.source)['key'], key)
            self.assertIsNotNone(service.get_cached(self.track, self.media, self.source))
            self.assertTrue(self.request(service)['completed'])
            self.assertFalse(self.request(service)['pending'])
        info = Path(self.media).stat(); os.utime(self.media, ns=(info.st_atime_ns, info.st_mtime_ns + 1000000))
        self.assertIsNone(service.get_cached(self.track, self.media, self.source))

    def test_word_sources_and_unsupported_duration_never_queue(self):
        service = self.instance(); words = {**self.source, 'sync_level': 'word', 'lines': self.success(service._job(self.track, self.media, self.source))['lines']}
        self.assertFalse(service.request(self.track, self.media, words)['pending'])
        self.assertFalse(service.request({**self.track, 'duration': 901}, self.media, self.source)['pending'])
        self.assertFalse(self.cache.exists())

    def test_validation_keeps_failed_lines_and_rejects_text_time_overlap_or_missing_words(self):
        service = self.instance(); job = service._job(self.track, self.media, self.source)
        good = self.success(job)
        mutations = [lambda row: row.update(text='Other text'),
                     lambda row: row['words'][0].update(text='Invented'),
                     lambda row: row['words'][0].update(t=float('nan')),
                     lambda row: row['words'][0].update(t=-1),
                     lambda row: row['words'][0].update(end=999),
                     lambda row: row['words'][1].update(t=row['words'][0]['t']),
                     lambda row: row['words'].pop()]
        for mutate in mutations:
            result = copy.deepcopy(good); mutate(result['lines'][1])
            checked = service._validate(job, result)
            self.assertEqual(checked['lines'][1], self.source['lines'][1])
            self.assertEqual(checked['alignment_metrics']['accepted_lines'], 1)
        result = copy.deepcopy(good); result['lines'][1]['role'] = 'background'
        self.assertNotIn('role', service._validate(job, result)['lines'][1])
        result = copy.deepcopy(good); result['lines'][1]['words'][0]['t'] = .6
        self.assertEqual(service._validate(job, result)['lines'][1]['t'], .6)

    def test_no_quality_is_bounded_needs_review_and_never_changes_original(self):
        original = copy.deepcopy(self.source)
        service = self.instance(runner=lambda job: {'ok': True, 'state': 'ready', 'lines': copy.deepcopy(job['source']['lines'])})
        self.request(service); self.assertFalse(service.run_once())
        self.assertEqual(self.source, original)
        self.assertIsNone(service.get_cached(self.track, self.media, self.source))
        self.assertTrue(self.request(service)['pending'])
        for _ in range(align.MAX_PASSES - 1):
            self.now += align.BACKGROUND_INTERVAL + 1; self.assertFalse(service.run_once())
        state = self.request(service); self.assertEqual(state['state'], 'needs_review'); self.assertFalse(state['pending'])
        self.assertFalse(state['completed'])
        self.now += 7 * 86400 + 1; self.assertTrue(self.request(service)['pending'])
        with mock.patch.object(align, 'ENGINE_REVISION', 'new-measured-method'):
            self.assertTrue(self.request(service)['pending'])

    def test_busy_callback_and_busy_result_keep_pending_until_retry_succeeds(self):
        busy = [True]
        service = self.instance(busy=lambda: busy[0]); self.request(service)
        self.assertFalse(service.run_once()); self.assertEqual(self.calls, [])
        self.assertTrue(self.request(service)['pending'])
        busy[0] = False; self.now += 21; self.assertTrue(service.run_once())
        track, media, lyrics = self.fixture('B'); service.runner = lambda _: {'ok': False, 'state': 'busy'}
        service.request(track, media, lyrics); self.assertFalse(service.run_once())
        self.assertTrue(service.request(track, media, lyrics)['pending'])
        self.now += 61; service.runner = self.success; self.assertTrue(service.run_once())

    def test_timeout_and_worker_failure_have_short_backoff_with_bounded_retries(self):
        def timeout(_): raise subprocess.TimeoutExpired('fixture', align.TIMEOUT)
        service = self.instance(runner=timeout); self.request(service)
        for attempt in range(3):
            self.assertFalse(service.run_once())
            state = self.request(service)
            self.assertEqual(state['pending'], attempt < 2)
            self.now += 61 * (attempt + 1)
        self.assertLess(state['retry_after'], 301)
        self.assertEqual(service.status()['reason'], 'timeout')

    def test_priority_queue_is_bounded_and_new_listening_precedes_background(self):
        service = self.instance(); background = self.fixture('background')
        self.request(service, background, priority=False)
        for number in range(align.MAX_PRIORITY):
            self.now += 1; self.request(service, self.fixture('P' + str(number)))
        extra = self.request(service, self.fixture('Overflow'))
        self.assertTrue(extra['pending']); self.assertEqual(extra['reason'], 'queue_full')
        self.assertEqual(service.status()['pending'], align.MAX_PRIORITY + 1)
        self.assertTrue(service.run_once()); self.assertEqual(self.calls, ['P15'])

    def test_native_or_invalid_worker_failure_is_not_negative_quality_and_is_sanitized(self):
        for result in ({'ok': False, 'state': 'failed', 'reason': 'native_unavailable'},
                       {'ok': False, 'state': 'rejected', 'reason': 'unexpected_state'},
                       {'ok': False, 'state': 'failed', 'reason': 'C:\\private\\model.dll'}, None):
            fixture = self.fixture('Failure' + str(len(list(self.base.glob('Failure*.mp3')))))
            service = self.instance(runner=lambda _, value=result: value)
            self.request(service, fixture); self.assertFalse(service.run_once())
            state = self.request(service, fixture)
            self.assertTrue(state['pending'])
            entry = service._read_entry(service._job(*fixture)['key'])
            self.assertEqual(entry['state'], 'failed')
            self.assertLessEqual(entry['expires'] - self.now, 300)
            self.assertNotIn('private', json.dumps(entry))
            self.now += 301

    def test_restart_recovers_running_journal_and_os_lock_prevents_second_process(self):
        first = self.instance(); self.request(first)
        with first._file_lock('.queue.lock') as lock:
            self.assertTrue(lock); first._load_queue()['jobs'][0]['state'] = 'running'; first._save_queue()
        second = self.instance()
        code = "from app.core.music_lyrics_alignment import LyricsAlignment; import sys; x=LyricsAlignment(sys.argv[1]); ctx=x._file_lock('.inference.lock'); acquired=ctx.__enter__(); print(int(acquired)); ctx.__exit__(None,None,None)"
        with first._file_lock('.inference.lock') as lock:
            self.assertTrue(lock)
            child = subprocess.run([sys.executable, '-c', code, str(self.project)], capture_output=True, text=True, timeout=10)
            self.assertEqual(child.returncode, 0, child.stderr)
            self.assertEqual(child.stdout.strip(), '0')
            self.assertFalse(second.run_once())
        self.assertTrue(second.run_once()); self.assertEqual(self.calls, ['A'])

    def test_crash_after_commit_or_last_attempt_does_not_infer_again(self):
        service = self.instance(); self.request(service)
        job = copy.deepcopy(service._queue['jobs'][0])
        payload = service._validate(job, self.success(job))
        service._write_entry(job, 'ready', 'aligned', payload)
        self.calls.clear()
        self.assertFalse(service.run_once())
        self.assertEqual(service.status()['pending'], 0)
        self.assertEqual(self.calls, [])
        fixture = self.fixture('Exhausted'); self.request(service, fixture)
        with service._file_lock('.queue.lock') as lock:
            self.assertTrue(lock)
            queued = service._load_queue()['jobs'][0]
            queued.update(state='running', attempts=3); service._save_queue()
        self.assertFalse(service.run_once())
        self.assertEqual(service.status()['pending'], 0)
        self.assertEqual(self.calls, [])
        self.assertEqual(service.request(*fixture)['reason'], 'retry_limit')

    def test_windows_job_object_reaps_child_when_owner_handle_closes(self):
        if os.name != 'nt': self.skipTest('Windows Job Object contract')
        import ctypes
        from ctypes import wintypes
        process = subprocess.Popen([sys.executable, '-c', 'import sys; sys.stdin.buffer.read()'],
                                   stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                   creationflags=subprocess.CREATE_NO_WINDOW)
        try:
            handle = align.LyricsAlignment._kill_on_close(process)
            self.assertIsNotNone(handle)
            ctypes.windll.kernel32.CloseHandle(wintypes.HANDLE(handle))
            self.assertIsNotNone(process.wait(timeout=10))
        finally:
            if process.poll() is None: process.kill(); process.wait(timeout=10)
            process.stdin.close()

    def test_media_changed_during_inference_is_not_committed(self):
        def change(job):
            result = self.success(job)
            info = Path(self.media).stat()
            os.utime(self.media, ns=(info.st_atime_ns, info.st_mtime_ns + 1000000))
            return result
        service = self.instance(runner=change); self.request(service)
        self.assertFalse(service.run_once())
        self.assertEqual(list(self.cache.glob('entry-*.json.gz')), [])
        self.assertEqual(service.status()['pending'], 0)
        self.assertTrue(self.request(service)['pending'])

    def test_gzip_bomb_and_corrupt_cache_are_bounded_and_can_be_regenerated(self):
        service = self.instance(); job = service._job(self.track, self.media, self.source)
        self.assertTrue(service._safe_root(create=True))
        path = self.cache / ('entry-' + job['key'] + '.json.gz')
        path.write_bytes(gzip.compress(b'x' * (align.MAX_PAYLOAD + 1)))
        self.assertIsNone(service.get_cached(self.track, self.media, self.source))
        path.write_bytes(b'not gzip')
        self.assertIsNone(service.get_cached(self.track, self.media, self.source))
        self.assertTrue(self.request(service)['pending']); self.assertTrue(service.run_once())
        saved = json.loads(gzip.decompress(path.read_bytes())); saved['payload']['lines'][1]['text'] = 'Corrupted words'
        path.write_bytes(gzip.compress(json.dumps(saved).encode()))
        self.assertIsNone(service.get_cached(self.track, self.media, self.source))
        self.assertTrue(self.request(service)['pending'])

    def test_ready_cache_checksum_detects_erased_words_and_valid_looking_time_changes(self):
        service = self.instance(); self.request(service); self.assertTrue(service.run_once())
        job = service._job(self.track, self.media, self.source)
        path = self.cache / ('entry-' + job['key'] + '.json.gz')
        original = json.loads(gzip.decompress(path.read_bytes()))
        self.assertEqual(original['payload_sha256'], service._payload_digest(original['payload']))
        for change in (lambda row: row.pop('words'), lambda row: row['words'][0].update(end=1.2)):
            altered = copy.deepcopy(original); change(altered['payload']['lines'][1])
            path.write_bytes(gzip.compress(json.dumps(altered).encode()))
            self.assertIsNone(service.get_cached(self.track, self.media, self.source))
        path.write_bytes(gzip.compress(json.dumps(original).encode()))
        self.assertEqual(service.get_cached(self.track, self.media, self.source)['alignment_metrics'], original['payload']['alignment_metrics'])

    def test_cache_budget_preserves_unknown_files_and_refuses_foreign_owner(self):
        service = self.instance(); self.request(service); service.run_once()
        foreign = self.cache / 'user-document.txt'; foreign.write_text('keep')
        for number in range(4):
            path = self.cache / ('entry-' + str(number) * 64 + '.json.gz'); path.write_bytes(b'x' * 100)
        with mock.patch.object(align, 'MAX_ENTRIES', 2), mock.patch.object(align, 'MAX_CACHE_BYTES', 1000): service._prune()
        self.assertLessEqual(len(list(self.cache.glob('entry-*.json.gz'))), 2)
        self.assertEqual(foreign.read_text(), 'keep')
        marker = self.cache / align.MARKER; old = json.loads(marker.read_text()); old['owner'] = 'foreign'; marker.write_text(json.dumps(old))
        self.assertFalse(service._safe_root(create=True))
        self.assertFalse(self.request(service)['pending'])

    def test_symlink_write_root_is_refused(self):
        target = self.base / 'outside'; target.mkdir()
        try: self.cache.symlink_to(target, target_is_directory=True)
        except OSError: self.skipTest('Symlink privilege not available')
        service = self.instance(); self.assertFalse(self.request(service)['pending'])
        self.assertEqual(list(target.iterdir()), [])

    def test_backfill_runs_daytime_throttled_and_advances_only_selected_candidate(self):
        self.now = time.mktime((2026, 10, 16, 12, 0, 0, 0, 0, -1))
        candidates = [self.fixture('N1'), self.fixture('N2')]
        calls = []
        def provider(cursor):
            calls.append(cursor)
            return {'cursor': 'N2', 'done': True, 'candidates': [{'track': t, 'media': m, 'lyrics': l} for t, m, l in candidates]}
        service = self.instance(provider=provider); service._backfill()
        self.assertEqual(calls, ['']); self.assertEqual(service._queue['cursor'], 'N1')
        self.assertEqual(service.status()['pending'], 1)
        service._backfill(); self.assertEqual(len(calls), 1)
        self.assertTrue(service.run_once()); self.now += 61; service._backfill()
        self.assertEqual(service._queue['cursor'], 'N2')
        self.assertTrue(service.run_once())
        self.request(service); self.now += align.BACKGROUND_INTERVAL - 1; service._backfill(); self.assertEqual(len(calls), 2)
        self.now += 2; service._backfill(); self.assertEqual(len(calls), 3)

    def test_inference_contract_uses_python_and_isolated_package_paths_without_a_shell(self):
        service = self.instance(); script = self.project / 'app/core/music_lyrics_infer.py'; script.parent.mkdir(parents=True, exist_ok=True); script.write_text('# fixture, never executed')
        job = service._job(self.track, self.media, self.source)
        process = mock.Mock(); process.communicate.return_value = (json.dumps(self.success(job)).encode(), None); process.returncode = 0
        with mock.patch.object(align.subprocess, 'Popen', return_value=process) as spawn, mock.patch.object(service, '_kill_on_close', return_value=None):
            result = service._subprocess(job)
        self.assertTrue(result['ok']); self.assertEqual(spawn.call_args.args[0], [sys.executable, str(script)])
        self.assertNotIn('shell', spawn.call_args.kwargs)
        message = json.loads(process.communicate.call_args.args[0]); self.assertEqual(message['runtime_path'], str(self.runtime)); self.assertEqual(message['model_path'], str(self.model))
        self.assertEqual(process.communicate.call_args.kwargs['timeout'], 240)
        self.assertFalse(any(key in json.dumps(service.status()) for key in ('cache_root', 'model_path', str(self.media))))

    def test_completion_counts_only_fully_timed_lexical_lines(self):
        payload = {'lines': [{'t': 0, 'text': '♫'}, {'t': 1, 'text': ''},
                             {'t': 2, 'text': 'Oh lumière', 'words': [{'t': 2, 'end': 3, 'text': 'Oh'}]}]}
        progress = align.completion(payload)
        self.assertFalse(progress['complete']); self.assertEqual(progress['total_lines'], 1)
        self.assertEqual(progress['missing_indices'], [2]); self.assertEqual(progress['aligned_lines'], 0)
        payload['lines'][2]['words'].append({'t': 3, 'end': 4, 'text': ' lumière'})
        self.assertTrue(align.completion(payload)['complete'])
        payload['lines'].append({'t': 4, 'text': 'Ah', 'role': 'background'})
        self.assertFalse(align.completion(payload)['complete'])
        self.assertFalse(align.completion({'lines': []})['complete'])

    def test_partial_pass_seeds_exact_clocks_and_only_adds_missing_lines(self):
        calls, saved = [], []
        def incremental(job):
            calls.append(copy.deepcopy(job))
            result = self.success(job)
            if len(calls) == 1:
                result['lines'][2].pop('words')
            else:
                self.assertEqual(job['missing_indices'], [2])
                self.assertEqual(job['seed_lines'][1], saved[0])
                result['lines'][1]['words'][0]['t'] = .7
            return result
        service = self.instance(runner=incremental); self.request(service)
        self.assertTrue(service.run_once())
        first = service.get_cached(self.track, self.media, self.source); saved.append(copy.deepcopy(first['lines'][1]))
        self.assertFalse(first['completed']); self.assertEqual(first['missing_indices'], [2])
        state = self.request(service)
        self.assertEqual((state['state'], state['aligned_lines'], state['total_lines'], state['passes']), ('partial', 1, 2, 1))
        self.assertTrue(state['pending']); self.assertFalse(state['completed'])
        self.now += align.BACKGROUND_INTERVAL + 1
        self.assertTrue(service.run_once())
        last = service.get_cached(self.track, self.media, self.source)
        self.assertEqual(last['lines'][1], saved[0])
        self.assertTrue(last['completed']); self.assertEqual(last['missing_indices'], [])
        self.assertTrue(self.request(service)['completed']); self.assertFalse(self.request(service)['pending'])
        self.assertEqual(service.status()['pending'], 0)
        self.assertEqual(len(calls), 2)

    def test_partial_no_progress_is_bounded_and_new_method_resumes_without_losing_seed(self):
        calls = []
        def partial(job):
            calls.append(job)
            result = self.success(job); result['lines'][2].pop('words'); return result
        service = self.instance(runner=partial); self.request(service)
        for _ in range(align.MAX_PASSES):
            service.run_once(); self.now += align.BACKGROUND_INTERVAL + 1
        first = service.get_cached(self.track, self.media, self.source)
        self.assertFalse(first['completed']); self.assertEqual(len(calls), align.MAX_PASSES)
        state = self.request(service)
        self.assertEqual(state['state'], 'needs_review'); self.assertFalse(state['pending']); self.assertFalse(state['completed'])
        for _ in range(5): self.assertFalse(service.run_once())
        self.assertEqual(len(calls), align.MAX_PASSES)
        key = service._job(self.track, self.media, self.source)['key']
        with mock.patch.object(align, 'ENGINE_REVISION', 'measured-method-v3'):
            self.assertEqual(service._job(self.track, self.media, self.source)['key'], key)
            service.runner = self.success
            self.assertTrue(self.request(service)['pending']); self.assertTrue(service.run_once())
            final = service.get_cached(self.track, self.media, self.source)
            self.assertTrue(final['completed']); self.assertEqual(final['lines'][1], first['lines'][1])

    def test_legacy_v1_partial_cache_migrates_and_retains_every_measured_clock(self):
        service = self.instance(); job = service._job(self.track, self.media, self.source)
        measured = self.success(job); measured['lines'][2].pop('words')
        payload = service._validate(job, measured)
        legacy = {'version': 1, 'engine': align.LEGACY_ENGINE_REVISIONS[0], 'key': job['legacy_keys'][0],
                  'state': 'ready', 'reason': 'aligned', 'created': self.now - 1000, 'expires': self.now - 500,
                  'payload': payload, 'payload_sha256': service._payload_digest(payload)}
        self.assertTrue(service._safe_root(create=True))
        old_path = self.cache / ('entry-' + legacy['key'] + '.json.gz')
        original = gzip.compress(json.dumps(legacy).encode()); old_path.write_bytes(original)
        self.assertEqual(service.get_cached(self.track, self.media, self.source)['lines'], payload['lines'])
        self.assertTrue(self.request(service)['pending'])
        migrated = service._read_entry(job['key'])
        self.assertEqual(migrated['version'], 2); self.assertEqual(migrated['state'], 'partial')
        self.assertFalse(migrated['completed'])
        seen = []
        def finish(queued): seen.append(queued); return self.success(queued)
        service.runner = finish; self.assertTrue(service.run_once())
        self.assertEqual(seen[0]['missing_indices'], [2])
        self.assertEqual(seen[0]['seed_lines'][1], payload['lines'][1])
        self.assertEqual(old_path.read_bytes(), original)
        self.assertTrue(self.request(service)['completed'])

    def test_discovery_pages_all_states_in_daytime_without_running_inference(self):
        self.now = time.mktime((2026, 10, 16, 12, 0, 0, 0, 0, -1))
        service = self.instance(); self.request(service); self.assertTrue(service.run_once())
        pending = self.fixture('B'); calls = []
        def provider(cursor):
            calls.append(cursor)
            if not cursor:
                return {'cursor': 'A', 'total': 4, 'done': False, 'scanned': 2,
                        'candidates': [{'track': self.track, 'media': self.media, 'lyrics': self.source}],
                        'observed': [{'id': 'missing', 'state': 'needs_lyrics'}]}
            return {'cursor': 'B', 'total': 4, 'done': True, 'scanned': 2,
                    'candidates': [{'track': pending[0], 'media': pending[1], 'lyrics': pending[2]}],
                    'observed': [{'id': 'genuine', 'state': 'completed', 'source': 'original'}]}
        service.candidate_provider = provider
        self.assertTrue(service._discover_once()); self.assertFalse(service._discover_once())
        self.now += 1; self.assertTrue(service._discover_once())
        stats = service.status()['discovery']
        self.assertEqual((stats['total'], stats['scanned'], stats['completed'], stats['needs_lyrics'], stats['pending']), (4, 4, 2, 1, 1))
        self.assertTrue(stats['cycle_complete']); self.assertEqual(calls, ['', 'A'])
        self.assertEqual(self.calls, ['A'])
        self.assertEqual(service.status()['pending'], 0)
        raw = gzip.decompress((self.cache / 'inventory.json.gz').read_bytes())
        self.assertNotIn('Bonjour', raw.decode())
        restarted = self.instance(); restarted._load_inventory()
        self.assertEqual(restarted._inventory['scan']['cursor'], 'B')
        self.assertEqual(restarted._inventory['tracks']['A']['state'], 'completed')

    def test_library_change_coalesces_rescan_after_current_cycle(self):
        calls = []
        def provider(cursor):
            calls.append(cursor)
            return {'cursor': 'first' if not cursor else 'last', 'done': bool(cursor), 'total': 2, 'scanned': 1,
                    'observed': [{'id': str(len(calls)), 'state': 'needs_lyrics'}], 'candidates': []}
        service = self.instance(provider=provider)
        self.assertTrue(service._discover_once())
        service.notify_library_changed(); service.notify_library_changed()
        self.now += 1; self.assertTrue(service._discover_once()); self.assertEqual(calls, ['', 'first'])
        self.now += 1; self.assertTrue(service._discover_once()); self.assertEqual(calls, ['', 'first', ''])
        self.now += 1; self.assertTrue(service._discover_once())
        self.now += 1; self.assertFalse(service._discover_once())
        with mock.patch.object(align, '_service', None):
            self.assertFalse(align.notify_library_changed())

    def test_inventory_decompression_is_bounded_and_complete_rows_never_enter_backfill(self):
        service = self.instance(); self.request(service); self.assertTrue(service.run_once())
        service.candidate_provider = lambda cursor: {'cursor': 'A', 'done': True, 'total': 1,
            'candidates': [{'track': self.track, 'media': self.media, 'lyrics': self.source}] if not cursor else [], 'observed': []}
        self.now += 21; service._backfill()
        self.assertEqual(service.status()['pending'], 0); self.assertEqual(self.calls, ['A'])
        (self.cache / 'inventory.json.gz').write_bytes(gzip.compress(b'x' * (align.MAX_INVENTORY_BYTES + 1)))
        self.assertEqual(service._load_inventory()['tracks'], {})

    def test_startup_rescans_light_inventory_without_losing_completed_tracks(self):
        service = self.instance(provider=lambda cursor: {'cursor': '', 'done': True, 'candidates': [], 'observed': []})
        self.request(service); self.assertTrue(service.run_once())
        before = service.get_cached(self.track, self.media, self.source)
        with service._file_lock('.queue.lock') as lock:
            self.assertTrue(lock); queue = service._load_queue()
            queue.update(cursor='old-end', backfill_after=self.now + 6 * 3600); service._save_queue()
        created = []
        def thread(**kwargs):
            value = mock.Mock(); value.is_alive.return_value = False; created.append(value); return value
        with mock.patch.object(align.threading, 'Thread', side_effect=thread):
            self.assertTrue(service.start())
            self.assertEqual(service._discovery_cursor, '')
            self.assertEqual(service._load_queue()['cursor'], '')
            self.assertLess(service._queue['backfill_after'], self.now + 60)
            self.assertEqual(service._inventory['tracks']['A']['state'], 'completed')
            service.stop()
        self.assertEqual(len(created), 2)
        self.assertEqual(self.calls, ['A'])
        self.assertEqual(service.get_cached(self.track, self.media, self.source)['lines'], before['lines'])

    def test_seed_survives_failed_pass_expiry_and_restart(self):
        def partial(job):
            result = self.success(job); result['lines'][2].pop('words'); return result
        service = self.instance(runner=partial); self.request(service); self.assertTrue(service.run_once())
        seed = service.get_cached(self.track, self.media, self.source)['lines'][1]
        service.runner = lambda _: {'ok': False, 'state': 'failed', 'reason': 'engine_unavailable'}
        self.now += 21
        for number in range(3):
            self.assertFalse(service.run_once()); self.now += 61 * (number + 1)
        self.assertFalse(self.request(service)['pending'])
        self.now += 301
        restarted = self.instance()
        self.assertEqual(restarted.get_cached(self.track, self.media, self.source)['lines'][1], seed)
        self.assertTrue(self.request(restarted)['pending']); self.assertTrue(restarted.run_once())
        self.assertEqual(restarted.get_cached(self.track, self.media, self.source)['lines'][1], seed)

    def test_global_exhausted_flag_cannot_skip_other_untried_line_strategies(self):
        def measured(job):
            result = self.success(job); result['lines'][2].pop('words')
            result['metrics'] = {'strategies_exhausted': True}; return result
        service = self.instance(runner=measured); self.request(service); self.assertTrue(service.run_once())
        self.assertTrue(self.request(service)['pending'])
        for _ in range(align.MAX_PASSES - 1):
            self.now += align.BACKGROUND_INTERVAL + 1; service.run_once()
        payload = service.get_cached(self.track, self.media, self.source)
        self.assertEqual(payload['alignment_metrics']['accepted_lines'], 1)
        state = self.request(service)
        self.assertEqual(state['state'], 'needs_review'); self.assertFalse(state['pending'])
        self.assertEqual(state['reason'], 'strategies_exhausted'); self.assertFalse(state['completed'])

    def test_partial_runtime_failure_retains_gain_without_consuming_quality_strategy(self):
        seen = []
        def interrupted(job):
            seen.append(job)
            result = self.success(job); result['lines'][2].pop('words')
            result['metrics'] = {'engine_failures': 1, 'decode_failures': 0, 'strategies_exhausted': True}
            return result
        service = self.instance(runner=interrupted); self.request(service)
        self.assertFalse(service.run_once())
        payload = service.get_cached(self.track, self.media, self.source)
        self.assertEqual(payload['alignment_metrics']['accepted_lines'], 1)
        entry = service._entry_for_job(service._job(self.track, self.media, self.source))
        self.assertEqual(entry['state'], 'failed'); self.assertEqual(entry['passes'], 0)
        self.assertEqual(entry['no_progress'], 0)
        self.assertTrue(self.request(service)['pending'])
        self.now += 61
        def finish(job):
            seen.append(job); return self.success(job)
        service.runner = finish; self.assertTrue(service.run_once())
        self.assertEqual(seen[1]['planned_pass'], 1)
        self.assertEqual(seen[1]['missing_indices'], [2])
        self.assertEqual(seen[1]['seed_lines'][1], payload['lines'][1])
        self.assertTrue(self.request(service)['completed'])

    def test_inventory_selects_new_track_directly_after_many_completed_tracks(self):
        fixture = self.fixture('Z-new')
        service = self.instance()
        job = service._job(*fixture)
        records = {str(number): {'state': 'completed', 'seen': self.now, 'fingerprint': str(number).zfill(64)}
                   for number in range(1000)}
        records[fixture[0]['id']] = {'state': 'pending', 'seen': self.now, 'fingerprint': job['key']}
        service._inventory_commit(records)
        lookups = []
        def provider(cursor):
            lookups.append(cursor)
            self.assertEqual(cursor, {'track_id': fixture[0]['id']})
            return {'cursor': fixture[0]['id'], 'done': True, 'total': 1001,
                    'candidates': [{'track': fixture[0], 'media': fixture[1], 'lyrics': fixture[2]}], 'observed': []}
        service.candidate_provider = provider
        service._backfill()
        self.assertEqual(lookups, [{'track_id': fixture[0]['id']}])
        self.assertEqual(service.status()['pending'], 1)
        self.assertEqual(service._queue['jobs'][0]['track']['id'], fixture[0]['id'])
        self.assertFalse(service._queue['jobs'][0]['priority'])
        self.assertEqual(self.calls, [])

    def test_deadline_advances_only_visited_lines_and_retries_unvisited_in_same_strategy(self):
        track = {**self.track, 'duration': 40}
        lyrics = {**self.source, 'lines': [{'t': i + 1, 'end': i + 2, 'text': 'Mot'} for i in range(20)]}
        seen = []
        def runner(job):
            seen.append(copy.deepcopy(job))
            if len(seen) == 1:
                return {'ok': True, 'lines': copy.deepcopy(job['source']['lines']),
                        'metrics': {'completed_indices': [0, 1], 'deadline_exceeded': True}}
            return self.success(job)
        service = self.instance(runner=runner); service.request(track, self.media, lyrics)
        self.assertFalse(service.run_once()); self.now += 21
        self.assertTrue(service.run_once())
        self.assertEqual(seen[0]['missing_indices'], list(range(8)))
        self.assertEqual(seen[1]['missing_indices'], list(range(2, 10)))
        self.assertEqual(seen[1]['planned_pass'], 1)
        cached = service.get_cached(track, self.media, lyrics)
        self.assertEqual(cached['alignment_metrics']['accepted_lines'], 8)
        self.assertFalse(cached['completed'])
        self.assertNotIn('words', cached['lines'][10])
        self.assertTrue(any('restantes 12' in line for line in self.logs))

    def test_old_needs_review_method_resumes_missing_only_and_preserves_seed(self):
        service = self.instance(); job = service._job(self.track, self.media, self.source)
        result = self.success(job); result['lines'][2].pop('words'); seed = service._validate(job, result)
        service._write_entry(job, 'needs_review', 'strategies_exhausted', seed)
        path = self.cache / ('entry-' + job['key'] + '.json.gz')
        entry = json.loads(gzip.decompress(path.read_bytes()))
        entry.update(method_revision='ct2-block-line-retry-qwen-v2', passes=2, resume_at=self.now + 86400)
        path.write_bytes(gzip.compress(json.dumps(entry).encode()))
        seen = []
        def runner(queued): seen.append(queued); return self.success(queued)
        service.runner = runner
        self.assertTrue(self.request(service)['pending']); self.assertTrue(service.run_once())
        self.assertEqual(seen[0]['missing_indices'], [2])
        self.assertEqual(seen[0]['seed_lines'][1], seed['lines'][1])
        self.assertTrue(self.request(service)['completed'])

    def test_exhausted_lines_resume_automatically_after_cooldown_with_seed_intact(self):
        def partial(job):
            result = self.success(job); result['lines'][2].pop('words'); return result
        service = self.instance(runner=partial); self.request(service)
        for _ in range(align.MAX_PASSES): service.run_once(); self.now += 21
        seed = service.get_cached(self.track, self.media, self.source)['lines'][1]
        self.assertFalse(self.request(service)['pending'])
        self.assertTrue(any('sans progression' in line and 'reprise automatique' in line for line in self.logs))
        service.candidate_provider = lambda cursor: {'done': True, 'cursor': 'A', 'candidates': [
            {'track': self.track, 'media': self.media, 'lyrics': self.source}], 'observed': []}
        self.now += align.QUALITY_RETRY_INTERVAL + 1; service._backfill()
        self.assertEqual(service.status()['pending'], 1)
        service.runner = self.success; self.assertTrue(service.run_once())
        self.assertEqual(service.get_cached(self.track, self.media, self.source)['lines'][1], seed)

    def test_partial_ttml_retains_authentic_syllables_roles_and_incomplete_word_anchors(self):
        source = copy.deepcopy(self.source)
        source.update(source='sidecar_ttml', sync_level='word', agents=[{'id': 'voice', 'type': 'person'}], license='CC0-1.0')
        source['lines'][1].update(id='main', role='lead', agent='voice', annotations=[{'type': 'translation', 'text': 'Metadata'}],
            words=[{'text': 'Bonjour', 't': 1.3, 'end': 1.6, 'group': 4}])
        source['lines'][2].update(id='backing', role='background', parent='main', agent='voice',
            words=[{'text': 'Oh, ', 't': 5, 'end': 5.2, 'group': 0}, {'text': 'lu', 't': 5.2, 'end': 5.3, 'group': 1},
                   {'text': 'mière.', 't': 5.3, 'end': 6, 'group': 1}])
        service = self.instance()
        def runner(job):
            self.assertEqual(job['missing_indices'], [1])
            result = self.success(job)
            result['lines'][1]['words'] = [{'text': 'Bonjour', 't': 1.1, 'end': 1.25}, {'text': ' monde', 't': 1.7, 'end': 2}]
            return result
        service.runner = runner
        self.assertTrue(service.request(self.track, self.media, source)['pending']); self.assertTrue(service.run_once())
        payload = service.get_cached(self.track, self.media, source)
        self.assertTrue(payload['completed'])
        self.assertEqual(payload['lines'][2], source['lines'][2])
        self.assertEqual(payload['lines'][1]['words'][0], source['lines'][1]['words'][0])
        self.assertEqual(payload['lines'][1]['annotations'], source['lines'][1]['annotations'])
        self.assertEqual(payload['agents'], source['agents'])

    def test_conflicting_estimate_never_replaces_an_authentic_partial_word(self):
        service = self.instance(); source = copy.deepcopy(self.source)
        source.update(source='community_ttml', sync_level='word')
        source['lines'][1]['words'] = [{'text': 'Bonjour', 't': 1.3, 'end': 1.6}]
        source['lines'][2]['words'] = [{'text': 'Oh,', 't': 5, 'end': 5.3}, {'text': ' lumière.', 't': 5.4, 'end': 5.7}]
        job = service._job(self.track, self.media, source)
        measured = self.success(job)
        payload = service._validate(job, measured)
        self.assertEqual(payload['lines'][1], source['lines'][1])
        self.assertFalse(payload['completed'])
        self.assertEqual(payload['missing_indices'], [1])

    def test_authentic_word_without_end_keeps_start_and_uses_only_observed_end(self):
        service = self.instance(); source = copy.deepcopy(self.source)
        source.update(source='community_ttml', sync_level='word')
        source['lines'][1]['words'] = [{'text': 'Bonjour', 't': 1.3, 'group': 7}]
        original = copy.deepcopy(source)
        job = service._job(self.track, self.media, source)
        measured = self.success(job)
        measured['lines'][1]['words'] = [{'text': 'Bonjour', 't': 1.1, 'end': 1.6}, {'text': ' monde', 't': 1.7, 'end': 2}]
        payload = service._validate(job, measured)
        self.assertTrue(payload['completed'])
        self.assertEqual(payload['lines'][1]['words'][0], {'text': 'Bonjour', 't': 1.3, 'end': 1.6, 'group': 7})
        self.assertEqual(source, original)
        self.assertNotIn('end', source['lines'][1]['words'][0])

    def test_terminal_throttle_memory_is_bounded_and_contains_no_source_lyrics(self):
        service = self.instance(); job = service._job(self.track, self.media, self.source)
        progress = align.completion(self.source)
        for number in range(1100):
            self.now += 1
            service._log({**job, 'key': str(number)}, 'deferred', progress, reason='no_further_progress', resume_at=self.now + 60)
        self.assertLessEqual(len(service._last_log), 512)
        self.assertTrue(any('reprise automatique' in message for message in self.logs))
        self.assertFalse(any('Bonjour monde' in message or self.media in message for message in self.logs))


if __name__ == '__main__':
    unittest.main()

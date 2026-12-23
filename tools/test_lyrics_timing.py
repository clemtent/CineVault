"""Isolated lyric parsing and route tests. No production DB, media or server import."""
from __future__ import annotations

import ast
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock,patch

from flask import Flask, jsonify

from app.core.lyrics_timing import (
    LyricsFormatError, MAX_BYTES, empty_lyrics, parse_lrc, parse_ttml,
    plain_lyrics, read_sidecar_lyrics,
)
from app.core.music_lyrics_alignment import completion

ROOT = Path(__file__).resolve().parents[1]
CASES = json.loads((ROOT / "tools/fixtures/lyrics_timing_cases.json").read_text(encoding="utf-8"))


class LrcTests(unittest.TestCase):
    def test_shared_lrc_fixtures(self):
        for case in CASES:
            with self.subTest(case=case["name"]):
                result = parse_lrc(case["input"])
                self.assertEqual(result["lines"], case["lines"])
                self.assertEqual(result["sync_level"], case["level"])
                self.assertEqual(result["synced"], case["level"] != "none")
                self.assertEqual(result["plain"], case.get("plain", ""))

    def test_simultaneous_order_and_instrumental_boundaries(self):
        result = parse_lrc("[00:03]Later\n[00:01]Voice A\n[00:01]Voice B")
        self.assertEqual([line["text"] for line in result["lines"]], ["Voice A", "Voice B", "Later"])
        self.assertEqual([line.get("end") for line in result["lines"]], [3, 3, None])

    def test_positive_offset_advances_and_clamps(self):
        result = parse_lrc("[offset:500]\n[00:00.100]Start\n[00:01.000]<00:01.000>Next<00:02.000>")
        self.assertEqual(result["lines"][0]["t"], 0)
        self.assertEqual(result["lines"][1]["words"][0], {"t": .5, "text": "Next", "end": 1.5})

    def test_limits_and_control_characters(self):
        for raw in ("a" * (MAX_BYTES + 1), "[offset:999999999]\n[00:01]x", "[9999:00]x", "\0bad", "[00:01]\n" * 5001):
            with self.subTest(length=len(raw)), self.assertRaises(LyricsFormatError):
                parse_lrc(raw)
        self.assertEqual(parse_lrc("[00:01]Bon\x01jour\u202E !")["lines"][0]["text"], "Bonjour !")

    def test_invalid_encoding_keeps_legacy_lrc_replacement(self):
        self.assertIn("\ufffd", parse_lrc(b"[00:01]caf\xe9")["lines"][0]["text"])


class TtmlTests(unittest.TestCase):
    @staticmethod
    def copy_without_ids(lines):
        return [{key: value for key, value in line.items() if key not in ('id', 'role')} for line in lines]

    def test_relative_parent_clock_seconds_duration_and_words(self):
        result = parse_ttml('''<tt xmlns="http://www.w3.org/ns/ttml"><body><div begin="10s"><p begin="00:00:02.000" dur="4s"><span begin="0s" dur="1s">Bonjour</span> <span begin="1s" end="3s">toi</span></p></div></body></tt>''')
        self.assertEqual(result["sync_level"], "word")
        self.assertEqual(self.copy_without_ids(result["lines"]), [{"t": 12, "end": 16, "text": "Bonjour toi", "words": [{"t": 12, "end": 13, "text": "Bonjour "}, {"t": 13, "end": 15, "text": "toi"}]}])
        self.assertEqual(result["lrc"], "[00:12.000]Bonjour toi")

    def test_apple_absolute_nested_background_and_syllable_spaces(self):
        result = parse_ttml('''<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://itunes.apple.com/lyric-ttml-extensions" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body dur="00:30.000"><div begin="00:10.000" end="00:20.000" itunes:song-part="Chorus"><p begin="00:10.000" end="00:14.000" ttm:agent="v1"><span ttm:role="x-bg"><span begin="00:10.000" end="00:13.000">(Oh)</span></span> <span begin="00:11.000" end="00:11.500">Bon</span><span begin="00:11.500" end="00:12.000">jour</span></p></div></body></tt>''')
        line = result["lines"][0]
        self.assertEqual(line["t"], 10)
        self.assertEqual(line["end"], 14)
        self.assertEqual(line["text"], "Bonjour")
        self.assertEqual("".join(word["text"] for word in line["words"]), line["text"])
        self.assertEqual(line["words"][0]["t"], 11)
        self.assertEqual(line["words"][0]["group"], line["words"][1]["group"])
        self.assertEqual(line["agent"], "v1")
        background = result["lines"][1]
        self.assertEqual(background['role'], 'background')
        self.assertEqual(background['parent'], line['id'])
        self.assertEqual(background['text'], '(Oh)')
        self.assertEqual(background['end'], 13)  # Genuine overlap stays intact.

    def test_apple_bare_second_clocks_remain_absolute_through_parent_and_mixed_spans(self):
        result = parse_ttml('''<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://itunes.apple.com/lyric-ttml-extensions"><body dur="90.000"><div begin="29.000" end="40.000"><p begin="29.898" end="33.125"><span begin="29.898" end="30.250">Lu</span><span begin="00:30.250" end="31.125">mière</span> <span begin="31.125" end="32.875">Oh</span></p></div></body></tt>''')
        line = result['lines'][0]
        self.assertEqual((line['t'], line['end']), (29.898, 33.125))
        self.assertEqual(line['text'], 'Lumière Oh')
        self.assertEqual([(word['t'], word['end']) for word in line['words']], [(29.898, 30.25), (30.25, 31.125), (31.125, 32.875)])
        self.assertEqual(line['words'][0]['group'], line['words'][1]['group'])
        self.assertEqual(result['sync_level'], 'word')

    def test_apple_bare_duration_is_relative_but_explicit_unit_offsets_keep_standard_semantics(self):
        result = parse_ttml('''<tt xmlns:itunes="http://itunes.apple.com/lyric-ttml-extensions"><body dur="90"><div begin="10s"><p begin="2s" dur="2.5"><span begin="1s" dur=".5">Offset</span></p><p begin="20.5" dur="2">Absolute</p></div></body></tt>''')
        self.assertEqual((result['lines'][0]['t'], result['lines'][0]['end']), (12, 14.5))
        self.assertEqual(result['lines'][0]['words'][0]['t'], 13)
        self.assertEqual(result['lines'][0]['words'][0]['end'], 13.5)
        self.assertEqual((result['lines'][1]['t'], result['lines'][1]['end']), (20.5, 22.5))

    def test_bare_clocks_require_apple_profile_and_reject_junk_or_out_of_bounds(self):
        with self.assertRaises(LyricsFormatError):
            parse_ttml('<tt><body><p begin="29.898">Standard requires units</p></body></tt>')
        for value in ('nan', 'Infinity', '-1.2', '+1.2', '1e2', '1_000', '.', '86400.001'):
            with self.subTest(value=value), self.assertRaises(LyricsFormatError):
                parse_ttml(f'<tt xmlns:itunes="http://itunes.apple.com/lyric-ttml-extensions"><body><p begin="{value}">Invalid</p></body></tt>')

    def test_translations_and_ruby_pronunciation_are_metadata_not_sung_lexical_text(self):
        result = parse_ttml('''<tt xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:tts="http://www.w3.org/ns/ttml#styling"><body><p begin="1s" end="5s"><span begin="0s" end="1s">Bonjour</span> <span begin="1s" end="3s" tts:ruby="container"><span tts:ruby="base">monde</span><span tts:ruby="textContainer"><span tts:ruby="text">pronunciation</span></span></span><span ttm:role="x-translation" xml:lang="zh-CN">另一种文字</span><span ttm:role="x-roman">romanized copy</span></p></body></tt>''')
        line = result['lines'][0]
        self.assertEqual(line['text'], 'Bonjour monde')
        self.assertEqual(''.join(word['text'] for word in line['words']), line['text'])
        self.assertEqual([word['text'].strip() for word in line['words']], ['Bonjour', 'monde'])
        self.assertEqual([(word['t'], word['end']) for word in line['words']], [(1, 2), (2, 4)])
        self.assertEqual({item['type'] for item in line['annotations']}, {'ruby', 'translation', 'transliteration'})
        self.assertTrue(all(item['presentationOnly'] for item in line['annotations']))
        self.assertEqual(next(item for item in line['annotations'] if item['type'] == 'translation')['lang'], 'zh-CN')

    def test_apple_backing_can_continue_beyond_lead_and_section_but_is_bounded_by_body(self):
        result = parse_ttml('''<tt xmlns:itunes="http://itunes.apple.com/lyric-ttml-extensions" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body dur="12.000"><div end="11.500"><p begin="10.000" end="11.000"><span begin="10.000" end="11.000">Lead</span><span ttm:role="x-bg" begin="11.000" end="13.000"><span begin="11.000" end="13.000">(Oh)</span></span></p></div></body></tt>''')
        lead, backing = result['lines']
        self.assertEqual((lead['t'], lead['end']), (10, 11))
        self.assertEqual((backing['t'], backing['end']), (11, 12))
        self.assertEqual(backing['parent'], lead['id'])
        self.assertEqual(backing['words'][0]['end'], 12)
        standard = parse_ttml('''<tt xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body dur="20s"><p begin="10s" end="12s"><span begin="0s" end="1s">Lead</span><span ttm:role="x-bg"><span begin="1s" end="5s">(Oh)</span></span></p></body></tt>''')
        self.assertEqual(next(line for line in standard['lines'] if line['role'] == 'background')['end'], 12)

    def test_ruby_base_reuses_only_its_explicit_pronunciation_clocks_without_inventing_syllables(self):
        result = parse_ttml('''<tt xmlns:itunes="http://itunes.apple.com/lyric-ttml-extensions" xmlns:tts="http://www.w3.org/ns/ttml#styling"><body dur="30"><p begin="20" end="25"><span tts:ruby="container"><span tts:ruby="base">雨</span><span tts:ruby="textContainer"><span tts:ruby="text" begin="21.250" end="21.500">a</span><span tts:ruby="text" begin="21.500" end="21.750">me</span></span></span></p></body></tt>''')
        line = result['lines'][0]
        self.assertEqual(line['text'], '雨')
        self.assertEqual(line['words'], [{'t': 21.25, 'end': 21.75, 'text': '雨'}])
        self.assertEqual(line['annotations'], [{'type': 'ruby', 'text': 'ame', 'presentationOnly': True}])
        untimed = parse_ttml('''<tt xmlns:tts="http://www.w3.org/ns/ttml#styling"><body><p begin="1s" end="3s"><span tts:ruby="container"><span tts:ruby="base">雨</span><span tts:ruby="text">ame</span></span></p></body></tt>''')['lines'][0]
        self.assertEqual(untimed['text'], '雨')
        self.assertNotIn('words', untimed)

    def test_rates_clock_frames_ticks_ms_and_minutes(self):
        result = parse_ttml('''<tt xmlns:ttp="http://www.w3.org/ns/ttml#parameter" ttp:frameRate="25" ttp:tickRate="1000"><body><p begin="00:00:01:12" dur="500ms">Frames</p><p begin="2000t" end="3s">Ticks</p><p begin="1m" dur=".5s">Minutes</p></body></tt>''')
        self.assertEqual([line["t"] for line in result["lines"]], [1.48, 2, 60])
        self.assertEqual(result["lines"][0]["end"], 1.98)

    def test_frame_rate_multiplier_and_subframe(self):
        result = parse_ttml('''<tt xmlns:ttp="http://www.w3.org/ns/ttml#parameter" ttp:frameRate="30" ttp:frameRateMultiplier="1000 1001" ttp:subFrameRate="10"><body><p begin="00:00:01:15.5" dur="1s">Frame fraction</p></body></tt>''')
        self.assertAlmostEqual(result["lines"][0]["t"], 1 + 15.5 / (30000 / 1001), places=5)

    def test_plain_ttml_does_not_become_timed_because_body_has_duration(self):
        result = parse_ttml('<tt><head><metadata>ignored</metadata></head><body dur="3m"><div><p>Paroles <span>sans horloge</span></p><p>Seconde ligne</p></div></body></tt>')
        self.assertFalse(result["synced"])
        self.assertEqual(result["plain"], "Paroles sans horloge\nSeconde ligne")
        self.assertTrue(all("words" not in line for line in result["lines"]))

    def test_line_only_and_unknown_final_word_end(self):
        line = parse_ttml('<tt><body><p begin="1s">Only a line</p><p begin="3s">Next</p></body></tt>')["lines"][0]
        self.assertNotIn("words", line)
        self.assertEqual(line["end"], 3)
        word = parse_ttml('<tt><body dur="2m"><p><span begin="1s">Only</span></p></body></tt>')["lines"][0]
        self.assertEqual(self.copy_without_ids([word]), [{"t": 1, "text": "Only", "words": [{"t": 1, "text": "Only"}]}])

    def test_seq_container_and_parent_clipping(self):
        result = parse_ttml('<tt><body><div begin="10s" end="15s" timeContainer="seq"><p dur="2s">First</p><p dur="4s">Second</p></div></body></tt>')
        self.assertEqual(self.copy_without_ids(result["lines"]), [{"t": 10, "end": 12, "text": "First"}, {"t": 12, "end": 15, "text": "Second"}])

    def test_multivocal_fixture_agents_background_syllables_and_real_long_hold(self):
        result = parse_ttml((ROOT / 'tools/fixtures/lyrics_multivocal.ttml').read_bytes())
        self.assertEqual(result['agents'], [{'id': 'v1', 'type': 'person', 'name': 'Aurore'}, {'id': 'v2', 'type': 'person', 'name': 'Léo'}, {'id': 'v3', 'type': 'group', 'name': 'Chœur'}])
        self.assertEqual(len(result['lines']), 4)
        first, backing, duet, later = result['lines']
        self.assertEqual(first['text'], 'Lumière Oh')
        self.assertEqual(first['role'], 'lead')
        self.assertEqual((first['t'], first['end']), (10, 18))
        self.assertEqual(first['words'][0]['group'], first['words'][1]['group'])
        self.assertEqual(first['words'][0]['text'], 'Lu')
        self.assertEqual(first['words'][1]['text'], 'mière ')
        self.assertEqual(first['words'][2], {'t': 12, 'end': 17, 'text': 'Oh'})
        self.assertEqual((backing['t'], backing['end'], backing['role'], backing['agent']), (10.5, 13.5, 'background', 'v3'))
        self.assertEqual(backing['parent'], first['id'])
        self.assertNotIn(backing['text'], first['text'])
        self.assertEqual((duet['agent'], duet['t'], duet['end']), ('v2', 11, 16))
        self.assertEqual(later['agent'], 'v1')
        self.assertEqual(result['lrc'].count('(Ah)'), 1)

    def test_background_or_other_voice_never_cuts_unknown_lead_end(self):
        result = parse_ttml('''<tt xmlns:itunes="http://itunes.apple.com/lyric-ttml-extensions" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body dur="00:30"><p begin="00:01" ttm:agent="v1"><span begin="00:01">Lead</span><span ttm:role="x-bg"><span begin="00:02" end="00:03">Backing</span></span></p><p begin="00:02" end="00:04" ttm:agent="v2">Duet</p><p begin="00:08" end="00:09" ttm:agent="v1">Later</p></body></tt>''')
        lead = next(line for line in result['lines'] if line['text'] == 'Lead')
        self.assertEqual(lead['end'], 8)
        self.assertEqual(lead['words'][0]['end'], 8)
        self.assertEqual(next(line for line in result['lines'] if line['role'] == 'background')['end'], 3)

    def test_same_paragraph_concurrent_agents_stay_separate(self):
        result = parse_ttml('''<tt xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><p begin="1s" end="6s" ttm:agent="v1"><span begin="0s" end="3s">First</span><span begin="1s" end="4s" ttm:agent="v2">Second</span></p></body></tt>''')
        self.assertEqual([(line['text'], line['agent'], line['role']) for line in result['lines']], [('First', 'v1', 'lead'), ('Second', 'v2', 'lead')])
        self.assertEqual([line['t'] for line in result['lines']], [1, 2])
        self.assertEqual([line['end'] for line in result['lines']], [6, 5])

    def test_partial_word_times_preserve_untimed_lexical_text(self):
        line = parse_ttml('<tt><body><p begin="0s" end="5s">Before <span begin="1s" end="2s">timed</span> after</p></body></tt>')['lines'][0]
        self.assertEqual(line['text'], 'Before timed after')
        self.assertEqual(line['words'], [{'t': 1, 'end': 2, 'text': 'timed'}])

    def test_agent_and_background_role_inherit_from_containers(self):
        result = parse_ttml('''<tt xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body ttm:agent="v1"><div><p begin="1s" end="3s">Lead</p></div><div ttm:agent="choir" ttm:role="x-bg"><p begin="2s" end="4s">Harmony</p></div></body></tt>''')
        self.assertEqual([(line['agent'], line['role']) for line in result['lines']], [('v1', 'lead'), ('choir', 'background')])
        self.assertNotIn('parent', result['lines'][1])  # No relationship was supplied.

    def test_xml_entity_doctype_external_and_bounds_rejected(self):
        attacks = [
            '<!DOCTYPE tt [<!ENTITY boom "x">]><tt><body><p>&boom;</p></body></tt>',
            '<!DOCTYPE tt SYSTEM "file:///secret"><tt/>',
            '<tt><body><p begin="nan">bad</p></body></tt>',
            '<tt><body><p begin="1e99s">bad</p></body></tt>',
            '<tt><body><p begin="00:00:00:99">bad</p></body></tt>',
            '<tt xmlns:ttp="urn:t" ttp:frameRate="0"/>',
            '<tt>' + '<div>' * 65 + '</div>' * 65 + '</tt>',
            '<tt>' + 'x' * MAX_BYTES + '</tt>',
            '<html><body>Not TTML</body></html>',
        ]
        for raw in attacks:
            with self.subTest(prefix=raw[:80]), self.assertRaises(LyricsFormatError):
                parse_ttml(raw)

    def test_utf16_xml_cannot_hide_entity_declaration(self):
        with self.assertRaises(LyricsFormatError):
            parse_ttml('<!DOCTYPE tt [<!ENTITY x "bad">]><tt/>'.encode('utf-16'))

    def test_xml_markup_not_returned_as_markup(self):
        result = parse_ttml('<tt><body><p begin="1s">Safe <span>lyrics</span><script>bad()</script></p></body></tt>')
        self.assertEqual(result["lines"][0]["text"], 'Safe lyrics')
        self.assertNotIn('<', result["lines"][0]["text"])


class SidecarRouteTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="cv-lyrics-test-")
        self.addCleanup(self.tmp.cleanup)
        self.track = Path(self.tmp.name) / "title.mp3"
        self.track.write_bytes(b"test track, never decoded")
        for name,value in [('get_cached',None),('source_for',None),('request',{'state':'disabled','pending':False})]:
            replacement=patch('app.core.music_lyrics_auto.'+name,return_value=value)
            replacement.start();self.addCleanup(replacement.stop)

    def route_fixture(self):
        # Extract only this Flask view: register_music_routes would initialise databases.
        tree = ast.parse((ROOT / 'music.py').read_text(encoding='utf-8'))
        register = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == 'register_music_routes')
        route = next(node for node in register.body if isinstance(node, ast.FunctionDef) and node.name == '_m_lyrics')
        app = Flask(__name__)
        connection = Mock()
        row = {'id': 'track', 'title': 'Title', 'primary_artist': 'Singer', 'artist': 'Singer', 'album': 'Album', 'duration': 180.0}
        connection.execute.return_value.fetchone.return_value = row
        lookup = Mock(return_value=str(self.track))
        online = Mock(return_value='Plain words\nStatic line')
        catalog = Mock()
        catalog.get_cached.return_value = None
        catalog.request.return_value = False
        alignment = Mock()
        alignment.completion.side_effect = completion
        alignment.get_cached.return_value = None
        alignment.request.return_value = {'state': 'disabled', 'pending': False}
        connect = Mock(return_value=connection)
        scope = {'app': app, 'jsonify': jsonify, 'Path': Path, '_path_of': lookup, '_conn': connect,
                 '_fallback_lyrics': online, 'read_sidecar_lyrics': read_sidecar_lyrics, 'plain_lyrics': plain_lyrics,
                 'empty_lyrics': empty_lyrics, 'LyricsFormatError': LyricsFormatError, '_lyrics_catalog': catalog,
                 '_lyrics_alignment': alignment}
        exec(compile(ast.fix_missing_locations(ast.Module(body=[route], type_ignores=[])), '<isolated lyric route>', 'exec'), scope)
        return app.test_client(), catalog, lookup, connect, connection, online, row

    def test_sidecar_precedence_validation_and_invalid_fallback(self):
        self.track.with_suffix('.lrc').write_text('[00:01]LRC', encoding='utf-8')
        self.track.with_suffix('.ttml').write_text('<tt><body><p begin="2s">TTML</p></body></tt>', encoding='utf-8')
        self.assertEqual(read_sidecar_lyrics(self.track)["source"], "sidecar_ttml")
        self.track.with_suffix('.ttml').write_text('<!DOCTYPE tt><tt/>', encoding='utf-8')
        self.assertEqual(read_sidecar_lyrics(self.track)["source"], "sidecar_lrc")
        self.assertIsNone(read_sidecar_lyrics(self.track.with_name('unknown.mp3')))
        self.assertEqual(self.track.read_bytes(), b"test track, never decoded")

    def test_sidecar_oversize_skipped(self):
        self.track.with_suffix('.ttml').write_bytes(b'x' * (MAX_BYTES + 1))
        self.track.with_suffix('.lrc').write_text('[00:01]Bounded', encoding='utf-8')
        self.assertEqual(read_sidecar_lyrics(self.track)["source"], "sidecar_lrc")

    def test_route_legacy_fields_local_priority_and_plain_fallback(self):
        client, catalog, lookup, connect, connection, online, row = self.route_fixture()
        self.track.with_suffix('.lrc').write_text('[00:01]<00:01>Hello<00:02>', encoding='utf-8')
        data = client.get('/api/music/lyrics/track').get_json()
        self.assertEqual(data['sync_level'], 'word')
        self.assertEqual(data['lrc'], '[00:01]<00:01>Hello<00:02>')
        self.assertEqual(data['plain'], '')
        self.assertTrue(data['synced'])
        online.assert_not_called()
        catalog.get_cached.assert_not_called()
        connect.assert_not_called()
        self.track.with_suffix('.lrc').unlink()
        data = client.get('/api/music/lyrics/track').get_json()
        self.assertFalse(data['synced'])
        self.assertEqual(data['sync_level'], 'none')
        self.assertEqual(data['plain'], 'Plain words\nStatic line')
        self.assertFalse(data['rich_pending'])
        connection.close.assert_called_once()
        lookup.return_value = None
        data = client.get('/api/music/lyrics/unknown').get_json()
        self.assertEqual(data, empty_lyrics())

    def test_route_local_ttml_always_keeps_priority_and_agents(self):
        client, catalog, lookup, connect, connection, online, row = self.route_fixture()
        self.track.with_suffix('.ttml').write_bytes((ROOT / 'tools/fixtures/lyrics_multivocal.ttml').read_bytes())
        catalog.get_cached.return_value = {'source': 'should_not_be_requested'}
        data = client.get('/api/music/lyrics/track').get_json()
        self.assertEqual(data['source'], 'sidecar_ttml')
        self.assertEqual(data['sync_level'], 'word')
        self.assertEqual(len(data['agents']), 3)
        self.assertTrue(any(line['role'] == 'background' and 'parent' in line for line in data['lines']))
        catalog.get_cached.assert_not_called()
        catalog.request.assert_not_called()
        online.assert_not_called()
        connect.assert_not_called()

    def test_route_line_lrc_stays_visible_while_rich_lookup_pending(self):
        client, catalog, lookup, connect, connection, online, row = self.route_fixture()
        self.track.with_suffix('.lrc').write_text('[00:01]Line lyrics', encoding='utf-8')
        catalog.request.return_value = True
        data = client.get('/api/music/lyrics/track').get_json()
        self.assertEqual(data['source'], 'sidecar_lrc')
        self.assertEqual(data['sync_level'], 'line')
        self.assertTrue(data['rich_pending'])
        self.assertEqual(data['lines'][0]['text'], 'Line lyrics')
        catalog.get_cached.assert_called_once_with(row)
        catalog.request.assert_called_once_with(row)
        online.assert_not_called()

    def test_route_cached_word_upgrade_does_not_replace_local_media(self):
        client, catalog, lookup, connect, connection, online, row = self.route_fixture()
        lrc = self.track.with_suffix('.lrc')
        original = '[00:01]Line lyrics'
        lrc.write_text(original, encoding='utf-8')
        rich = parse_ttml((ROOT / 'tools/fixtures/lyrics_multivocal.ttml').read_bytes())
        rich['source'] = 'community_ttml'
        catalog.get_cached.return_value = rich
        data = client.get('/api/music/lyrics/track').get_json()
        self.assertEqual({key: data[key] for key in rich}, rich)
        self.assertFalse(data['alignment_pending'])
        self.assertEqual(data['alignment_status']['completed'], completion(rich)['complete'])
        self.assertEqual(lrc.read_text(encoding='utf-8'), original)
        self.assertEqual(self.track.read_bytes(), b'test track, never decoded')
        catalog.request.assert_not_called()
        online.assert_not_called()

    def test_route_offline_preserves_plain_fallback_without_timing(self):
        client, catalog, lookup, connect, connection, online, row = self.route_fixture()
        catalog.get_cached.return_value = None
        catalog.request.return_value = False
        data = client.get('/api/music/lyrics/track').get_json()
        self.assertEqual(data['source'], 'online')
        self.assertFalse(data['rich_pending'])
        self.assertFalse(data['synced'])
        self.assertEqual(data['lrc'], '')
        self.assertEqual(data['plain'], 'Plain words\nStatic line')
        self.assertTrue(all(line['t'] == -1 and 'words' not in line for line in data['lines']))
        online.assert_called_once_with('Singer', 'Title')


if __name__ == '__main__':
    unittest.main()

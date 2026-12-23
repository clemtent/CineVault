"""Pure alignment checks with fake inference; no model, GPU, service or download."""
import copy
from pathlib import Path
import sys
import unittest

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools.research.music_lyrics_alignment import align_window


class Tokenizer:
    eot = 50000
    def encode(self, text):
        return [1, 2]


class Extractor:
    hop_length = 160
    sampling_rate = 16000
    nb_max_frames = 3000
    def __call__(self, audio):
        return np.zeros((128, len(audio) // 160 + 1), dtype=np.float32)


class Model:
    feature_extractor = Extractor()
    def __init__(self):
        self.calls = []
        self.rows = [{"word": " Bonjour", "tokens": [1], "start": .1, "end": .7, "probability": .9},
                     {"word": " monde", "tokens": [2], "start": .8, "end": 1.4, "probability": .8}]
    def encode(self, features):
        self.calls.append(("encode", features.shape)); return "encoded_audio"
    def find_alignment(self, tokenizer, tokens, encoded, frames):
        self.calls.append(("align", tokens, encoded, frames)); return [copy.deepcopy(self.rows)]
    def transcribe(self, *_args, **_kwargs):
        raise AssertionError("Must never transcribe known lyrics")
    def generate(self, *_args, **_kwargs):
        raise AssertionError("Must never generate words")


class Tests(unittest.TestCase):
    def setUp(self):
        self.model = Model()
        self.audio = np.full(32000, .05, dtype=np.float32)
    def run_alignment(self):
        return align_window(self.model, self.audio, "Bonjour monde", 10, 12, tokenizer=Tokenizer())
    def test_uses_known_tokens_and_only_alignment_with_global_offsets(self):
        result = self.run_alignment()
        self.assertTrue(result["accepted"])
        self.assertEqual(result["alignment"], "estimated")
        self.assertFalse(result["confidence_calibrated"])
        self.assertEqual(result["words"][0]["t"], 10.1)
        self.assertEqual(result["words"][-1]["end"], 11.4)
        self.assertEqual(self.model.calls, [("encode", (128, 3000)), ("align", [[1, 2]], "encoded_audio", 200)])
    def test_silence_short_windows_and_invalid_audio_do_not_infer(self):
        cases = [(np.zeros_like(self.audio), 10, 12), (self.audio[:100], 10, 10.00625),
                 (self.audio.reshape((2, 16000)), 10, 12), (np.full_like(self.audio, np.nan), 10, 12)]
        for audio, start, end in cases:
            self.assertFalse(align_window(self.model, audio, "Bonjour monde", start, end, tokenizer=Tokenizer())["accepted"])
        self.assertEqual(self.model.calls, [])
    def test_altered_or_missing_tokens_and_text_are_rejected(self):
        for change in (lambda rows: rows[0].update(tokens=[99]), lambda rows: rows[0].update(word=" Inventé"), lambda rows: rows.pop()):
            self.model.rows = copy.deepcopy(Model().rows); change(self.model.rows)
            self.assertEqual(self.run_alignment()["reason"], "text_mismatch")
    def test_low_probabilities_nonmonotone_words_and_long_gaps_are_rejected(self):
        self.model.rows[0]["probability"] = .05
        self.assertEqual(self.run_alignment()["reason"], "low_confidence")
        self.model.rows = copy.deepcopy(Model().rows); self.model.rows[1]["start"] = .2
        self.assertEqual(self.run_alignment()["reason"], "non_monotone")
        self.model.rows = copy.deepcopy(Model().rows); self.model.rows[0]["end"] = .1
        self.assertEqual(self.run_alignment()["reason"], "word_duration")
    def test_alignment_exceptions_and_empty_results_do_not_escape(self):
        self.model.find_alignment = lambda *_: []
        self.assertEqual(self.run_alignment()["reason"], "empty_alignment")
        def bad(*_):
            raise IndexError("old faster-whisper empty alignment")
        self.model.find_alignment = bad
        self.assertEqual(self.run_alignment()["reason"], "alignment_failed")
    def test_punctuation_does_not_receive_fabricated_word_timestamps(self):
        self.model.rows.append({"word": "!", "tokens": [3], "start": 1.4, "end": 1.4, "probability": .99})
        tokenizer = Tokenizer(); tokenizer.encode = lambda text: [1, 2, 3]
        result = align_window(self.model, self.audio, "Bonjour monde!", 10, 12, tokenizer=tokenizer)
        self.assertTrue(result["accepted"])
        self.assertEqual(result["words"][-1]["text"], "monde!")
        self.assertEqual(result["words"][-1]["end"], 11.4)


if __name__ == "__main__":
    unittest.main()

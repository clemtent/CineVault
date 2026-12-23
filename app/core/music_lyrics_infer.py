"""Offline estimated word alignment runner, launched as a bounded subprocess.

No server import, worker, network request or model load happens on import.
The parent owns scheduling, timeouts and cache. Source LRC text is immutable;
unreliable lines remain line-synchronised. Neither engine transcribes text.
"""
from __future__ import annotations

import gc
import copy
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
MAX_INPUT = 2 * 1024 * 1024
MAX_LINES = 2000
MAX_DURATION = 15 * 60
MAX_WINDOW = 20
MIN_WORD_PROBABILITY = .15
MIN_MEAN_PROBABILITY = .5
METHOD_REVISION = "ct2-targeted-resume-v3"
MAX_STRATEGIES = 3


def _finite(value):
    return not isinstance(value, bool) and isinstance(value, (int, float)) and math.isfinite(value)


def source_units(text):
    """Exact source slices, attaching standalone punctuation to its neighbour."""
    units, prefix = [], None
    for match in re.finditer(r"\S+", text):
        if any(ch.isalnum() for ch in match[0]):
            units.append({"start": prefix if prefix is not None else match.start(), "end": match.end()})
            prefix = None
        elif units:
            units[-1]["end"] = match.end()
        elif prefix is None:
            prefix = match.start()
    for unit in units:
        unit["text"] = text[unit["start"]:unit["end"]]
    return units


def _flat(value):
    return "".join(ch for ch in value if not ch.isspace())


def _word_complete(line):
    text, words = line.get("text", ""), line.get("words")
    if not isinstance(words, list) or not words: return False
    cursor = 0
    for word in words:
        if not isinstance(word, dict) or not isinstance(word.get("text"), str) or not _finite(word.get("t")): return False
        fragment = word["text"].strip(); position = text.find(fragment, cursor)
        if not fragment or position < 0 or any(c.isalnum() for c in text[cursor:position]): return False
        if "end" in word and (not _finite(word["end"]) or word["end"] <= word["t"]): return False
        cursor = position + len(fragment)
    return not any(c.isalnum() for c in text[cursor:])


def _error_code(exc):
    value = str(exc)
    return value if re.fullmatch(r"[a-z][a-z0-9_]{0,60}", value) else type(exc).__name__


def _finalize_state(response, *, has_work, deadline_exceeded):
    """Distinguish a real quality rejection from a retryable runtime outage."""
    metrics = response["metrics"]
    response["reason"] = "partial_alignment" if response["accepted_lines"] else "line_fallback"
    if has_work and not response["accepted_lines"] and not metrics["quality_attempts"]:
        if metrics["decode_failures"] or metrics["engine_failures"] or deadline_exceeded:
            response.update(ok=False, state="failed", reason="audio_decode_failed" if metrics["decode_failures"] else "engine_unavailable")
    return response


def map_ct2_words(texts, raw, offset):
    """Map complete raw tokenizer pieces to exact source words, without splitting time."""
    expected = "".join(_flat(text) for text in texts)
    if not raw or any(not isinstance(row, dict) or not isinstance(row.get("word"), str) for row in raw):
        return None
    if "".join(_flat(row["word"]) for row in raw) != expected:
        return None
    spans, cursor = [], 0
    for row in raw:
        value = _flat(row["word"])
        if value:
            spans.append((cursor, cursor+len(value), row))
            cursor += len(value)
    result, cursor = [], 0
    for text in texts:
        line = []
        for unit in source_units(text):
            a = cursor+len(_flat(text[:unit["start"]]))
            b = cursor+len(_flat(text[:unit["end"]]))
            pieces = [(x, y, row) for x, y, row in spans if x < b and y > a]
            if not pieces or any(x < a or y > b for x, y, _ in pieces):
                return None  # A token covering two words has no observed inner boundary.
            lexical = [row for _, _, row in pieces if any(ch.isalnum() for ch in row["word"])]
            if not lexical:
                return None
            if any(not all(_finite(row.get(key)) for key in ("start", "end", "probability")) for row in lexical):
                return None
            begin = min(row["start"] for row in lexical)+offset
            end = max(row["end"] for row in lexical)+offset
            probability = sum(row["probability"] for row in lexical)/len(lexical)
            line.append({"text": unit["text"], "t": begin, "end": end, "probability": probability})
        result.append(line)
        cursor += len(_flat(text))
    return result


def validate_line(source, words, duration, *, probability_gate=True):
    """Accept only complete lexical coverage and bounded observed intervals."""
    if not words or [word.get("text") for word in words] != [unit["text"] for unit in source_units(source["text"])]:
        return "text_mismatch"
    lower = max(0, source["t"]-1)
    upper = min(duration, source["end"]+1)
    previous = -1
    probabilities = []
    for word in words:
        begin, end = word.get("t"), word.get("end")
        if not _finite(begin) or not _finite(end) or begin < lower or end > upper or end-begin < .019 or end-begin > 12:
            return "word_bounds"
        if begin < previous-.001:
            return "non_monotone"
        previous = end
        if probability_gate:
            probability = word.get("probability")
            if not _finite(probability) or not 0 <= probability <= 1:
                return "probability"
            probabilities.append(probability)
    if probabilities and (min(probabilities) < MIN_WORD_PROBABILITY or sum(probabilities)/len(probabilities) < MIN_MEAN_PROBABILITY):
        return "low_confidence"
    return None


def map_qwen_words(source, vocabulary, raw_ms, repaired_positions, offset, timestamp_probabilities):
    """Use raw predictions only; a wrapper-repaired or zero-width word rejects the line."""
    units = source_units(source["text"])
    clean = lambda value: "".join(ch for ch in value if ch.isalnum() or ch == "'")
    if [clean(unit["text"]) for unit in units] != list(vocabulary) or len(raw_ms) != 2*len(units):
        return None, "text_mismatch"
    if repaired_positions:
        return None, "repaired_timestamps"
    if not timestamp_probabilities or any(not _finite(value) or not 0 <= value <= 1 for value in timestamp_probabilities):
        return None, "timestamp_probability"
    # These are timestamp-class posteriors, not calibrated lyric-match scores.
    if min(timestamp_probabilities) < .05 or sum(timestamp_probabilities)/len(timestamp_probabilities) < .2:
        return None, "weak_timestamp_support"
    words = []
    for index, unit in enumerate(units):
        if not _finite(raw_ms[2*index]) or not _finite(raw_ms[2*index+1]):
            return None, "word_bounds"
        words.append({"text": unit["text"], "t": offset+raw_ms[2*index]/1000, "end": offset+raw_ms[2*index+1]/1000})
    return words, None


def _prepare(request):
    if not isinstance(request, dict) or not _finite(request.get("duration")) or not .5 <= request["duration"] <= MAX_DURATION:
        raise ValueError("duration")
    media = request.get("media")
    if not isinstance(media, str) or len(media) > 4096 or "://" in media or not Path(media).is_file():
        raise ValueError("local_media")
    lyrics = request.get("lyrics")
    lines = lyrics.get("lines") if isinstance(lyrics, dict) else lyrics
    if not isinstance(lines, list) or not 1 <= len(lines) <= MAX_LINES:
        raise ValueError("lines")
    prepared = []
    previous = -1
    for index, line in enumerate(lines):
        if not isinstance(line, dict) or not isinstance(line.get("text"), str) or len(line["text"]) > 1000 or not _finite(line.get("t")):
            raise ValueError("line_shape")
        if not 0 <= line["t"] <= request["duration"] or line["t"] < previous:
            raise ValueError("line_order")
        previous = line["t"]
        end = line.get("end", lines[index+1].get("t") if index+1 < len(lines) else request["duration"])
        if not _finite(end) or not line["t"] <= end <= request["duration"] + .1:
            raise ValueError("line_end")
        prepared.append({**line, "end": end})
    return str(Path(media).resolve()), prepared


def _initialize_lines(request, sources, duration):
    """Keep validated earlier observations intact and target only missing rows."""
    result = copy.deepcopy(sources)
    seed = request.get("seed_lines")
    if seed is not None:
        if not isinstance(seed, list) or len(seed) != len(sources):
            raise ValueError("seed_shape")
        for index, (source, line) in enumerate(zip(sources, seed)):
            if not isinstance(line, dict) or line.get("text") != source["text"]:
                raise ValueError("seed_text")
            if line.get("words"):
                authentic = line.get("words") == source.get("words") and line.get("t") == source["t"]
                if not authentic and (not isinstance(line["words"], list) or validate_line(source, line["words"], duration, probability_gate=False)):
                    raise ValueError("seed_words")
                result[index] = copy.deepcopy(line)
    missing = [i for i, line in enumerate(result) if not _word_complete(line) and source_units(line["text"])]
    requested = request.get("missing_indices")
    if requested is not None:
        if not isinstance(requested, list) or any(type(i) is not int for i in requested) or requested != sorted(set(requested)):
            raise ValueError("missing_indices")
        if any(i not in missing for i in requested):
            raise ValueError("missing_indices")
        missing = requested
    return result, missing, sum(_word_complete(line) for line in result)


def _centered_indices(sources, index, duration):
    """Immediate known neighbours are context only; keep the window bounded."""
    candidates = [i for i in range(max(0, index-1), min(len(sources), index+2)) if source_units(sources[i]["text"])]
    while len(candidates) > 1:
        start = max(0, sources[candidates[0]]["t"]-.4)
        finish = min(duration, sources[candidates[-1]]["end"]+.4)
        if finish-start <= MAX_WINDOW and sum(len(sources[i]["text"]) for i in candidates) <= 900:
            break
        if candidates[0] == index: candidates.pop()
        elif candidates[-1] == index: candidates.pop(0)
        elif sources[index]["t"]-sources[candidates[0]]["t"] > sources[candidates[-1]]["end"]-sources[index]["end"]:
            candidates.pop(0)
        else: candidates.pop()
    return candidates


def _one_sided_indices(sources, index, duration):
    """Try genuinely different known-text context without changing any seed."""
    centered = _centered_indices(sources, index, duration)
    plans = []
    for indices in ([index-1, index], [index, index+1]):
        if any(i < 0 or i >= len(sources) for i in indices): continue
        if any(not source_units(sources[i]["text"]) for i in indices): continue
        start, end = max(0, sources[indices[0]]["t"]-.4), min(duration, sources[indices[-1]]["end"]+.4)
        if .5 <= end-start <= MAX_WINDOW and sum(len(sources[i]["text"]) for i in indices) <= 900 and indices != centered:
            plans.append(indices)
    return plans


def _finish_response(response, sources, todo, *, deadline_exceeded):
    result, metrics = response["lines"], response["metrics"]
    eligible = [i for i, line in enumerate(sources) if source_units(line["text"])]
    response["accepted_lines"] = sum(_word_complete(result[i]) for i in eligible)
    metrics["accepted_new_lines"] = metrics["ct2_lines"]+metrics["qwen_lines"]
    metrics["eligible_lines"], metrics["attempted_lines"] = len(eligible), len(todo)
    metrics["line_coverage"] = response["accepted_lines"]/len(eligible) if eligible else 0
    metrics["accepted_words"] = sum(len(result[i].get("words", [])) for i in eligible if _word_complete(result[i]))
    metrics["source_words"] = sum(len(source_units(sources[i]["text"])) for i in eligible)
    metrics["word_coverage"] = metrics["accepted_words"]/metrics["source_words"] if metrics["source_words"] else 0
    completed = sorted(set(metrics.get("completed_indices", [])))
    metrics["completed_indices"] = completed
    metrics["deferred_indices"] = [i for i in todo if i not in completed and not _word_complete(result[i])]
    metrics["deadline_exceeded"] = bool(deadline_exceeded)
    exhausted = bool(todo and metrics.get("planned_pass") == MAX_STRATEGIES and all(i in completed or _word_complete(result[i]) for i in todo)
                     and not deadline_exceeded and not metrics["engine_failures"] and not metrics["decode_failures"])
    metrics["strategies_exhausted"] = response["strategies_exhausted"] = exhausted
    return _finalize_state(response, has_work=bool(todo), deadline_exceeded=deadline_exceeded)


def _language(request, lines):
    given = str(request.get("language") or "").lower()
    if given in ("fr", "french", "fra", "fre"): return "fr"
    if given in ("en", "english", "eng"): return "en"
    text = " ".join(line["text"] for line in lines[:80]).lower()
    words = re.findall(r"[\w']+", text)
    french = sum(word in {"je", "tu", "nous", "vous", "les", "des", "une", "pas", "que", "dans", "pour", "avec", "c'est", "j'ai"} for word in words)
    english = sum(word in {"the", "and", "you", "your", "that", "with", "have", "don't", "i'm", "i've", "it's", "this"} for word in words)
    return "fr" if french > english+1 else "en"


def _gpu_free():
    try:
        value = subprocess.check_output(["nvidia-smi", "--query-gpu=memory.free", "--format=csv,noheader,nounits"],
                                        timeout=5, text=True, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        return float(value.strip().splitlines()[0])
    except (OSError, ValueError, subprocess.SubprocessError):
        return 0


def _decode(media, start, finish):
    import numpy as np
    exe = os.environ.get("CV_FFMPEG") or (r"C:\ffmpeg\bin\ffmpeg.exe" if Path(r"C:\ffmpeg\bin\ffmpeg.exe").is_file() else shutil.which("ffmpeg"))
    if not exe: raise RuntimeError("ffmpeg_unavailable")
    command = [exe, "-hide_banner", "-nostdin", "-loglevel", "error", "-ss", str(start), "-t", str(finish-start),
               "-i", media, "-vn", "-sn", "-dn", "-ac", "1", "-ar", "16000", "-f", "f32le", "pipe:1"]
    result = subprocess.run(command, capture_output=True, timeout=12, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    if result.returncode or len(result.stdout) > 16000*4*(MAX_WINDOW+1): raise RuntimeError("audio_decode")
    audio = np.frombuffer(result.stdout, dtype=np.float32).copy()
    if len(audio) < 8000 or not np.isfinite(audio).all(): raise RuntimeError("invalid_audio")
    if float(np.sqrt(np.mean(audio.astype(np.float64)**2))) < .0035: raise RuntimeError("quiet_audio")
    return audio


def _ct2_alignment(model, audio, text, language):
    import numpy as np
    from faster_whisper.tokenizer import Tokenizer
    tokenizer = Tokenizer(model.hf_tokenizer, model.model.is_multilingual, task="transcribe", language=language)
    tokens = tokenizer.encode(" "+text)
    if not 1 <= len(tokens) <= 320: raise ValueError("token_limit")
    frames = round(len(audio)/model.feature_extractor.hop_length)
    if not 50 <= frames <= 3000: raise ValueError("audio_frames")
    features = model.feature_extractor(audio)[:, :frames]
    features = np.pad(features, ((0, 0), (0, model.feature_extractor.nb_max_frames-features.shape[-1])))
    raw = model.find_alignment(tokenizer, [tokens], model.encode(np.ascontiguousarray(features)), frames)
    if len(raw) != 1 or [token for word in raw[0] for token in word["tokens"]] != tokens: raise ValueError("token_mismatch")
    return raw[0]


def infer(request):
    media, sources = _prepare(request)
    result, todo, seeded = _initialize_lines(request, sources, request["duration"])
    planned_pass = request.get("planned_pass", 1)
    if type(planned_pass) is not int or not 1 <= planned_pass <= MAX_STRATEGIES: raise ValueError("planned_pass")
    metrics = {"ct2_lines": 0, "qwen_lines": 0, "rejections": {}, "original_t": {}, "alignment": "estimated", "confidence_calibrated": False,
               "relaxed_gate_candidates": [], "relaxed_gate_applied": False,
               "quality_attempts": 0, "engine_failures": 0, "decode_attempts": 0, "decode_failures": 0, "seed_lines": seeded,
               "ct2_retry_attempts": 0, "ct2_retry_lines": 0, "method_revision": METHOD_REVISION,
               "planned_pass": planned_pass, "centered_attempted_lines": 0, "centered_unavailable_indices": [],
               "completed_indices": [], "one_sided_attempts": 0}
    response = {"ok": True, "state": "ready", "reason": "line_fallback", "lines": result, "metrics": metrics, "accepted_lines": 0}
    if not todo:
        return _finish_response(response, sources, todo, deadline_exceeded=False)
    def reject(reason): metrics["rejections"][reason] = metrics["rejections"].get(reason, 0)+1
    def audio_window(start, finish):
        metrics["decode_attempts"] += 1
        try:
            return _decode(media, start, finish)
        except (OSError, RuntimeError, subprocess.SubprocessError) as exc:
            if _error_code(exc) == "quiet_audio": metrics["quality_attempts"] += 1
            else: metrics["decode_failures"] += 1
            raise
    def accept(index, words, engine):
        source = sources[index]
        metrics["original_t"][str(index)] = source["t"]
        result[index] = {**source, "source_index": index, "t": min(source["t"], words[0]["t"]),
                         "end": max(source["end"], words[-1]["end"]),
                         "words": [{"text": word["text"], "t": round(word["t"], 3), "end": round(word["end"], 3)} for word in words],
                         "alignment": "estimated", "timing_source": engine, "confidence_calibrated": False}
        metrics[engine+"_lines"] += 1
        metrics["completed_indices"].append(index)
    if _gpu_free() < 3072:
        return {**response, "ok": False, "state": "busy", "reason": "gpu_headroom"}
    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", OMP_NUM_THREADS="4")
    runtime = request.get("runtime_path")
    if not isinstance(runtime, str) or not Path(runtime).is_dir(): raise ValueError("runtime_path")
    sys.path.insert(0, str(Path(runtime).resolve()))
    language = _language(request, sources); metrics["language"] = language
    deadline = time.monotonic()+215
    model = None
    try:
        from faster_whisper import WhisperModel
        models = [p.parent for p in (ROOT/"cache/whisper").rglob("model.bin") if (p.parent/"tokenizer.json").is_file()]
        if len(models) != 1: raise RuntimeError("existing_ct2_model_unavailable")
        stamp = time.monotonic()
        model = WhisperModel(str(models[0]), device="cuda", compute_type="int8_float16", num_workers=1, cpu_threads=4, local_files_only=True)
        metrics["ct2_load_seconds"] = round(time.monotonic()-stamp, 3)
        cursor = 0
        singletons = set()
        while cursor < len(todo) and time.monotonic() < deadline:
            target = todo[cursor]
            if planned_pass == 3:
                cursor += 1
                failed = False
                plans = _one_sided_indices(sources, target, request["duration"])
                for indices in plans:
                    if time.monotonic() >= deadline: break
                    start = max(0, sources[indices[0]]["t"]-.4)
                    finish = min(request["duration"], sources[indices[-1]]["end"]+.4)
                    metrics["one_sided_attempts"] += 1
                    try:
                        audio = audio_window(start, finish)
                        texts = [sources[index]["text"] for index in indices]
                        raw = _ct2_alignment(model, audio, " ".join(texts), language)
                        metrics["quality_attempts"] += 1
                        mapped = map_ct2_words(texts, raw, start)
                        if mapped is None: raise ValueError("text_mismatch")
                        words = mapped[indices.index(target)]
                        reason = validate_line(sources[target], words, request["duration"])
                        if reason: reject(reason)
                        else:
                            accept(target, words, "ct2"); break
                    except (ValueError, RuntimeError, OSError, subprocess.SubprocessError) as exc:
                        code = _error_code(exc)
                        if not isinstance(exc, ValueError) and code != "quiet_audio":
                            failed = True
                            metrics["engine_failures"] += 1
                        reject(code)
                if not failed and time.monotonic() < deadline:
                    metrics["completed_indices"].append(target)
                continue
            indices = _centered_indices(sources, target, request["duration"]) if planned_pass == 2 else [target]
            cursor += 1
            if planned_pass == 2 and len(indices) < 2:
                metrics["centered_unavailable_indices"].append(target)
                metrics["completed_indices"].append(target)
                reject("no_distinct_context"); continue
            start = max(0, sources[indices[0]]["t"]-.4)
            finish = min(request["duration"], sources[indices[-1]]["end"]+.4)
            while planned_pass == 1 and cursor < len(todo):
                candidate = todo[cursor]
                proposed = min(request["duration"], sources[candidate]["end"]+.4)
                if candidate != indices[-1]+1 or proposed-start > MAX_WINDOW or sum(len(sources[i]["text"]) for i in indices)+len(sources[candidate]["text"]) > 900: break
                indices.append(candidate); cursor += 1; finish = proposed
            if len(indices) == 1:
                singletons.add(indices[0])
            if not .5 <= finish-start <= MAX_WINDOW:
                if planned_pass == 2: metrics["completed_indices"].append(target)
                reject("window_length"); continue
            try:
                audio = audio_window(start, finish)
                texts = [sources[index]["text"] for index in indices]
                raw = _ct2_alignment(model, audio, " ".join(texts), language)
                metrics["quality_attempts"] += 1
                if planned_pass == 2:
                    metrics["centered_attempted_lines"] += 1
                    metrics["completed_indices"].append(target)
                mapped = map_ct2_words(texts, raw, start)
                if mapped is None: raise ValueError("text_mismatch")
                for index, words in zip(indices, mapped):
                    if planned_pass == 2 and index != target: continue
                    reason = validate_line(sources[index], words, request["duration"])
                    if reason == "low_confidence":
                        probabilities = [word["probability"] for word in words]
                        if min(probabilities) >= .08 and sum(probabilities)/len(probabilities) >= .65 and sum(value < .15 for value in probabilities) == 1:
                            metrics["relaxed_gate_candidates"].append({"source_index": index, "minimum": min(probabilities),
                                                                       "mean": sum(probabilities)/len(probabilities), "word_count": len(words)})
                    if reason: reject(reason)
                    else: accept(index, words, "ct2")
            except (ValueError, RuntimeError, OSError, subprocess.SubprocessError) as exc:
                if isinstance(exc, RuntimeError) and _error_code(exc) != "quiet_audio":
                    metrics["engine_failures"] += 1
                elif planned_pass == 2 and _error_code(exc) == "quiet_audio":
                    metrics["completed_indices"].append(target)
                reject(_error_code(exc))
        # A short phrase can fail inside a long block yet have strong evidence
        # in its own audio window. Retry only those missing phrases, with the
        # same probability/bounds gates; never repeat an identical singleton.
        for index in todo:
            if planned_pass != 1: break
            if time.monotonic() >= deadline: break
            if _word_complete(result[index]) or index in singletons: continue
            source = sources[index]
            start, finish = max(0, source["t"]-.4), min(request["duration"], source["end"]+.4)
            if not .5 <= finish-start <= MAX_WINDOW: continue
            metrics["ct2_retry_attempts"] += 1
            try:
                audio = audio_window(start, finish)
                raw = _ct2_alignment(model, audio, source["text"], language)
                metrics["quality_attempts"] += 1
                mapped = map_ct2_words([source["text"]], raw, start)
                if mapped is None: raise ValueError("text_mismatch")
                words = mapped[0]
                reason = validate_line(source, words, request["duration"])
                if reason: reject(reason)
                else:
                    accept(index, words, "ct2")
                    metrics["ct2_retry_lines"] += 1
            except (ValueError, RuntimeError, OSError, subprocess.SubprocessError) as exc:
                if isinstance(exc, RuntimeError) and _error_code(exc) != "quiet_audio":
                    metrics["engine_failures"] += 1
                reject(_error_code(exc))
    except Exception as exc:
        metrics["engine_failures"] += 1
        reject(type(exc).__name__+":ct2")
    finally:
        if model is not None:
            try: model.model.unload_model()
            except Exception: pass
            del model
        gc.collect()
    remaining = [index for index in todo if not _word_complete(result[index])]
    if remaining and planned_pass == 1 and time.monotonic() < deadline and _gpu_free() >= 3072:
        qwen = None
        try:
            import numpy as np
            import torch
            from qwen_asr import Qwen3ForcedAligner
            torch.set_num_threads(4)
            model_path = request.get("model_path")
            if not isinstance(model_path, str) or not (Path(model_path)/"model.safetensors").is_file(): raise RuntimeError("qwen_model_unavailable")
            stamp = time.monotonic()
            qwen = Qwen3ForcedAligner.from_pretrained(model_path, dtype=torch.bfloat16, device_map="cuda:0", attn_implementation="sdpa",
                                                      local_files_only=True, trust_remote_code=False, use_safetensors=True)
            metrics["qwen_load_seconds"] = round(time.monotonic()-stamp, 3)
            for index in remaining:
                if time.monotonic() >= deadline: break
                source = sources[index]
                start, finish = max(0, source["t"]-.4), min(request["duration"], source["end"]+.4)
                if not .5 <= finish-start <= MAX_WINDOW:
                    reject("window_length"); metrics["completed_indices"].append(index); continue
                try:
                    audio = audio_window(start, finish)
                    vocabulary, text = qwen.aligner_processor.encode_timestamp(source["text"], "French" if language == "fr" else "English")
                    inputs = qwen.processor(text=[text], audio=[audio], return_tensors="pt", padding=True).to(qwen.model.device).to(qwen.model.dtype)
                    with torch.inference_mode():
                        logits = qwen.model.thinker(**inputs).logits[0]
                        selected = logits[inputs["input_ids"][0] == qwen.timestamp_token_id].float()
                        probabilities = selected.softmax(-1).max(-1).values.cpu().numpy().tolist()
                        raw = (selected.argmax(-1)*qwen.timestamp_segment_time).cpu().numpy()
                    metrics["quality_attempts"] += 1
                    metrics["completed_indices"].append(index)
                    fixed = qwen.aligner_processor.fix_timestamp(raw.copy())
                    repairs = [i for i, (a, b) in enumerate(zip(raw, fixed)) if abs(a-b) > .001]
                    words, reason = map_qwen_words(source, vocabulary, raw.tolist(), repairs, start, probabilities)
                    if reason is None: reason = validate_line(source, words, request["duration"], probability_gate=False)
                    if reason: reject(reason)
                    else: accept(index, words, "qwen")
                except (ValueError, RuntimeError, OSError, subprocess.SubprocessError) as exc:
                    if isinstance(exc, RuntimeError) and _error_code(exc) != "quiet_audio":
                        metrics["engine_failures"] += 1
                    elif _error_code(exc) == "quiet_audio":
                        metrics["completed_indices"].append(index)
                    reject(_error_code(exc))
        except Exception as exc:
            metrics["engine_failures"] += 1
            reject(type(exc).__name__+":qwen")
        finally:
            if qwen is not None: del qwen
            gc.collect()
            if "torch" in sys.modules: sys.modules["torch"].cuda.empty_cache()
    return _finish_response(response, sources, todo, deadline_exceeded=time.monotonic() >= deadline)


def main():
    # Keep model/library progress on stderr; stdout is exactly one bounded JSON.
    from contextlib import redirect_stdout
    try:
        raw = sys.stdin.buffer.read(MAX_INPUT+1)
        if len(raw) > MAX_INPUT: raise ValueError("input_limit")
        request = json.loads(raw)
        with redirect_stdout(sys.stderr): result = infer(request)
    except Exception as exc:
        result = {"ok": False, "state": "failed", "reason": _error_code(exc), "lines": [], "metrics": {}, "accepted_lines": 0}
    try:
        encoded = json.dumps(result, ensure_ascii=False, allow_nan=False).encode("utf-8")
    except (ValueError, TypeError, UnicodeError):
        encoded = b'{"ok":false,"state":"failed","reason":"output_format","lines":[],"metrics":{},"accepted_lines":0}'
    # Windows redirected stdout may default to cp1252; the wire contract is UTF-8.
    sys.stdout.buffer.write(encoded)


if __name__ == "__main__": main()

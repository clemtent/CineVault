"""Read bounded local lyrics without creating word timings that the source lacks.

TTML and enhanced LRC can provide actual word/phrase intervals. Ordinary LRC
remains line-synchronised; plain lyrics remain static. Positive LRC offsets
advance the display. Apple lyric TTML uses absolute clock values; ordinary
TTML uses the parent's time container. No network lookup or media mutation.

TTML voices are flat cues with id/role/agent; nested x-bg cues refer to their
lead through parent, never through a mixed text/word list. Adjacent timed
syllables share a presentation group. Parentheses in LRC are typography hints,
not a claim that a separate backing voice or word clock was detected.
"""
from __future__ import annotations

import math
import re
import stat
import unicodedata
import xml.etree.ElementTree as ET
from pathlib import Path

MAX_BYTES = 2 * 1024 * 1024
MAX_TIME = 24 * 60 * 60
MAX_LINES = 5000
MAX_NODES = 30000
MAX_DEPTH = 64
PARSER_REVISION = 3  # Apple absolute clocks, annotation lanes and post-lead backing vocals.
_BARE_SECONDS = re.compile(r"(?:\d+(?:\.\d+)?|\.\d+)")
_STAMP = r"(\d{1,4}):([0-5]?\d)(?:[.:](\d{1,6}))?"
_LRC_TIME = re.compile(r"\[" + _STAMP + r"\]")
_WORD_TIME = re.compile(r"<" + _STAMP + r">")
_META = re.compile(r"\[(?:ar|al|ti|au|by|re|ve|length|offset):[^\]]*\]", re.I)
_BAD_XML = re.compile(r"<!\s*(?:DOCTYPE|ENTITY)\b", re.I)
_SPACE = re.compile(r"\s+")
_BIDI = set("\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069")


def _presentation(line: dict) -> None:
    """Typography hints never claim an ad-lib or add an audio timestamp."""
    annotations = [{"text": match[0], "type": "parenthetical", "presentationOnly": True}
                   for match in re.finditer(r"\([^()\n]{1,160}\)|（[^（）\n]{1,160}）", line["text"])]
    if annotations:
        existing = line.get("annotations", [])
        line["annotations"] = (existing + [item for item in annotations if item not in existing])[:64]
    words = line.get("words", [])
    if len(words) < 2:
        return
    groups, group, cursor, previous_end = [], 0, 0, None
    for word in words:
        text = word["text"].strip()
        start = line["text"].find(text, cursor)
        if start < 0:
            return
        if previous_end is not None and any(ch.isspace() for ch in line["text"][previous_end:start]):
            group += 1
        groups.append(group)
        cursor = start + len(text)
        previous_end = cursor
    counts = {}
    for group in groups:
        counts[group] = counts.get(group, 0) + 1
    for word, group in zip(words, groups):
        if counts[group] > 1:
            word["group"] = group


class LyricsFormatError(ValueError):
    """The local sidecar is unsupported, malformed, or exceeds safe limits."""


def _decode(value: str | bytes, replace: bool = False) -> str:
    if isinstance(value, bytes):
        if len(value) > MAX_BYTES:
            raise LyricsFormatError("lyrics too large")
        try:
            text = value.decode("utf-16" if value.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig", errors="replace" if replace else "strict")
        except UnicodeError as error:
            raise LyricsFormatError("unsupported lyrics encoding") from error
    elif isinstance(value, str):
        text = value.lstrip("\ufeff")
        if len(text.encode("utf-8", errors="replace")) > MAX_BYTES:
            raise LyricsFormatError("lyrics too large")
    else:
        raise LyricsFormatError("invalid lyrics input")
    if "\x00" in text:
        raise LyricsFormatError("invalid null character")
    return text


def _clean(text: str, strip: bool = True) -> str:
    text = unicodedata.normalize("NFC", "".join(
        ch for ch in text if ch not in _BIDI and not (0xD800 <= ord(ch) <= 0xDFFF)
        and (unicodedata.category(ch) != "Cc" or ch in "\n\r\t")
    ))
    result = _SPACE.sub(" ", text)
    if len(result) > 8192:
        raise LyricsFormatError("lyrics line too long")
    return result.strip() if strip else result


def empty_lyrics(source: str = "none") -> dict:
    return {"lrc": "", "plain": "", "synced": False, "lines": [], "sync_level": "none", "source": source}


def plain_lyrics(text: str, source: str = "online") -> dict:
    raw = _decode(text or "")
    lines = [{"t": -1, "text": value} for line in raw.splitlines() if (value := _clean(line))]
    if len(lines) > MAX_LINES:
        raise LyricsFormatError("too many lyric lines")
    for line in lines:
        _presentation(line)
    result = empty_lyrics(source)
    result.update(plain="\n".join(line["text"] for line in lines), lines=lines)
    return result


def _finish(lines: list[dict], source: str, lrc: str = "") -> dict:
    if len(lines) > MAX_LINES:
        raise LyricsFormatError("too many lyric lines")
    if not lines:
        return empty_lyrics(source)
    timed = [line for line in lines if line["t"] >= 0]
    if not timed:
        for line in lines:
            _presentation(line)
        result = empty_lyrics(source)
        result.update(plain="\n".join(line["text"] for line in lines), lines=lines)
        return result
    # Stable sort deliberately keeps simultaneous voices and repeated cue order.
    timed.sort(key=lambda line: line["t"])
    next_starts, following = [None] * len(timed), {}
    for index in range(len(timed) - 1, -1, -1):
        line = timed[index]
        channel = (line.get("role", "lead"), line.get("agent"))
        later, last_time = following.get(channel, (None, None))
        if last_time is not None and last_time > line["t"]:
            later = last_time
        next_starts[index] = later
        following[channel] = (later, line["t"])
    for index, line in enumerate(timed):
        line["t"] = round(max(0.0, line["t"]), 6)
        next_start = next_starts[index]
        if "end" not in line and next_start is not None:
            line["end"] = next_start
        words = line.get("words", [])
        for wi, word in enumerate(words):
            word["t"] = round(max(0.0, word["t"]), 6)
            if "end" not in word:
                boundary = words[wi + 1]["t"] if wi + 1 < len(words) else line.get("end")
                if boundary is not None and boundary > word["t"]:
                    word["end"] = boundary
            if "end" in word:
                if word["end"] <= word["t"]:
                    word.pop("end")
                else:
                    word["end"] = round(word["end"], 6)
        if "end" in line:
            if line["end"] <= line["t"]:
                line.pop("end")
            else:
                line["end"] = round(line["end"], 6)
        _presentation(line)
    if not lrc:
        def stamp(t):
            ms = round(t * 1000)
            return f"[{ms // 60000:02d}:{ms // 1000 % 60:02d}.{ms % 1000:03d}]"
        lrc = "\n".join(stamp(line["t"]) + line["text"] for line in timed)
    return {"lrc": lrc, "plain": "", "synced": True, "lines": timed,
            "sync_level": "word" if any(line.get("words") for line in timed) else "line", "source": source}


def _lrc_seconds(match) -> float:
    value = int(match[1]) * 60 + int(match[2])
    if match[3]:
        value += int(match[3]) / (10 ** len(match[3]))
    if value > MAX_TIME:
        raise LyricsFormatError("lyrics timestamp too large")
    return value


def parse_lrc(value: str | bytes) -> dict:
    text = _decode(value, replace=True)
    offsets = re.findall(r"\[offset:\s*([+-]?\d{1,9})\s*\]", text, re.I)
    offset = int(offsets[-1]) / 1000 if offsets else 0.0
    if abs(offset) > MAX_TIME:
        raise LyricsFormatError("lyrics offset too large")
    lines, static = [], []
    for raw in text.splitlines():
        stamps = list(_LRC_TIME.finditer(raw))
        payload = _META.sub("", _LRC_TIME.sub("", raw))
        marks = list(_WORD_TIME.finditer(payload))
        clean_text = _clean(_WORD_TIME.sub("", payload))
        if not stamps:
            if clean_text:
                static.append(clean_text)
                if len(static) > MAX_LINES:
                    raise LyricsFormatError("too many lyric lines")
            continue
        if not clean_text:
            # Blank time markers still bound the previous line, without a fake lyric.
            lines.extend({"t": max(0.0, _lrc_seconds(stamp) - offset), "text": ""} for stamp in stamps)
            if len(lines) > MAX_LINES:
                raise LyricsFormatError("too many lyric lines")
            continue
        base = _lrc_seconds(stamps[0])
        for stamp in stamps:
            delta = _lrc_seconds(stamp) - base
            line = {"t": max(0.0, _lrc_seconds(stamp) - offset), "text": clean_text}
            if marks and not _clean(payload[:marks[0].start()]):
                words = []
                for index, mark in enumerate(marks):
                    following = marks[index + 1] if index + 1 < len(marks) else None
                    word_text = _clean(payload[mark.end():following.start() if following else len(payload)], strip=False)
                    if not word_text.strip():
                        continue
                    word = {"t": max(0.0, _lrc_seconds(mark) + delta - offset), "text": word_text}
                    if following:
                        end = _lrc_seconds(following) + delta - offset
                        if end > word["t"]:
                            word["end"] = end
                    words.append(word)
                if words and all(words[i]["t"] <= words[i + 1]["t"] for i in range(len(words) - 1)):
                    words[0]["text"] = words[0]["text"].lstrip()
                    words[-1]["text"] = words[-1]["text"].rstrip()
                    for index in range(1, len(words)):
                        if words[index - 1]["text"].endswith(" "):
                            words[index]["text"] = words[index]["text"].lstrip()
                    line["words"] = words
                    if not _clean(payload[marks[-1].end():]):
                        end = _lrc_seconds(marks[-1]) + delta - offset
                        if end > line["t"]:
                            line["end"] = end
            lines.append(line)
            if len(lines) > MAX_LINES:
                raise LyricsFormatError("too many lyric lines")
    return _finish(lines, "sidecar_lrc", text) if lines else plain_lyrics("\n".join(static), "sidecar_lrc")


def _local(name: str) -> str:
    return name.rsplit("}", 1)[-1]


def _attribute(element, name: str) -> str | None:
    return next((value for key, value in element.attrib.items() if _local(key) == name), None)


def _time(value: str, rates: dict) -> float:
    value = value.strip()
    clock = re.fullmatch(r"(?:(\d{1,3}):)?([0-5]?\d):([0-5]\d)(?:\.(\d{1,9}))?", value)
    frames = re.fullmatch(r"(\d{1,3}):([0-5]\d):([0-5]\d):(\d{1,3})(?:\.(\d+))?", value)
    offset = re.fullmatch(r"(\d+(?:\.\d+)?|\.\d+)(ms|h|m|s|f|t)", value)
    if clock:
        result = int(clock[1] or 0) * 3600 + int(clock[2]) * 60 + int(clock[3])
        result += int(clock[4]) / 10 ** len(clock[4]) if clock[4] else 0
    elif frames:
        if int(frames[4]) >= rates["nominal"] or (frames[5] and int(frames[5]) >= rates["subframe"]):
            raise LyricsFormatError("invalid TTML frame")
        result = int(frames[1]) * 3600 + int(frames[2]) * 60 + int(frames[3])
        result += (int(frames[4]) + (int(frames[5]) / rates["subframe"] if frames[5] else 0)) / rates["frame"]
    elif offset:
        multipliers = {"ms": .001, "s": 1, "m": 60, "h": 3600, "f": 1 / rates["frame"], "t": 1 / rates["tick"]}
        result = float(offset[1]) * multipliers[offset[2]]
    elif rates.get("apple") and _BARE_SECONDS.fullmatch(value):
        # Apple lyric TTML uses 29.898 as well as 0:29.898. Both are
        # authentic absolute media clocks; plain TTML still requires units.
        result = float(value)
    else:
        raise LyricsFormatError("unsupported TTML timestamp")
    if not math.isfinite(result) or not 0 <= result <= MAX_TIME:
        raise LyricsFormatError("TTML timestamp out of bounds")
    return result


def parse_ttml(value: str | bytes) -> dict:
    text = _decode(value)
    if _BAD_XML.search(text):
        raise LyricsFormatError("XML declarations and entities are forbidden")
    try:
        root = ET.fromstring(text)
    except ET.ParseError as error:
        raise LyricsFormatError("invalid TTML XML") from error
    if _local(root.tag) != "tt":
        raise LyricsFormatError("not a TTML document")
    nodes, pending = 0, [(root, 1)]
    while pending:
        element, depth = pending.pop()
        nodes += 1
        if nodes > MAX_NODES or depth > MAX_DEPTH:
            raise LyricsFormatError("TTML structure too large")
        pending.extend((child, depth + 1) for child in element)
    try:
        nominal = float(_attribute(root, "frameRate") or 30)
        subframe = float(_attribute(root, "subFrameRate") or 1)
        tick = float(_attribute(root, "tickRate") or 1)
        multiplier = (_attribute(root, "frameRateMultiplier") or "1 1").split()
        if len(multiplier) != 2:
            raise ValueError()
        factor = float(multiplier[0]) / float(multiplier[1])
        if not all(math.isfinite(v) and 0 < v <= 1000000 for v in (nominal, subframe, tick, factor)) or nominal > 1000 or nominal * factor > 1000:
            raise ValueError()
    except (ValueError, ZeroDivisionError) as error:
        raise LyricsFormatError("invalid TTML rate") from error
    if (_attribute(root, "timeBase") or "media") not in ("media", "smpte"):
        raise LyricsFormatError("unsupported TTML time base")
    rates = {"nominal": nominal, "frame": nominal * factor, "subframe": subframe, "tick": tick}
    apple = bool(re.search(r"xmlns(?::[\w.-]+)?\s*=\s*[\"']https?://(?:itunes\.apple\.com|music\.apple\.com)/lyric-ttml[^\"']*[\"']", text))
    rates["apple"] = apple
    lines = []
    paragraph_number = 0

    def timing(element, base, parent_end):
        begin, end, dur = (_attribute(element, key) for key in ("begin", "end", "dur"))
        start = _time(begin, rates) if begin else 0.0
        start += 0 if apple and begin and (":" in begin or _BARE_SECONDS.fullmatch(begin.strip())) else base
        finish = None
        if end:
            finish = _time(end, rates) + (0 if apple and (":" in end or _BARE_SECONDS.fullmatch(end.strip())) else base)
        if dur:
            duration_end = start + _time(dur, rates)
            finish = duration_end if finish is None else min(finish, duration_end)
        if parent_end is not None:
            finish = parent_end if finish is None else min(finish, parent_end)
        if start > MAX_TIME or (finish is not None and finish > MAX_TIME):
            raise LyricsFormatError("TTML timeline out of bounds")
        return start, finish, bool(begin or end or dur)

    def annotation_kind(element):
        roles = (_attribute(element, "role") or "").split()
        if "x-translation" in roles:
            return "translation"
        if any(role in ("x-transliteration", "x-roman", "x-romanization") for role in roles):
            return "transliteration"
        if _attribute(element, "ruby") in ("text", "textContainer", "delimiter"):
            return "ruby"
        return None

    def contents(element, allow_annotation=False):
        kind = annotation_kind(element)
        if kind and not allow_annotation:
            return ""
        chunks = [element.text or ""]
        for child in element:
            if _local(child.tag) == "span":
                chunks.append(contents(child, allow_annotation and kind == "ruby" and annotation_kind(child) == "ruby"))
            elif _local(child.tag) == "br":
                chunks.append(" ")
            chunks.append(child.tail or "")
        return "".join(chunks)

    def paragraph(element, start, finish, explicit, inherited, inherited_agent=None, inherited_role="lead", global_end=None):
        nonlocal paragraph_number
        number = paragraph_number
        paragraph_number += 1
        primary_agent = _attribute(element, "agent") or inherited_agent
        primary_role = "background" if inherited_role == "background" or "x-bg" in (_attribute(element, "role") or "").split() else "lead"
        lanes, background_number = {}, 0

        def lane(role, agent, background_key):
            key = (role, agent, background_key)
            if key not in lanes:
                lanes[key] = {"id": f"ttml-p{number}-v{len(lanes)}", "role": role, "agent": agent,
                              "parts": [], "words": [], "annotations": [], "prefix": "", "primary": key == (primary_role, primary_agent, None)}
            return lanes[key]

        primary = lane(primary_role, primary_agent, None)

        def annotations(parent, target, include_self=False):
            for child in (parent,) if include_self else parent:
                if _local(child.tag) != "span":
                    continue
                kind = annotation_kind(child)
                if kind:
                    text = _clean(contents(child, True))
                    if text and len(target["annotations"]) < 64:
                        item = {"type": kind, "text": text, "presentationOnly": True}
                        language = _attribute(child, "lang")
                        if language:
                            item["lang"] = _clean(language)[:64]
                        if item not in target["annotations"]:
                            target["annotations"].append(item)
                else:
                    annotations(child, target)

        def audible_descendants(parent):
            for child in parent:
                if _local(child.tag) == "span" and not annotation_kind(child):
                    yield child
                    yield from audible_descendants(child)

        def ruby_clock(parent, base, parent_end):
            # A ruby container explicitly pairs its written base with a timed
            # pronunciation. Keep that base as one display group and reuse only
            # the supplied first/last clocks; never split written characters or
            # interpolate missing syllables from annotation text.
            if _attribute(parent, "ruby") != "container":
                return None
            bases = [child for child in parent if _attribute(child, "ruby") in ("base", "baseContainer")]
            if len(bases) != 1:
                return None
            intervals = []

            def ruby_spans(node, current, bound):
                for child in node:
                    if _local(child.tag) != "span":
                        continue
                    cs, ce, own = timing(child, current, bound)
                    if _attribute(child, "ruby") == "text" and _attribute(child, "begin") is not None and _clean(contents(child, True)):
                        if ce is None or ce > cs:
                            explicit_end = _attribute(child, "end") is not None or _attribute(child, "dur") is not None
                            intervals.append((cs, ce if explicit_end else None))
                    else:
                        ruby_spans(child, cs, ce)

            for child in parent:
                if _attribute(child, "ruby") == "textContainer":
                    ruby_spans(child, base, parent_end)
                elif _attribute(child, "ruby") == "text" and _attribute(child, "begin") is not None:
                    # TTML also permits a single text child without textContainer.
                    cs, ce, own = timing(child, base, parent_end)
                    if ce is None or ce > cs:
                        explicit_end = _attribute(child, "end") is not None or _attribute(child, "dur") is not None
                        intervals.append((cs, ce if explicit_end else None))
            if not intervals:
                return None
            return min(item[0] for item in intervals), max(item[1] for item in intervals) if all(item[1] is not None for item in intervals) else None

        def plain(fragment, target):
            fragment = _clean(fragment, strip=False)
            target["parts"].append(fragment)
            # Whitespace and punctuation belong to the adjacent timed syllable;
            # untimed lexical text stays only in the line's plain copy.
            if not any(ch.isalnum() for ch in fragment):
                if target["words"]:
                    word = target["words"][-1]
                    word["text"] = _clean(word["text"] + fragment, strip=False)
                else:
                    target["prefix"] += fragment

        def spans(parent, base, parent_end, role, agent, background_key=None, word_bound=None):
            nonlocal background_number
            target = lane(role, agent, background_key)
            plain(parent.text or "", target)
            cursor = base
            sequential = _attribute(parent, "timeContainer") == "seq"
            for child in parent:
                if _local(child.tag) == "br":
                    plain(" ", target)
                elif _local(child.tag) == "span":
                    if annotation_kind(child):
                        annotations(child, target, True)
                        plain(child.tail or "", target)
                        continue
                    child_role = "background" if role == "background" or "x-bg" in (_attribute(child, "role") or "").split() else "lead"
                    independent_background = apple and role != "background" and child_role == "background"
                    # Apple paragraph end describes the lead voice. An explicitly
                    # timed backing voice can continue beyond it; the body/root
                    # media bound still applies. Standard TTML stays parent-relative.
                    child_parent_end = global_end if independent_background else parent_end
                    cs, ce, own = timing(child, cursor if sequential else base, child_parent_end)
                    child_key = background_key
                    if child_role == "background" and role != "background":
                        background_number += 1
                        child_key = background_number
                    voice = _attribute(child, "agent") or agent
                    child_lane = lane(child_role, voice, child_key)
                    has_own_end = _attribute(child, "end") is not None or _attribute(child, "dur") is not None
                    child_bound = ce if has_own_end else global_end if independent_background else word_bound
                    rich_descendant = any(_local(desc.tag) == "span" and any(_attribute(desc, name) is not None for name in ("begin", "agent", "role"))
                                          for desc in audible_descendants(child))
                    fragment = _clean(contents(child), strip=False)
                    ruby_interval = ruby_clock(child, cs, ce) if not own and not rich_descendant else None
                    if ruby_interval is not None:
                        cs, ce = ruby_interval
                        own, child_bound = True, ce
                    if own and (_attribute(child, "begin") is not None or ruby_interval is not None) and not rich_descendant and fragment.strip() and (ce is None or ce > cs):
                        word = {"t": cs, "text": child_lane["prefix"] + fragment}
                        child_lane["prefix"] = ""
                        if child_bound is not None:
                            word["end"] = min(ce, child_bound) if ce is not None else child_bound
                        child_lane["words"].append(word)
                        child_lane["parts"].append(fragment)
                        annotations(child, child_lane)
                    else:
                        spans(child, cs, ce, child_role, voice, child_key, child_bound)
                    if sequential and ce is not None:
                        cursor = ce
                plain(child.tail or "", target)
        own_end = _attribute(element, "end") is not None or _attribute(element, "dur") is not None
        spans(element, start, finish, primary_role, primary_agent, word_bound=finish if own_end else None)
        produced = []
        for target in lanes.values():
            lyric, words = _clean("".join(target["parts"])), target["words"]
            if not lyric or (target["primary"] and finish is not None and finish <= start):
                continue
            own_begin = _attribute(element, "begin") is not None
            use_paragraph_time = target["primary"] and (own_begin or inherited)
            line_start = start if use_paragraph_time else min((word["t"] for word in words), default=-1)
            line = {"id": target["id"], "role": target["role"], "t": line_start, "text": lyric}
            if target["primary"] and own_end and finish is not None and line_start >= 0:
                line["end"] = finish
            elif words and all("end" in word for word in words):
                line["end"] = max(word["end"] for word in words)
            if words:
                words[0]["text"] = words[0]["text"].lstrip()
                words[-1]["text"] = words[-1]["text"].rstrip()
                for index in range(1, len(words)):
                    if words[index - 1]["text"].endswith(" "):
                        words[index]["text"] = words[index]["text"].lstrip()
                line["words"] = words
            if target["agent"]:
                line["agent"] = _clean(target["agent"])[:128]
            if target["annotations"]:
                line["annotations"] = target["annotations"]
            produced.append(line)
        primary_line = next((line for line in produced if line["id"] == primary["id"] and line["role"] == "lead"), None)
        if primary_line and (primary_line["t"] >= 0 or all(line["t"] < 0 for line in produced)):
            for line in produced:
                if line["role"] == "background":
                    line["parent"] = primary_line["id"]
        lines.extend(produced)

    sections = []

    def visit(element, base=0.0, parent_end=None, inherited=False, inherited_agent=None, inherited_role="lead", global_end=None):
        start, finish, explicit = timing(element, base, parent_end)
        if _local(element.tag) in ("tt", "body") and finish is not None:
            global_end = finish if global_end is None else min(global_end, finish)
        agent = _attribute(element, "agent") or inherited_agent
        role = "background" if inherited_role == "background" or "x-bg" in (_attribute(element, "role") or "").split() else "lead"
        if _local(element.tag) == "p":
            paragraph(element, start, finish, explicit, inherited, agent, role, global_end)
            return finish
        cursor = start
        first_line = len(lines)
        sequential = _attribute(element, "timeContainer") == "seq"
        for child in element:
            if _local(child.tag) in ("body", "div", "p"):
                child_end = visit(child, cursor if sequential else start, finish, inherited or _attribute(element, "begin") is not None, agent, role, global_end)
                if sequential and child_end is not None:
                    cursor = child_end
        if _local(element.tag) == "div" and len(sections) < 64:
            label = _clean(_attribute(element, "songPart") or _attribute(element, "song-part") or "")[:80]
            timed = [line["t"] for line in lines[first_line:] if line["t"] >= 0]
            if label and timed:
                mark = {"label": label, "start": start if _attribute(element, "begin") else min(timed)}
                if finish is not None and finish > mark["start"] and (
                    _attribute(element, "end") or _attribute(element, "dur")
                ):
                    mark["end"] = finish
                sections.append(mark)
        return finish
    visit(root)
    result = _finish(lines, "sidecar_ttml")
    if sections:
        result["sections"] = sorted(sections, key=lambda section: section["start"])
    agents = []
    for element in root.iter():
        if _local(element.tag) != "agent" or not (agent_id := _attribute(element, "id")):
            continue
        if any(agent["id"] == agent_id for agent in agents) or len(agents) >= 256:
            continue
        kind = _attribute(element, "type") or "other"
        agent = {"id": _clean(agent_id)[:128], "type": kind if kind in ("person", "group") else "other"}
        names = [child for child in element if _local(child.tag) == "name"]
        name = next((child for child in names if _attribute(child, "type") == "full"), names[0] if names else None)
        if name is not None:
            agent["name"] = _clean("".join(name.itertext()))[:256]
        agents.append(agent)
    if agents:
        result["agents"] = agents
    return result


def read_sidecar_lyrics(media_path: str | Path) -> dict | None:
    """Only same-stem .ttml/.lrc neighbours of an existing catalog media file."""
    media = Path(media_path)
    try:
        if not media.is_file():
            return None
        parent = media.resolve().parent
    except OSError:
        return None
    for suffix, parser in ((".ttml", parse_ttml), (".lrc", parse_lrc)):
        candidate = media.with_suffix(suffix)
        try:
            info = candidate.lstat()
            if not stat.S_ISREG(info.st_mode) or candidate.is_symlink() or getattr(info, "st_file_attributes", 0) & 0x400:
                continue
            if info.st_size > MAX_BYTES or candidate.resolve().parent != parent:
                continue
            with candidate.open("rb") as stream:
                raw = stream.read(MAX_BYTES + 1)
            result = parser(raw)
            if result["lines"]:
                return result
        except (OSError, LyricsFormatError, ValueError):
            continue
    return None

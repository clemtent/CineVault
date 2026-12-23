"""Inférence GPU hors serveur : transcription ou alignement du texte connu.

Les horaires viennent du modèle sur l’audio. Les résultats incertains ne remplacent
jamais les paroles existantes. Aucun téléchargement de modèle ou écriture média.
"""
from __future__ import annotations

from collections import Counter
from difflib import SequenceMatcher
import json
import math
import os
from pathlib import Path
import re
import sys
import time
import unicodedata

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
GHOSTS = ('amara.org','thanks for watching','merci d’avoir regardé',"merci d'avoir regardé",'sous-titrage','subtitles by')


def normalized(text):
    value = unicodedata.normalize('NFKD', text).casefold()
    return ''.join(c for c in value if c.isalnum() and not unicodedata.combining(c))


def measured_lines(segments, duration):
    """Filtre les silences, répétitions halluciné​es et horaires non mesurables."""
    lines = []
    for segment in segments:
        if float(segment.get('no_speech_prob', 1)) > .6 or float(segment.get('avg_logprob', -99)) < -.85 or float(segment.get('compression_ratio', 99)) > 2.4:
            continue
        words = segment.get('words') or []
        if not words or len(words) > 100: continue
        clean, previous = [], -1
        for word in words:
            text = str(word.get('word') or '').strip()
            begin, end, probability = word.get('start'), word.get('end'), word.get('probability', 0)
            if not text or not all(isinstance(v,(int,float)) and not isinstance(v,bool) and math.isfinite(v) for v in (begin,end,probability)) or not 0 <= begin < end <= duration+.05 or begin < previous-.02 or end-begin > 12 or probability < .2:
                clean = []; break
            previous = end
            clean.append({'text':text,'t':round(begin,3),'end':round(end,3),'probability':probability})
        if not clean or sum(w['probability'] for w in clean)/len(clean) < .55: continue
        text = ' '.join(word['text'] for word in clean)
        norm = normalized(text)
        if len(norm) < 3 or len(set(norm)) < 3 or any(ghost in text.casefold() for ghost in GHOSTS): continue
        counts = Counter(normalized(w['text']) for w in clean)
        if len(clean) >= 8 and max(counts.values())/len(clean) > .7: continue
        lines.append({'t':clean[0]['t'],'end':clean[-1]['end'],'text':text,
                      'words':[{k:w[k] for k in ('text','t','end')} for w in clean]})
    return lines


def align_known(source, measured, audio, model, language, deadline, interrupted=lambda:False):
    """Repérage par transcription puis alignement forcé des mots EXACTS d’origine."""
    from app.core.music_lyrics_infer import _ct2_alignment, validate_line, source_units
    texts = [line['text'] for line in source.get('lines',[]) if line.get('text','').strip()]
    if not texts: texts = [s.strip() for s in source.get('plain','').splitlines() if s.strip()]
    texts = [text for text in texts if not re.fullmatch(r'\s*\[[^\]]{1,80}\]\s*',text)]
    if not texts or len(texts)>2000: return None,0
    expected = [source_units(text) for text in texts]
    raw = [word for line in measured for word in line['words']]
    a = [normalized(unit['text']) for units in expected for unit in units]
    b = [normalized(word['text']) for word in raw]
    matches = {}
    for block in SequenceMatcher(None,a,b,autojunk=False).get_matching_blocks():
        for i in range(block.size): matches[block.a+i]=block.b+i
    result, cursor = [], 0
    duration = len(audio)/16000
    for text, units in zip(texts,expected):
        if time.monotonic()>deadline or interrupted(): return None,len(result)
        anchors = [matches[i] for i in range(cursor,cursor+len(units)) if i in matches]
        cursor += len(units)
        if not anchors or len(anchors)<min(2,len(units)) or len(anchors)/max(1,len(units))<.4: continue
        start,end = max(0,raw[anchors[0]]['t']-1),min(duration,raw[anchors[-1]]['end']+1)
        if not .5<=end-start<=25: continue
        try:
            inferred = _ct2_alignment(model,audio[int(start*16000):int(end*16000)],text,language)
            from app.core.music_lyrics_infer import map_ct2_words
            mapped = map_ct2_words([text],inferred,start)
            if not mapped or validate_line({'t':start,'end':end,'text':text},mapped[0],duration): continue
            words = [{k:round(w[k],3) if k!='text' else w[k] for k in ('text','t','end')} for w in mapped[0]]
            result.append({'t':words[0]['t'],'end':words[-1]['end'],'text':text,'words':words,'alignment':'estimated'})
        except (ValueError,RuntimeError):
            continue
    # Ne pas masquer les lignes qui n’ont pas pu être vérifiées.
    return (result if len(result)==len(texts) else None),len(result)


def infer(request):
    from app.core.music_lyrics_infer import _gpu_free
    from app.core.music_lyrics_alignment import LyricsAlignment
    duration = request.get('duration')
    if duration is None:duration=0
    if isinstance(duration,bool) or not isinstance(duration,(int,float)) or not math.isfinite(duration) or not 0<=duration<=1800:
        raise ValueError('duration')
    media=Path(request.get('media',''))
    LyricsAlignment._no_links(media)
    if not media.is_absolute() or not media.is_file() or media.suffix.lower() not in ('.mp3','.m4a','.aac','.flac','.wav','.ogg','.opus','.wma','.mp4'): raise ValueError('local_media')
    if _gpu_free()<3500: return {'state':'busy','reason':'gpu_headroom'}
    pause = Path(request.get('pause_file',''))
    def interrupted():
        try:return json.loads(pause.read_text())['until']>time.time()
        except (OSError,ValueError,KeyError,TypeError):return False
    if interrupted():return {'state':'busy','reason':'playback'}
    os.environ.update(HF_HUB_OFFLINE='1',TRANSFORMERS_OFFLINE='1',OMP_NUM_THREADS='3')
    runtime=Path(request.get('runtime_path',''))
    if runtime.is_absolute() and runtime.is_dir():sys.path.insert(0,str(runtime))
    # CTranslate2 sous Windows utilise les bibliothèques CUDA déjà installées.
    import importlib.util
    dll_handles=[]
    spec=importlib.util.find_spec('torch')
    if os.name=='nt' and spec and spec.origin:
        dll=Path(spec.origin).parent/'lib'
        if dll.is_dir():dll_handles.append(os.add_dll_directory(str(dll)))
    from faster_whisper import WhisperModel
    from faster_whisper.audio import decode_audio
    models=[p.parent for p in (ROOT/'cache/whisper').rglob('model.bin') if (p.parent/'tokenizer.json').is_file()]
    if len(models)!=1:raise ValueError('local_model_unavailable')
    deadline=time.monotonic()+260
    audio=decode_audio(str(media),sampling_rate=16000)
    if not 0<len(audio)<=16000*1800:raise ValueError('audio_duration')
    model=WhisperModel(str(models[0]),device='cuda',compute_type='int8_float16',num_workers=1,cpu_threads=3,local_files_only=True)
    segments,info=model.transcribe(audio,word_timestamps=True,beam_size=5,temperature=0,
        condition_on_previous_text=False,vad_filter=True,vad_parameters={'threshold':.35,'min_silence_duration_ms':700},
        no_speech_threshold=.6,log_prob_threshold=-.85,compression_ratio_threshold=2.4,
        hallucination_silence_threshold=2)
    raw=[]
    for seg in segments:
        if interrupted():return {'state':'busy','reason':'playback','device':'cuda'}
        if time.monotonic()>deadline:return {'state':'failed','reason':'deadline','device':'cuda'}
        raw.append({'text':seg.text,'no_speech_prob':seg.no_speech_prob,'avg_logprob':seg.avg_logprob,
                    'compression_ratio':seg.compression_ratio,'words':[vars(w) for w in (seg.words or [])]})
        if len(raw)>2000:raise ValueError('output_limit')
    lines=measured_lines(raw,len(audio)/16000)
    voiced=sum(s['no_speech_prob']<=.6 and s['avg_logprob']>=-.85 and s['compression_ratio']<=2.4 for s in raw)
    quality={'detected_segments':len(raw),'voiced_segments':voiced,'accepted_segments':len(lines)}
    if sum(len(l['words']) for l in lines)<3:
        return {'state':'needs_review' if raw else 'no_vocals','reason':'no_reliable_vocals','device':'cuda'}
    source=request.get('source')
    if source and (source.get('plain') or source.get('lines')):
        lines,accepted=align_known(source,lines,audio,model,info.language,deadline,interrupted)
        if not lines:return {'state':'needs_review','reason':'known_text_alignment_incomplete','aligned_lines':accepted,'device':'cuda'}
        kind='local_gpu_alignment'
    else:
        # Ne pas annoncer un couplet entier si seuls quelques fragments d’un
        # passage vocal ont passé les contrôles de confiance.
        if voiced and len(lines)/voiced<.8:
            return {'state':'needs_review','reason':'transcription_incomplete','device':'cuda','quality':quality}
        kind='local_gpu_transcription'
    payload={'lrc':'','plain':'\n'.join(l['text'] for l in lines),'synced':True,'lines':lines,'sync_level':'word',
             'source':kind,'estimated':True,'alignment':'estimated','confidence_calibrated':False,
             'language':info.language,'model':'large-v3-turbo','device':'cuda','quality':quality,'duration':len(audio)/16000}
    return {'state':'ready','reason':'aligned' if source else 'transcribed','payload':payload,'device':'cuda'}


if __name__=='__main__':
    from contextlib import redirect_stdout
    try:
        raw=sys.stdin.buffer.read(2*1024*1024+1)
        if len(raw)>2*1024*1024:raise ValueError('input_limit')
        with redirect_stdout(sys.stderr):result=infer(json.loads(raw))
    except Exception as exc:
        result={'state':'failed','reason':type(exc).__name__}
    sys.stdout.buffer.write(json.dumps(result,ensure_ascii=False,allow_nan=False).encode('utf-8'))

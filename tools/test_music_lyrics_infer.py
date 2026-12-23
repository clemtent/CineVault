"""Pure runner mapping/quality checks: no model, GPU, service or downloads."""
import importlib.util
import builtins
import io
import json
from pathlib import Path
import unittest
from unittest.mock import patch, MagicMock
from types import SimpleNamespace

ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location("lyrics_infer_test",ROOT/"app/core/music_lyrics_infer.py")
module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)


class Tests(unittest.TestCase):
    def test_source_units_keep_original_punctuation_and_curly_apostrophes(self):
        self.assertEqual([unit["text"]for unit in module.source_units("« Bonjour, l’ami ! »")],["« Bonjour,","l’ami ! »"])

    def test_ct2_pieces_merge_only_within_the_observed_source_word(self):
        texts=["Salut, l'ami !","Ça va ?"]
        pieces=[" Salut",","," l'","ami"," !"," Ça"," va"," ?"]
        raw=[{"word":word,"start":index*.2,"end":index*.2+(.16 if any(ch.isalnum()for ch in word)else 0),"probability":.9}for index,word in enumerate(pieces)]
        result=module.map_ct2_words(texts,raw,10)
        self.assertEqual([[word["text"]for word in line]for line in result],[["Salut,","l'ami !"],["Ça","va ?"]])
        self.assertEqual(result[0][1]["t"],10.4)
        self.assertAlmostEqual(result[0][1]["end"],10.76)

    def test_ct2_token_crossing_words_is_rejected_without_dividing_its_duration(self):
        raw=[{"word":" Bonjour monde","start":0,"end":2,"probability":.9}]
        self.assertIsNone(module.map_ct2_words(["Bonjour monde"],raw,0))
        self.assertIsNone(module.map_ct2_words(["Bonjour différent"],raw,0))

    def test_zero_duration_overlap_and_weak_audio_support_reject_the_entire_line(self):
        line={"t":10,"end":12,"text":"Bonjour monde"}
        valid=[{"text":"Bonjour","t":10.1,"end":10.6,"probability":.9},{"text":"monde","t":10.7,"end":11.4,"probability":.8}]
        self.assertIsNone(module.validate_line(line,valid,30))
        for key,value,reason in [("end",10.7,"word_bounds"),("t",10.5,"non_monotone"),("probability",.01,"low_confidence")]:
            words=[dict(word)for word in valid];words[1][key]=value
            self.assertEqual(module.validate_line(line,words,30),reason)

    def test_alignment_context_is_bounded_by_one_second_around_source_line(self):
        line={"t":10,"end":12,"text":"Bonjour"}
        words=[{"text":"Bonjour","t":9.5,"end":10.1,"probability":.9}]
        self.assertIsNone(module.validate_line(line,words,30))
        words[0]["t"]=8.99
        self.assertEqual(module.validate_line(line,words,30),"word_bounds")

    def test_qwen_uses_original_substrings_and_never_accepts_repairs(self):
        line={"t":10,"end":12,"text":"(Bonjour), l’ami !"}
        words,reason=module.map_qwen_words(line,["Bonjour","lami"],[100,600,700,1400],[],10,[.8]*4)
        self.assertIsNone(reason)
        self.assertEqual([word["text"]for word in words],["(Bonjour),","l’ami !"])
        self.assertIsNone(module.validate_line(line,words,30,probability_gate=False))
        self.assertEqual(module.map_qwen_words(line,["Bonjour","lami"],[100,600,700,1400],[2],10,[.8]*4),(None,"repaired_timestamps"))

    def test_qwen_zero_width_words_are_not_given_fabricated_durations(self):
        line={"t":10,"end":12,"text":"Bonjour"}
        words,reason=module.map_qwen_words(line,["Bonjour"],[400,400],[],10,[.8,.8])
        self.assertIsNone(reason)
        self.assertEqual(module.validate_line(line,words,30,probability_gate=False),"word_bounds")
        self.assertEqual(module.map_qwen_words(line,["Bonjour"],[100,600],[],10,[.01,.01]),(None,"weak_timestamp_support"))

    def test_request_requires_local_audio_ordered_finite_lyrics_and_fifteen_minute_limit(self):
        request={"media":str(Path(__file__).resolve()),"duration":20,"lyrics":{"lines":[{"t":1,"text":"Bonjour"},{"t":3,"text":"monde"}]}}
        _,lines=module._prepare(request)
        self.assertEqual(lines[0]["end"],3)
        for change in ({"media":"https://example.org/audio.wav"},{"duration":True},{"duration":901},{"lyrics":{"lines":[{"t":float("nan"),"text":"bad"}]}}):
            with self.assertRaises(ValueError):module._prepare({**request,**change})

    def test_seed_observations_remain_exact_and_are_never_scheduled_again(self):
        source=[{'t':1,'end':3,'text':'Bonjour monde'},{'t':3,'end':5,'text':'Ça va'}]
        seed=[{'t':.8,'end':3.2,'text':'Bonjour monde','marker':'preserved',
               'words':[{'text':'Bonjour','t':.8,'end':1.8},{'text':'monde','t':1.9,'end':3.2}]},dict(source[1])]
        result,todo,count=module._initialize_lines({'seed_lines':seed,'missing_indices':[1]},source,10)
        self.assertEqual((todo,count),([1],1))
        self.assertEqual(result[0],seed[0])
        self.assertIsNot(result[0]['words'],seed[0]['words'])
        for missing in ([0],[1,1],[True],[-1],[2]):
            with self.assertRaises(ValueError):module._initialize_lines({'seed_lines':seed,'missing_indices':missing},source,10)

    def test_seed_with_different_text_or_invented_word_boundary_is_rejected(self):
        source=[{'t':1,'end':3,'text':'Bonjour monde'}]
        for seed in ([{'text':'Texte différent'}],[{'text':'Bonjour monde','words':[{'text':'Bonjour','t':1,'end':1}]}]):
            with self.assertRaises(ValueError):module._initialize_lines({'seed_lines':seed},source,10)

    def test_fully_seeded_request_does_not_inspect_gpu_or_import_a_model(self):
        seed=[{'t':1,'end':3,'text':'Bonjour','words':[{'text':'Bonjour','t':1.2,'end':2.2}]}]
        request={'media':str(Path(__file__).resolve()),'duration':10,'lyrics':{'lines':[{'t':1,'end':3,'text':'Bonjour'}]},
                 'seed_lines':seed,'missing_indices':[]}
        with patch.object(module,'_gpu_free',side_effect=AssertionError('must not inspect/load GPU')):
            result=module.infer(request)
        self.assertEqual(result['lines'],seed)
        self.assertEqual(result['accepted_lines'],1)
        self.assertEqual(result['metrics']['seed_lines'],1)
        self.assertEqual(result['metrics']['accepted_new_lines'],0)
        self.assertEqual(result['metrics']['word_coverage'],1)

    def test_ct2_retries_only_failed_block_line_and_preserves_other_results_and_seed(self):
        source=[{'t':1,'end':3,'text':'Bonjour monde'},{'t':3,'end':5,'text':'Ça va'},{'t':5,'end':7,'text':'Fin'}]
        seed=[dict(row)for row in source]
        seed[2]={'t':4.9,'end':7,'text':'Fin','words':[{'text':'Fin','t':4.9,'end':5.9}],'marker':'untouched'}
        request={'media':str(Path(__file__).resolve()),'duration':10,'runtime_path':str(ROOT),'lyrics':{'lines':source},
                 'seed_lines':seed,'missing_indices':[0,1]}
        def row(word,a,b,p=.9):return {'word':word,'start':a,'end':b,'probability':p}
        block=[row(' Bonjour',.4,.9,.01),row(' monde',1,1.5),row(' Ça',2.5,2.8),row(' va',2.9,3.3)]
        retry=[row(' Bonjour',.4,.9),row(' monde',1,1.5)]
        fake_model=MagicMock();fake_whisper=SimpleNamespace(WhisperModel=MagicMock(return_value=fake_model))
        fake_root=MagicMock();fake_root.__truediv__.return_value.rglob.return_value=[MagicMock()]
        with patch.dict(module.sys.modules,{'faster_whisper':fake_whisper}),patch.object(module,'ROOT',fake_root),\
             patch.object(module,'_gpu_free',return_value=4096),patch.object(module,'_decode',return_value=object()),\
             patch.object(module,'_ct2_alignment',side_effect=[block,retry])as align,\
             patch.dict(module.os.environ,{},clear=False),patch.object(module.sys,'path',list(module.sys.path)):
            result=module.infer(request)
        self.assertEqual([call.args[2]for call in align.call_args_list],['Bonjour monde Ça va','Bonjour monde'])
        self.assertEqual(result['lines'][2],seed[2])
        self.assertEqual(result['metrics']['ct2_retry_attempts'],1)
        self.assertEqual(result['metrics']['ct2_retry_lines'],1)
        self.assertEqual((result['accepted_lines'],result['metrics']['accepted_new_lines']),(3,2))
        fake_model.model.unload_model.assert_called_once()

    def test_singleton_is_not_retried_with_identical_audio_and_confidence_gate_still_applies(self):
        source=[{'t':1,'end':3,'text':'Bonjour'}]
        request={'media':str(Path(__file__).resolve()),'duration':10,'runtime_path':str(ROOT),'lyrics':{'lines':source}}
        raw=[{'word':' Bonjour','start':.4,'end':.9,'probability':.01}]
        fake_whisper=SimpleNamespace(WhisperModel=MagicMock(return_value=MagicMock()))
        fake_root=MagicMock();fake_root.__truediv__.return_value.rglob.return_value=[MagicMock()]
        with patch.dict(module.sys.modules,{'faster_whisper':fake_whisper}),patch.object(module,'ROOT',fake_root),\
             patch.object(module,'_gpu_free',side_effect=[4096,0]),patch.object(module,'_decode',return_value=object()),\
             patch.object(module,'_ct2_alignment',return_value=raw)as align,\
             patch.dict(module.os.environ,{},clear=False),patch.object(module.sys,'path',list(module.sys.path)):
            result=module.infer(request)
        align.assert_called_once()
        self.assertEqual(result['accepted_lines'],0)
        self.assertEqual(result['metrics']['ct2_retry_attempts'],0)
        self.assertEqual(result['metrics']['rejections'],{'low_confidence':1})
        self.assertEqual(result['lines'],source)

    def test_centered_pass_updates_only_target_and_exhaustion_requires_real_attempts(self):
        source=[{'t':1,'end':3,'text':'Bonjour'},{'t':3,'end':5,'text':'Ça va'},{'t':5,'end':7,'text':'Fin'}]
        seed=[{**source[0],'t':.9,'words':[{'text':'Bonjour','t':.9,'end':2}],'marker':'left'},dict(source[1]),
              {**source[2],'words':[{'text':'Fin','t':5.2,'end':6.2}],'marker':'right'}]
        request={'media':str(Path(__file__).resolve()),'duration':10,'runtime_path':str(ROOT),'lyrics':{'lines':source},
                 'seed_lines':seed,'missing_indices':[1],'planned_pass':2}
        for probability in (.9,.01):
            raw=[{'word':word,'start':a,'end':b,'probability':p}for word,a,b,p in
                 [(' Bonjour',.4,1.5,.9),(' Ça',2.6,3.1,probability),(' va',3.2,3.5,.9),(' Fin',4.6,5,.9)]]
            fake_whisper=SimpleNamespace(WhisperModel=MagicMock(return_value=MagicMock()))
            fake_root=MagicMock();fake_root.__truediv__.return_value.rglob.return_value=[MagicMock()]
            with patch.dict(module.sys.modules,{'faster_whisper':fake_whisper}),patch.object(module,'ROOT',fake_root),\
                 patch.object(module,'_gpu_free',return_value=4096),patch.object(module,'_decode',return_value=object()),\
                 patch.object(module,'_ct2_alignment',return_value=raw)as align,\
                 patch.dict(module.os.environ,{},clear=False),patch.object(module.sys,'path',list(module.sys.path)):
                result=module.infer(request)
            self.assertEqual(align.call_count,1)
            self.assertEqual(align.call_args.args[2],'Bonjour Ça va Fin')
            self.assertEqual(result['lines'][0],seed[0])
            self.assertEqual(result['lines'][2],seed[2])
            self.assertEqual(result['accepted_lines'],3 if probability==.9 else 2)
            self.assertFalse(result['strategies_exhausted'])
            self.assertEqual(result['metrics']['completed_indices'],[1])
            self.assertEqual(result['metrics']['centered_attempted_lines'],1)
            self.assertEqual(result['metrics']['ct2_retry_attempts'],0)
            self.assertEqual(result['metrics']['qwen_lines'],0)
            for failure in ('engine_failures','decode_failures'):
                broken=module.copy.deepcopy(result);broken['metrics'][failure]=1
                self.assertFalse(module._finish_response(broken,source,[1],deadline_exceeded=False)['strategies_exhausted'])
            self.assertFalse(module._finish_response(module.copy.deepcopy(result),source,[1],deadline_exceeded=True)['strategies_exhausted'])

    def test_centered_context_stays_bounded_and_does_not_include_distant_neighbours(self):
        source=[{'t':0,'end':30,'text':'Contexte long'},{'t':30,'end':32,'text':'Cible'},{'t':32,'end':35,'text':'Suite'}]
        self.assertEqual(module._centered_indices(source,1,40),[1,2])
        self.assertEqual(module._centered_indices([{'t':1,'end':4,'text':'Seul'}],0,10),[0])

    def test_one_sided_strategy_uses_distinct_context_and_only_updates_missing_target(self):
        source=[{'t':1,'end':3,'text':'Avant'},{'t':3,'end':5,'text':'Cible'},{'t':5,'end':7,'text':'Après'}]
        self.assertEqual(module._one_sided_indices(source,1,10),[[0,1],[1,2]])
        self.assertEqual(module._one_sided_indices(source,0,10),[])
        seed=[{**source[0],'words':[{'text':'Avant','t':1.1,'end':2}]},dict(source[1]),
              {**source[2],'words':[{'text':'Après','t':5.1,'end':6}]}]
        request={'media':str(Path(__file__).resolve()),'duration':10,'runtime_path':str(ROOT),'lyrics':{'lines':source},
                 'seed_lines':seed,'missing_indices':[1],'planned_pass':3}
        raw=[{'word':' Avant','start':.4,'end':1.5,'probability':.9},
             {'word':' Cible','start':2.5,'end':3.5,'probability':.9}]
        fake_whisper=SimpleNamespace(WhisperModel=MagicMock(return_value=MagicMock()))
        fake_root=MagicMock();fake_root.__truediv__.return_value.rglob.return_value=[MagicMock()]
        with patch.dict(module.sys.modules,{'faster_whisper':fake_whisper}),patch.object(module,'ROOT',fake_root),\
             patch.object(module,'_gpu_free',return_value=4096),patch.object(module,'_decode',return_value=object()),\
             patch.object(module,'_ct2_alignment',return_value=raw)as align,\
             patch.object(module.sys,'path',list(module.sys.path)):
            result=module.infer(request)
        self.assertEqual(align.call_count,1)
        self.assertEqual(result['lines'][0],seed[0]); self.assertEqual(result['lines'][2],seed[2])
        self.assertEqual(result['accepted_lines'],3)
        self.assertEqual(result['metrics']['completed_indices'],[1])
        self.assertTrue(result['strategies_exhausted'])

    def test_authentic_partial_word_source_is_targeted_and_full_syllable_seed_is_unchanged(self):
        sources=[{'t':1,'end':3,'text':'Bonjour monde','words':[{'text':'Bonjour','t':1.1,'end':1.3}]},
                 {'t':4,'end':6,'text':'Lumière','words':[{'text':'Lu','t':4,'end':4.01,'group':0},
                                                         {'text':'mière','t':4.01,'end':5,'group':0}]}]
        result,missing,seeded=module._initialize_lines({'seed_lines':module.copy.deepcopy(sources)},sources,10)
        self.assertEqual(missing,[0]); self.assertEqual(seeded,1)
        self.assertEqual(result,sources)

    def test_deadline_response_distinguishes_examined_and_unvisited_lines(self):
        sources=[{'t':1,'end':3,'text':'Avant'},{'t':3,'end':5,'text':'Après'}]
        response={'ok':True,'state':'ready','lines':module.copy.deepcopy(sources),'accepted_lines':0,'metrics':{
            'ct2_lines':0,'qwen_lines':0,'engine_failures':0,'decode_failures':0,'quality_attempts':1,
            'completed_indices':[0],'planned_pass':1}}
        result=module._finish_response(response,sources,[0,1],deadline_exceeded=True)
        self.assertEqual(result['metrics']['completed_indices'],[0])
        self.assertEqual(result['metrics']['deferred_indices'],[1])
        self.assertTrue(result['metrics']['deadline_exceeded'])
        self.assertFalse(result['strategies_exhausted'])

    def test_rounded_media_duration_keeps_source_end_but_caps_decoded_audio(self):
        request={'media':str(Path(__file__).resolve()),'duration':10,'runtime_path':str(ROOT),
                 'lyrics':{'lines':[{'t':9,'end':10.05,'text':'Fin'}]}}
        original=module.copy.deepcopy(request)
        raw=[{'word':' Fin','start':.4,'end':.9,'probability':.9}]
        fake_whisper=SimpleNamespace(WhisperModel=MagicMock(return_value=MagicMock()))
        fake_root=MagicMock();fake_root.__truediv__.return_value.rglob.return_value=[MagicMock()]
        with patch.dict(module.sys.modules,{'faster_whisper':fake_whisper}),patch.object(module,'ROOT',fake_root),\
             patch.object(module,'_gpu_free',return_value=4096),patch.object(module,'_decode',return_value=object())as decode,\
             patch.object(module,'_ct2_alignment',return_value=raw),patch.object(module.sys,'path',list(module.sys.path)):
            result=module.infer(request)
        self.assertEqual(decode.call_args.args[1:],(8.6,10))
        self.assertEqual(result['lines'][0]['end'],10.05)
        self.assertEqual(result['accepted_lines'],1)
        self.assertEqual(request,original)
        request['lyrics']['lines'][0]['end']=10.100001
        with self.assertRaisesRegex(ValueError,'line_end'):module._prepare(request)

    def test_windows_redirected_stdout_is_utf8_even_with_cp1252_console(self):
        incoming=io.TextIOWrapper(io.BytesIO(b'{}'),encoding='utf-8')
        outgoing=io.TextIOWrapper(io.BytesIO(),encoding='cp1252')
        payload={"ok":True,"lines":[{"text":"Ça va — привет"}],"accepted_lines":0}
        with patch.object(module.sys,'stdin',incoming),patch.object(module.sys,'stdout',outgoing),patch.object(module,'infer',return_value=payload):
            module.main()
            encoded=outgoing.buffer.getvalue()
        self.assertEqual(json.loads(encoded.decode('utf-8')),payload)

    def test_failure_codes_never_expose_media_or_runtime_paths(self):
        self.assertEqual(module._error_code(ValueError('window_length')),'window_length')
        self.assertEqual(module._error_code(OSError('Cannot read J:/private/audio.mp3')),'OSError')

    def test_engine_or_decode_outage_is_retryable_and_never_no_quality(self):
        for metric,reason in [('engine_failures','engine_unavailable'),('decode_failures','audio_decode_failed')]:
            metrics={'quality_attempts':0,'engine_failures':0,'decode_failures':0,metric:1}
            response={'ok':True,'state':'ready','accepted_lines':0,'metrics':metrics}
            result=module._finalize_state(response,has_work=True,deadline_exceeded=False)
            self.assertFalse(result['ok'])
            self.assertEqual((result['state'],result['reason']),('failed',reason))

    def test_infer_with_both_engine_imports_unavailable_preserves_lrc_and_returns_failed(self):
        original_import=builtins.__import__
        def unavailable(name,*args,**kwargs):
            if name in ('faster_whisper','numpy'):
                raise ImportError('unavailable engine with private installation path')
            return original_import(name,*args,**kwargs)
        request={'media':str(Path(__file__).resolve()),'duration':10,'runtime_path':str(ROOT),
                 'lyrics':{'lines':[{'t':1,'text':'Bonjour monde'}]}}
        with patch.object(builtins,'__import__',side_effect=unavailable),patch.object(module,'_gpu_free',return_value=4096),\
             patch.dict(module.os.environ,{},clear=False),patch.object(module.sys,'path',list(module.sys.path)):
            result=module.infer(request)
        self.assertEqual((result['ok'],result['state'],result['reason']),(False,'failed','engine_unavailable'))
        self.assertEqual(result['lines'][0]['text'],'Bonjour monde')
        self.assertNotIn('words',result['lines'][0])
        self.assertEqual(result['metrics']['engine_failures'],2)
        self.assertEqual(result['metrics']['quality_attempts'],0)
        self.assertNotIn('private',json.dumps(result))

    def test_deadline_before_any_quality_attempt_is_retryable(self):
        response={'ok':True,'state':'ready','accepted_lines':0,'metrics':{'quality_attempts':0,'engine_failures':0,'decode_failures':0}}
        result=module._finalize_state(response,has_work=True,deadline_exceeded=True)
        self.assertEqual((result['ok'],result['state'],result['reason']),(False,'failed','engine_unavailable'))

    def test_real_quality_rejection_or_partial_success_survives_optional_engine_outage(self):
        for accepted,attempts,reason in [(0,1,'line_fallback'),(1,1,'partial_alignment')]:
            response={'ok':True,'state':'ready','accepted_lines':accepted,'metrics':{'quality_attempts':attempts,'engine_failures':1,'decode_failures':0}}
            result=module._finalize_state(response,has_work=True,deadline_exceeded=False)
            self.assertEqual((result['ok'],result['state'],result['reason']),(True,'ready',reason))


if __name__=="__main__":unittest.main()

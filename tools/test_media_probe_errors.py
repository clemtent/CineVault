"""Fonctions réelles isolées par AST : aucun import ni démarrage du serveur."""
import ast,collections,json,subprocess,sys,threading,time,unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import media_probe_errors as errors


class ProbeTests(unittest.TestCase):
    def environment(self):
        tree=ast.parse((Path(__file__).resolve().parents[1]/'server.py').read_text(encoding='utf-8'))
        now=[1000];sig=[(100,5)];run=Mock(return_value=SimpleNamespace(returncode=1,stdout='',stderr='EBML header parsing failed'));logs=[]
        env={'_file_sig':lambda _:sig[0],'_probe_lru':collections.OrderedDict(),'_probe_fail':{},'_probe_issues':{},'_probe_inflight':{},'_probe_lock':threading.Lock(),'_PROBE_MAX':5000,'_PROBE_FAIL_TTL':30,'_PROBE_NODUR_TTL':120,'threading':threading,'time':SimpleNamespace(time=lambda:now[0]),'subprocess':SimpleNamespace(run=run,TimeoutExpired=subprocess.TimeoutExpired),'json':json,'_log_ascii':logs.append,'_probe_parse':lambda _:dict(ok=True,duration=120)}
        nodes=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in {'_probe_empty','_probe_all'}]
        exec(compile(ast.Module(body=nodes,type_ignores=[]),'<isolated-probe>','exec'),env)
        return env,now,sig,run,logs
    def test_corrupt_headers_are_not_reprobed_every_thirty_seconds(self):
        env,now,sig,run,logs=self.environment();first=env['_probe_all']('file.mkv');now[0]+=31
        second=env['_probe_all']('file.mkv');self.assertFalse(first['ok']);self.assertEqual(second['error']['code'],'invalid_container');self.assertEqual(run.call_count,1);self.assertEqual(len(logs),1)
        sig[0]=(200,9);run.return_value=SimpleNamespace(returncode=0,stdout='{}',stderr='')
        self.assertTrue(env['_probe_all']('file.mkv')['ok']);self.assertEqual(run.call_count,2)
    def test_storage_error_is_still_retried_quickly_after_reconnection(self):
        env,now,sig,run,logs=self.environment();run.return_value.stderr='Invalid argument'
        self.assertEqual(env['_probe_all']('file.mkv')['error']['code'],'storage_unavailable');now[0]+=31
        env['_probe_all']('file.mkv');self.assertEqual(run.call_count,2)
    def test_moov_timeout_and_general_errors_are_distinct(self):
        self.assertEqual(errors.describe('moov atom not found')['code'],'invalid_container')
        self.assertEqual(errors.describe('délai dépassé (15 s)')['code'],'probe_timeout')
        self.assertEqual(errors.describe('some optional metadata failed')['retry_seconds'],30)
    def test_stream_check_does_not_plan_transcode_for_invalid_container(self):
        from flask import Flask,jsonify,request
        tree=ast.parse((Path(__file__).resolve().parents[1]/'server.py').read_text(encoding='utf-8'))
        node=next(n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name=='api_stream_check');node.decorator_list=[]
        class File:
            suffix='.mkv'
            def __init__(self,*_):pass
            def exists(self):return True
        opts={key:False for key in ['compat','exact','hevc_client','av1_client','lan']};opts['t']=0
        env={'request':request,'jsonify':jsonify,'_allowed_media_path':lambda *_:True,'_parse_audio_arg':lambda:0,'_stream_request_opts':lambda *_:dict(opts),'time':time,'_check_cache':{},'_CHECK_TTL':60,'Path':File,'media_storage':SimpleNamespace(exists=lambda fp:fp.exists()),'_is_readable':lambda *_args,**kw:True,'_probe_all':lambda _:dict(ok=False,error=errors.describe('EBML header parsing failed'))}
        env['_movie_presence_version'] = 0
        exec(compile(ast.Module(body=[node],type_ignores=[]),'<isolated-check>','exec'),env)
        app=Flask(__name__)
        with app.test_request_context('/api/stream/check?path=file.mkv'):
            result=env['api_stream_check']().json
        self.assertFalse(result['ok']);self.assertEqual(result['http'],422);self.assertEqual(result['status'],'invalid_media')


if __name__=='__main__':unittest.main()

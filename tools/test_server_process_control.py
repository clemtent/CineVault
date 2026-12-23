"""Arrêts forcés réels sur des serveurs factices en dossiers temporaires uniquement."""
import importlib.util
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import psutil

spec = importlib.util.spec_from_file_location("process_control", Path(__file__).with_name("server_process_control.py"))
control = importlib.util.module_from_spec(spec)
spec.loader.exec_module(control)


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


SCRIPT = '''
import json,os,socket,subprocess,sys,time
from pathlib import Path
child=subprocess.Popen([sys.executable,'-c','import time;time.sleep(90)'])
sock=socket.socket();sock.bind(('127.0.0.1',int(sys.argv[1])));sock.listen()
Path('ready-'+sys.argv[1]+'.json').write_text(json.dumps({'pid':os.getpid(),'child':child.pid}))
while True: time.sleep(1)
'''


class ProcessControlTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="cv-force-control-")
        self.root = Path(self.temp.name)
        self.created = []
        self.handles = []

    def tearDown(self):
        # Les références ne proviennent que des fixtures créées dans ce test.
        for process in reversed(self.created):
            try:
                if process.is_running(): process.kill()
            except psutil.NoSuchProcess: pass
        psutil.wait_procs(self.created, timeout=3)
        for process in self.handles:
            try: process.wait(timeout=1)
            except subprocess.TimeoutExpired: pass
        self.temp.cleanup()

    def launch(self, folder, port, name="server.py"):
        folder.mkdir(exist_ok=True)
        (folder/name).write_text(SCRIPT, encoding="utf-8")
        process = subprocess.Popen([sys.executable, name, str(port)], cwd=folder,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        self.created.append(psutil.Process(process.pid))
        self.handles.append(process)
        ready=folder/f"ready-{port}.json"
        deadline=time.monotonic()+5
        values=None
        while values is None and time.monotonic()<deadline:
            # Le fichier peut exister avant d'être rempli : on attend un contenu lisible.
            try: values=json.loads(ready.read_text())
            except (OSError, ValueError): time.sleep(.025)
        self.assertIsNotNone(values)
        self.created.append(psutil.Process(values["child"]))
        return values

    def test_relative_manual_server_and_child_are_force_stopped(self):
        port=free_port()
        fixture=self.launch(self.root,port)
        matches,_=control.discover(str(self.root),port)
        # Dans un .venv Windows, python.exe est un lanceur qui démarre le vrai interpréteur :
        # même commande et même dossier, les deux sont donc le serveur (un seul hors .venv).
        self.assertEqual({p['pid'] for p in matches},{self.handles[0].pid,fixture['pid']})
        result=control.execute({'operation':'stop','root':str(self.root),'port':port})
        self.assertTrue(result['ok'],result)
        self.assertTrue(result['port_free'])
        for process in self.created:
            self.assertFalse(process.is_running())
        self.assertTrue(control.execute({'operation':'stop','root':str(self.root),'port':port})['ok'])

    def test_other_directory_and_other_port_survive(self):
        port,other_port=free_port(),free_port()
        target=self.launch(self.root/'target',port)
        neighbour=self.launch(self.root/'other',other_port)
        second=self.launch(self.root/'target',free_port())
        result=control.stop(str(self.root/'target'),port)
        self.assertTrue(result['ok'],result)
        self.assertFalse(psutil.pid_exists(target['pid']))
        self.assertTrue(psutil.pid_exists(neighbour['pid']))
        self.assertTrue(psutil.pid_exists(second['pid']))

    def test_unrelated_listener_is_never_killed(self):
        port=free_port()
        other=self.launch(self.root,port,'other.py')
        result=control.stop(str(self.root),port)
        self.assertFalse(result['ok'])
        self.assertFalse(result['port_free'])
        self.assertTrue(psutil.pid_exists(other['pid']))

    def test_identity_uses_exact_path_not_substring(self):
        root=str(self.root)
        self.assertEqual(control.script_identity(['python','server.py'],root,root),1)
        self.assertIsNone(control.script_identity(['python','server.py.old'],root,root))
        self.assertIsNone(control.script_identity(['python','-c','server.py'],root,root))
        self.assertIsNone(control.script_identity(['python','server.py'],str(self.root/'elsewhere'),root))
        self.assertEqual(control.declared_port(['python','server.py','9988'],1,{}),9988)
        self.assertEqual(control.declared_port(['python','server.py'],1,{}),5174)
        self.assertEqual(control.declared_port(['python','server.py','9988'],1,{'PORT':'9989'}),9989)

    def test_kernel_pending_is_not_misreported_as_wrong_server_or_elevation(self):
        # Windows garde parfois un PID/listener APRÈS TerminateProcess (I/O du pilote).
        with patch.object(control, 'discover', return_value=([], [])), \
             patch.object(control, 'listeners', return_value={424242}), \
             patch.object(control, 'windows_state', return_value={'exit_code': 1, 'kernel_pending': True}), \
             patch.object(control.time, 'sleep'), \
             patch.object(control.time, 'monotonic', side_effect=[0, 4]):
            result = control.stop(str(self.root), 5174)
        self.assertFalse(result['ok'])
        self.assertEqual(result['kernel_pending'], [424242])
        self.assertFalse(result['needs_elevation'])
        self.assertIn('redémarrage de Windows', result['errors'][0])

    @unittest.skipUnless(os.name == 'nt', 'UAC Windows')
    def test_elevation_retries_only_an_identified_rights_failure(self):
        denied = {'ok': False, 'needs_elevation': True}
        with patch.object(control, 'stop', return_value=denied), \
             patch.object(control, 'elevated_stop', return_value={'ok': True}) as elevate:
            payload = {'root': str(self.root), 'port': 5174, 'operation': 'stop'}
            self.assertEqual(control.execute(payload), denied)
            elevate.assert_not_called()
            self.assertTrue(control.execute({**payload, 'allow_elevation': True})['ok'])
            elevate.assert_called_once_with(str(self.root), 5174)

    def test_pid_reuse_is_never_killed(self):
        with patch.object(control.psutil, 'Process') as process:
            process.return_value.create_time.return_value = 200
            self.assertIsNone(control.same_process({'pid': 424242, 'created': 100}))
            process.return_value.kill.assert_not_called()

    def test_prepare_stop_uses_private_channel_and_rejects_stale_descriptor(self):
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        import threading
        received = []
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args): pass
            def do_POST(self):
                received.append((self.path, self.headers.get('Authorization'),
                                 json.loads(self.rfile.read(int(self.headers['Content-Length'])))))
                self.send_response(200); self.end_headers(); self.wfile.write(b'{"ok":true}')
        http = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        thread = threading.Thread(target=http.serve_forever, daemon=True); thread.start()
        try:
            identity = {'pid': os.getpid(), 'created': psutil.Process().create_time()}
            descriptor = {**identity, 'root': str(self.root), 'server_port': 5174,
                          'port': http.server_port, 'token': 'fixture-only'}
            path = self.root/'connection.json'
            path.write_text(json.dumps(descriptor))
            self.assertTrue(control.prepare_stop(str(self.root), 5174, [identity], self.root))
            self.assertEqual(received, [('/prepare-stop', 'Bearer fixture-only', {'pid': os.getpid()})])
            for change in [{'created': 0}, {'root': str(self.root/'other')}, {'server_port': 9999}]:
                path.write_text(json.dumps({**descriptor, **change}))
                self.assertFalse(control.prepare_stop(str(self.root), 5174, [identity], self.root))
            self.assertEqual(len(received), 1)
        finally:
            http.shutdown(); http.server_close(); thread.join(2)


if __name__=='__main__': unittest.main(verbosity=2)

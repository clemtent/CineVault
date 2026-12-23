"""Transitions de supervision sur des relevés fictifs, sans média ni serveur réel."""
import unittest

from app.core.console_journal import ActivityJournal
from app.core.server_console import _project_log


class ActivityJournalTest(unittest.TestCase):
    def test_playback_transitions_ignore_buffering_repeats_and_lost_presence(self):
        journal = ActivityJournal(started=100)

        def observe(ts, state, title='Le film', **fields):
            device = {'device': 'client-id', 'name': 'Télévision', 'username': 'Compte de test',
                      'state': state, 'last_seen': ts,
                      'now': {'title': title, 'code': 'raw-media-key', 'kind': 'movie'}}
            journal.observe(ts, [{**device, **fields}], [], [])

        observe(101, 'idle')
        observe(102, 'playing')
        observe(103, 'buffering')
        observe(104, 'playing')
        observe(105, 'paused')
        observe(106, 'paused')
        journal.observe(107, [], [], [])
        observe(108, 'playing')
        observe(109, 'idle')
        observe(110, 'playing', title='https://example.invalid/?secret=do-not-send',
                username=r'E:\private\folder')
        observe(180, 'playing', last_seen=110)

        data = journal.since(1)
        self.assertEqual([row['msg'] for row in data['items']], [
            'Lecture démarrée · Le film', 'Lecture mise en pause · Le film',
            'Lecture reprise · Le film', 'Lecture arrêtée · Le film', 'Lecture démarrée',
        ])
        self.assertEqual([row['seq'] for row in data['items']], [2, 3, 4, 5, 6])
        self.assertEqual(data['last_seq'], 6)
        self.assertEqual(data['items'][0]['detail'], 'Télévision · Compte de test')
        self.assertEqual(data['items'][-1]['detail'], 'Télévision')
        self.assertNotIn('do-not-send', str(data))
        self.assertNotIn('raw-media-key', str(data))

    def test_downloads_tasks_and_bounded_cursor(self):
        journal = ActivityJournal(started=100, capacity=6)

        def observe(ts, status, *, task=None, error=None):
            jobs = [{'id': 1, 'status': 'done', 'finished': 50},
                    {'id': 2, 'status': status, 'title': 'Un concert', 'finished': ts,
                     'error': r'E:\private\folder', 'phase': 'déjà dans la bibliothèque'}]
            tasks = [{'name': 'Indexation', 'running': task, 'error': error, 'phase': 'terminé'},
                     {'name': 'Pilote automatique', 'running': True}]
            journal.observe(ts, [], jobs, tasks)

        observe(101, 'queued', task=False)
        observe(102, 'running', task=True)
        observe(103, 'running', task=True)
        observe(104, 'done', task=False, error='secret=do-not-send')
        journal.observe(105, [], [{'id': 3, 'status': 'error', 'finished': 105}], [])
        rows = journal.since(0)
        self.assertEqual([row['seq'] for row in rows['items']], [2, 3, 4, 5, 6, 7])
        self.assertEqual(rows['last_seq'], 7)
        self.assertEqual([row['tag'] for row in rows['items']],
                         ['download', 'download', 'indexation', 'download', 'indexation', 'download'])
        self.assertEqual(rows['items'][3]['detail'], 'déjà dans la bibliothèque')
        self.assertEqual(rows['items'][4]['level'], 'error')
        self.assertEqual(rows['items'][5]['level'], 'error')
        self.assertEqual(journal.since(7), {'last_seq': 7, 'items': []})
        self.assertTrue(all(row['origin'] == 'activity' for row in rows['items']))
        self.assertNotIn('private', str(rows))
        self.assertNotIn('do-not-send', str(rows))

    def test_project_request_removes_queries_and_uses_http_status(self):
        row = _project_log({'seq': 1, 'tag': 'req', 'level': 'info',
                            'msg': '[req] 127.0.0.1 GET /api/catalog?name=private → 503 (28 ms)'})
        self.assertEqual(row, {'seq': 1, 'tag': 'req', 'level': 'error',
                               'msg': '[req] 127.0.0.1 GET /api/catalog → 503 (28 ms)'})
        self.assertEqual(_project_log({'tag': 'req', 'level': 'error',
                                       'msg': '[req] loopback GET /api/error?word=error → 200 (1 ms)'})['level'], 'info')
        self.assertEqual(_project_log({'tag': 'req', 'level': 'info',
                                       'msg': '[req] loopback GET /api/media → 429 (1 ms)'})['level'], 'warn')
        self.assertEqual(_project_log({'tag': 'req', 'level': 'info',
                                       'msg': '[req] loopback GET /api/media → 404 (1 ms)'})['level'], 'info')


if __name__ == '__main__':
    unittest.main()

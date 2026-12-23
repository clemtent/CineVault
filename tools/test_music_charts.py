"""Sources simulées : rangs, dates, changements de semaine et panne réseau."""
from pathlib import Path
from datetime import datetime,timezone
import copy,json,sys,unittest,uuid
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import music_charts as charts

DEFS=[('monde','Top Monde','Mondial','chart',0),('france','Top France','France','pl',1),('pop','Top Pop','Pop','chart',132)]


class ChartTests(unittest.TestCase):
    def setUp(self):
        self.root=Path(__file__).resolve().parents[1]/'logs'/('chart-test-'+uuid.uuid4().hex);self.root.mkdir();self.service=charts.Service(self.root,DEFS)
    def data(self):
        return {'version':2,'key':'monde','name':'Top Monde','source':'Source vérifiée','source_date':'2026-10-16','week':'2026-10-12','checked_at':1792250000,'entries':[{'rank':1,'artist':'Artiste A','title':'Titre A','cover_url':''},{'rank':2,'artist':'Artiste B','title':'Titre B','cover_url':''}]}
    def test_world_table_preserves_published_ranks_and_date(self):
        raw=('<h1>Worldwide Apple Music Song Chart - 2026/10/16</h1><table><tbody>'+''.join(f'<tr><td>{i}</td><td>=</td><td><div>Artiste {i} - Titre {i}</div></td></tr>' for i in range(1,61))+'</tbody></table>').encode()
        result=charts.fetch_definition(DEFS[0],lambda _:raw)
        self.assertEqual(len(result['entries']),50);self.assertEqual(result['entries'][2]['rank'],3);self.assertEqual(result['source_date'],'2026-10-16')
        self.assertIn('Kworb',result['source']);self.assertNotIn('Billboard',result['source'])
    def test_country_feed_has_actual_updated_date_and_covers(self):
        feed={'feed':{'updated':'Sat, 17 Oct 2026 17:51:03 +0000','results':[{'name':'Titre '+str(i),'artistName':'Artiste','artworkUrl100':'https://is1-ssl.mzstatic.com/image/100x100bb.jpg'} for i in range(50)]}}
        result=charts.fetch_definition(DEFS[1],lambda _:json.dumps(feed).encode());self.assertEqual(result['source_date'],'2026-10-17');self.assertEqual(result['entries'][0]['rank'],1);self.assertIn('600x600',result['entries'][0]['cover_url'])
    def test_genres_are_labelled_sales_and_keep_order(self):
        feed={'feed':{'updated':{'label':'2026-10-17T10:51:04-07:00'},'entry':[{'im:name':{'label':str(i)},'im:artist':{'label':'Artist'}} for i in range(50)]}}
        result=charts.fetch_definition(DEFS[2],lambda _:json.dumps(feed).encode());self.assertIn('ventes aux États-Unis',result['source']);self.assertEqual(result['entries'][-1]['rank'],50)
    def test_country_failure_uses_explicitly_labelled_official_sales_fallback(self):
        feed={'feed':{'updated':{'label':'2026-10-17T10:51:04-07:00'},'entry':[{'im:name':{'label':str(i)},'im:artist':{'label':'Artist'}} for i in range(50)]}}
        def get(url):
            if 'marketingtools' in url:raise OSError('502')
            return json.dumps(feed).encode()
        result=charts.fetch_definition(DEFS[1],get);self.assertIn('secours',result['source']);self.assertIn('ventes',result['source']);self.assertEqual(len(result['entries']),50)
    def test_incomplete_or_undated_result_is_rejected(self):
        with self.assertRaises(ValueError):charts.fetch_definition(DEFS[0],lambda _:b'<table></table>')
        with self.assertRaises(ValueError):charts.fetch_definition(DEFS[1],lambda _:b'{"feed":{"results":[]}}')
    def test_new_week_forces_refresh_even_when_cached_for_less_than_six_hours(self):
        sunday=datetime(2026,10,18,23,59,tzinfo=timezone.utc).timestamp();monday=sunday+120
        data={**self.data(),'checked_at':sunday};self.assertFalse(self.service.due(data,sunday));self.assertTrue(self.service.due(data,monday))
    def test_network_failure_keeps_original_date_and_entries(self):
        data=self.data();charts.atomic(self.service.folder/'monde.json',data)
        with self.assertRaises(OSError):self.service.refresh('monde',lambda _:(_ for _ in ()).throw(OSError('offline')))
        result=self.service.snapshot('monde');self.assertEqual(result['source_date'],data['source_date']);self.assertEqual(result['entries'],data['entries'])
    def test_variations_compare_same_chart_with_previous_week(self):
        old=self.data();charts.atomic(self.service.folder/'history/monde/2026-10-05.json',old)
        current=copy.deepcopy(old);current['entries'].reverse()
        for i,row in enumerate(current['entries'],1):row['rank']=i
        result=self.service.refresh('monde',lambda _:current)
        self.assertEqual(result['entries'][0]['last_week'],2);self.assertEqual(result['entries'][0]['trend'],'up');self.assertEqual(result['entries'][1]['trend'],'down')
    def test_legacy_cache_is_never_advertised_as_current_world_chart(self):
        charts.atomic(self.root/'cache/charts/monde.json',{'ts':1792250000,'entries':self.data()['entries']})
        result=self.service.snapshot('monde');self.assertTrue(result['stale']);self.assertEqual(result['source_date'],'');self.assertIn('Ancien',result['source'])
    def test_published_old_date_is_stale_even_after_a_successful_fetch(self):
        import time
        data={**self.data(),'source_date':'2026-01-01','week':charts.week(),'checked_at':time.time()};charts.atomic(self.service.folder/'monde.json',data)
        self.assertTrue(self.service.snapshot('monde')['stale'])
    def test_api_routes_expose_same_source_dates_without_billboard_mix(self):
        import ast
        from flask import Flask,jsonify,request
        tree=ast.parse((Path(__file__).resolve().parents[1]/'music.py').read_text(encoding='utf-8'))
        functions=[n for n in ast.walk(tree) if isinstance(n,ast.FunctionDef) and n.name in {'_m_top50','_m_charts','_m_chart'}]
        for node in functions:node.decorator_list=[]
        base=self.data();env={'jsonify':jsonify,'request':request,'_CHART_DEFS':DEFS,'_CHART_BY_KEY':{d[0]:d for d in DEFS},'_chart_snapshot':lambda key,limit:{**copy.deepcopy(base),'key':key,'entries':[dict(rank=1,title='Song',artist='Artist',cover_url='https://example.test/a.jpg',trend='up',last_week=2)]},'_match_chart_to_library':lambda rows:[dict(row,in_library=False) for row in rows]}
        exec(compile(ast.Module(body=functions,type_ignores=[]),'<isolated-chart-routes>','exec'),env)
        app=Flask(__name__)
        with app.test_request_context('/api/music/chart?key=france'):
            top=env['_m_top50']().json;directory=env['_m_charts']().json;country=env['_m_chart']().json
        self.assertEqual(top['source_date'],base['source_date']);self.assertEqual(top['source'],base['source']);self.assertEqual(top['entries'][0]['trend'],'up');self.assertEqual(country['key'],'france');self.assertEqual(len(directory['charts']),3)


if __name__=='__main__':unittest.main()

"""Éditions physiques : API et fichiers isolés, sans serveur ni bibliothèque modifiée."""
from contextlib import closing
import hashlib
import io
import json
from pathlib import Path
import sqlite3
import sys
import unittest
from unittest.mock import patch
import uuid

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from flask import Flask
from PIL import Image
import music_physical_editions as physical
import music_vinyl_metadata as metadata

RID="2abfaed1-ce66-4aa1-acbd-e785105c80f5"
OTHER="44b70fd7-90c4-4535-bf35-13da95df5df0"


def release(kind="vinyl",**extra):
    return {"id":RID,"title":"GUTS","status":"Official","disambiguation":"purple vinyl" if kind=="vinyl" else "CD",
            "artist-credit":[{"artist":{"id":"artist1","name":"Olivia Rodrigo"}}],"media":[{"format":'12" Vinyl' if kind=="vinyl" else "CD"}],**extra}


def artwork():
    return {"images":[{"image":"https://archive.org/download/fixture/front.jpg","types":["Front"],"front":True,"approved":True},
                      {"image":"https://archive.org/download/fixture/disc.jpg","types":["Medium"],"comment":"Side A","approved":True},
                      {"image":"https://archive.org/download/fixture/back.jpg","types":["Back"],"back":True,"approved":True}]}


class Client:
    def __init__(self,*values):self.values=iter(values);self.calls=[]
    def get_json(self,url):
        self.calls.append(url);value=next(self.values)
        if isinstance(value,Exception):raise value
        return value


class PhysicalTests(unittest.TestCase):
    def setUp(self):
        self.root=Path(__file__).resolve().parents[1]/"logs"/("physical-edition-test-"+uuid.uuid4().hex)
        self.root.mkdir()

    def test_real_edition_keeps_medium_front_and_provenance_together(self):
        client=Client({"releases":[release()]},artwork())
        result=physical.resolve_album("Olivia Rodrigo","GUTS",client)
        self.assertEqual(result["media_type"],"vinyl");self.assertEqual(result["colors"],["#8b68b1"])
        self.assertEqual(set(result["artwork"]),{"front","medium","back"})
        self.assertTrue(client.calls[1].endswith(RID))
        self.assertEqual(result["source_url"],"https://musicbrainz.org/release/"+RID)

    def test_cd_only_after_vinyl_search_with_exact_album_credit(self):
        client=Client({"releases":[release("cd")]},artwork())
        result=physical.resolve_album("Olivia Rodrigo","GUTS",client)
        self.assertEqual(result["media_type"],"cd")
        self.assertIn("release",client.calls[0]);self.assertEqual(len(client.calls),2)
        client=Client({"releases":[release(title="Another Album"),release("cd",**{"artist-credit":[{"artist":{"id":"other","name":"Other Artist"}}]})]})
        self.assertEqual(physical.resolve_album("Olivia Rodrigo","GUTS",client)["media_type"],"unknown")

    def test_ambiguous_artists_and_digital_only_never_invent_physical_edition(self):
        client=Client({"releases":[release(),release(id=OTHER,**{"artist-credit":[{"artist":{"id":"other","name":"Olivia Rodrigo"}}]})]})
        self.assertEqual(physical.resolve_album("Olivia Rodrigo","GUTS",client)["status"],"missing")
        client=Client({"releases":[release("cd",media=[{"format":"Digital Media"}])]})
        self.assertEqual(physical.resolve_album("Olivia Rodrigo","GUTS",client)["media_type"],"unknown")

    def test_exact_old_credited_name_survives_artist_rename(self):
        old=release("cd",title="I love",**{"artist-credit":[{"name":"(G)I‐DLE","artist":{"id":"0068ae6c-7156-40f9-a81f-39294af6a549","name":"i‐dle"}}]})
        result=physical.resolve_album("(G)I-DLE","I love",Client({"releases":[old]},artwork()))
        self.assertEqual(result["media_type"],"cd")

    def test_archive_redirect_is_upgraded_to_https_and_other_hosts_rejected(self):
        from urllib.request import Request
        handler=metadata._SameProviderRedirect()
        request=handler.redirect_request(Request("https://coverartarchive.org/release/"+RID),None,302,"",{},"http://archive.org/download/fixture/index.json")
        self.assertTrue(request.full_url.startswith("https://archive.org/"))
        request=handler.redirect_request(request,None,302,"",{},"https://ia600123.us.archive.org/fixture/index.json")
        self.assertTrue(request.full_url.startswith("https://ia600123.us.archive.org/"))
        with self.assertRaises(metadata.ProviderUnavailable):handler.redirect_request(request,None,302,"",{},"https://other.test/index.json")

    def test_secondary_discogs_photos_are_not_assumed_to_be_disc_labels(self):
        detail=release(relations=[{"url":{"resource":"https://www.discogs.com/release/28255030-Guts"}}])
        discogs={"title":"GUTS","artists":[{"name":"Olivia Rodrigo"}],"formats":[{"name":"Vinyl","text":"Purple"}],"images":[{"type":"secondary","uri":"https://i.discogs.com/photo.jpg"}]}
        result=physical.resolve_album("Olivia Rodrigo","GUTS",Client({"releases":[release()]},{},detail,discogs))
        self.assertEqual(result["artwork"],{});self.assertTrue(result["discogs_url"])

    def test_original_image_bytes_and_resolution_are_preserved_and_private(self):
        source=io.BytesIO();Image.new("RGB",(2400,2400),(20,10,30)).save(source,"JPEG");raw=source.getvalue()
        class Response(io.BytesIO):
            def geturl(self):return "https://archive.org/download/fixture/front.jpg"
        class Opener:
            def open(self,*args,**kwargs):return Response(raw)
        result={"artwork":{"front":{"url":"https://archive.org/download/fixture/front.jpg"}}}
        physical.cache_images(self.root,result,opener=Opener());entry=result["artwork"]["front"]
        self.assertEqual((entry["width"],entry["height"]),(2400,2400));self.assertTrue(entry["original"])
        cached=self.root/"cache/music-edition-art"/(entry["cache"]+".img")
        self.assertEqual(hashlib.sha256(cached.read_bytes()).digest(),hashlib.sha256(raw).digest())
        app=Flask(__name__);user=[None];physical.register_routes(app,self.root,lambda:user[0]);client=app.test_client()
        url=physical.public(result)["artwork"]["front"]["original_url"]
        self.assertEqual(client.get(url).status_code,401);user[0]={"id":1}
        response=client.get(url);self.assertEqual(response.data,raw);self.assertIn("private",response.headers["Cache-Control"])
        self.assertEqual(response.content_type,"image/jpeg");response.close()
        surface=client.get(physical.public(result)["artwork"]["front"]["url"])
        with Image.open(io.BytesIO(surface.data)) as small:self.assertEqual(max(small.size),1400)
        surface.close()
        self.assertEqual(client.get("/api/music/edition-art/../../private").status_code,404)

    def test_image_hosts_redirects_and_payloads_are_bounded(self):
        for url in ("http://localhost/secret","https://archive.org.evil.test/photo","https://user:pass@archive.org/photo","file:///etc/passwd","https://archive.org:444/photo"):
            self.assertFalse(physical.image_url(url))
        self.assertTrue(physical.image_url("https://ia600123.us.archive.org/photo.jpg"))
        with self.assertRaises(ValueError):physical.ImageRedirect().redirect_request(None,None,302,"",{},"https://localhost/photo")
        class Response(io.BytesIO):
            def geturl(self):return "https://archive.org/photo.jpg"
        class Opener:
            def open(self,*a,**kw):return Response(b"not an image")
        result=physical.cache_images(self.root,{"artwork":{"medium":{"url":"https://archive.org/photo.jpg"}}},opener=Opener())
        self.assertEqual(result["artwork_status"],"unavailable");self.assertNotIn("cache",result["artwork"]["medium"])

    def test_persistent_inventory_includes_every_album_appearance_without_writing_music(self):
        music=self.root/"music.db"
        with sqlite3.connect(music) as c:
            c.execute("CREATE TABLE track_albums(track_id TEXT,album_key TEXT,artist TEXT,album TEXT)")
            c.executemany("INSERT INTO track_albums VALUES('same',?,?,?)",[(str(i).zfill(16),"Artist","Album "+str(i)) for i in range(260)])
        before=music.read_bytes();s=physical.store(self.root)
        self.assertFalse(physical.discover_page(s,music)["done"])
        s=physical.store(self.root);self.assertFalse(physical.discover_page(s,music)["done"])
        self.assertTrue(physical.discover_page(s,music)["done"])
        with s.connect() as c:self.assertEqual(c.execute("SELECT COUNT(*) FROM albums").fetchone()[0],260)
        self.assertEqual(music.read_bytes(),before)
        albums=[{"key":"test","artist":"Artist","album":"Album 2"}]
        with patch.object(metadata.PublicClient,"get_json",side_effect=AssertionError("Network in a UI request")):
            physical.enrich_albums(self.root,albums)
        self.assertEqual(albums[0]["physical"]["status"],"pending")

    def test_found_cd_rechecked_so_new_vinyl_editions_can_be_discovered(self):
        s=physical.store(self.root);s.ensure([{"artist":"A","album":"B"}]);row=s.next_due(now=100)
        s.save(row,{"status":"found","media_type":"cd","artwork_status":"ready"},now=100)
        self.assertIsNone(s.next_due(now=101));self.assertIsNotNone(s.next_due(now=100+30*86400))
        s.save(row,{"status":"found","media_type":"vinyl","artwork_status":"ready"},now=100+30*86400)
        self.assertEqual(s.get("A","B")["media_type"],"vinyl")

    def test_bilingual_credit_and_generic_edition_suffix_are_searchable(self):
        self.assertEqual(physical.artist_query('(G)I-DLE((여자)아이들)'),'(G)I-DLE')
        self.assertEqual(physical.album_query('Diamond Dogs (2016 Remaster)'),'Diamond Dogs')
        self.assertEqual(physical.album_query('Live (Paris)'),'Live (Paris)')
        result=physical.resolve_album('(G)I-DLE((여자)아이들)','I love',Client({'releases':[release('cd',title='I love',**{'artist-credit':[{'artist':{'id':'artist1','name':'(G)I-DLE'}}]})]},artwork()))
        self.assertEqual(result['media_type'],'cd')

    def test_job_lock_coordinates_server_and_separate_enrichment_process(self):
        first=physical.acquire_job(self.root);self.assertIsNotNone(first)
        try:self.assertIsNone(physical.acquire_job(self.root))
        finally:physical.release_job(first)
        second=physical.acquire_job(self.root);self.assertIsNotNone(second);physical.release_job(second)

    def test_album_lookup_keeps_secondary_album_of_same_track_separate(self):
        music=self.root/"music.db"
        with sqlite3.connect(music) as c:
            c.execute("CREATE TABLE track_albums(track_id TEXT,album_key TEXT,artist TEXT,album TEXT)")
            c.executemany("INSERT INTO track_albums VALUES('same',?,?,?)",[("first","Artist","First"),("second","Artist","Second")])
        before=music.read_bytes();s=physical.store(self.root);s.ensure([{"artist":"Artist","album":"Second"}])
        s.save({"key":metadata.album_identity("Artist","Second")},{"status":"found","media_type":"cd","artist":"Artist","album":"Second","artwork":{}})
        app=Flask(__name__);user=[None];metadata.register_routes(app,root=self.root,music_db=music,current_user=lambda:user[0])
        with app.test_client() as c,patch.object(metadata.PublicClient,"get_json",side_effect=AssertionError("Network in a UI request")):
            self.assertEqual(c.get("/api/music/vinyl-appearance?keys=second").status_code,401)
            user[0]={"id":1};data=c.get("/api/music/vinyl-appearance?keys=first,second").json
            self.assertEqual(data["albums"]["first"]["status"],"pending")
            self.assertEqual(data["albums"]["second"]["media_type"],"cd")
            self.assertEqual(data["albums"]["second"]["album"],"Second")
            self.assertEqual(c.get("/api/music/vinyl-appearance?keys="+",".join(str(i) for i in range(65))).status_code,400)
        self.assertEqual(before,music.read_bytes())

    def test_runtime_uses_background_subprocess_without_importing_server(self):
        import media_work
        with patch.object(media_work,"_run",return_value={"info":{"status":"found","media_type":"cd"}}) as run:
            result=physical.isolated(self.root,"Artist","Album")
        self.assertEqual(result["media_type"],"cd");self.assertEqual(run.call_args.args[0]["operation"],"physical_edition")
        self.assertNotIn("server",sys.modules);self.assertNotIn("music",sys.modules)

    def test_actual_album_directory_filters_whole_catalogue_before_pagination(self):
        import ast,re,unicodedata
        from flask import jsonify,request
        tree=ast.parse((Path(__file__).resolve().parents[1]/"music.py").read_text(encoding="utf-8"))
        function=next(n for n in ast.walk(tree) if isinstance(n,ast.FunctionDef) and n.name=="_directory_page")
        env={"jsonify":jsonify,"request":request,"re":re,"unicodedata":unicodedata}
        exec(compile(ast.Module(body=[function],type_ignores=[]),"<isolated-directory>","exec"),env)
        rows=[{"key":str(i),"album":"Album "+str(i),"artist":"Artist","physical":{"status":"found","media_type":"cd" if i%2 else "vinyl"}} for i in range(150)]
        app=Flask(__name__)
        app.add_url_rule("/albums",view_func=lambda:env["_directory_page"](rows,"albums"))
        with app.test_client() as c:
            data=c.get("/albums?format=cd&offset=60&limit=60").json
            self.assertEqual(data["total"],75);self.assertEqual(len(data["albums"]),15);self.assertFalse(data["has_more"])
            self.assertTrue(all(r["physical"]["media_type"]=="cd" for r in data["albums"]))
            self.assertEqual(data["formats"],{"all":150,"vinyl":75,"cd":75,"unknown":0})
            self.assertEqual(c.get("/albums?format=nope&limit=60").status_code,400)

    def test_both_formats_keep_distinct_editions_and_original_medium_images(self):
        vinyl,cd=release(),release('cd',id=OTHER)
        v_art=artwork();c_art=artwork();c_art['images'][1]['image']='https://archive.org/download/fixture/cd.jpg'
        result=physical.resolve_album('Olivia Rodrigo','GUTS',Client({'releases':[vinyl,cd]},v_art,c_art))
        self.assertEqual(physical.available_formats(result),['vinyl','cd'])
        self.assertEqual(result['editions']['vinyl']['release_id'],RID)
        self.assertEqual(result['editions']['cd']['release_id'],OTHER)
        self.assertNotEqual(result['editions']['vinyl']['artwork']['medium']['url'],result['editions']['cd']['artwork']['medium']['url'])
        self.assertEqual(result['editions']['vinyl']['artwork']['medium']['layout'],'full')
        self.assertEqual(physical.select_format(result,'cd')['media_type'],'cd')

    def test_catalogue_pass_records_both_formats_without_scan_requests_or_private_candidates_in_api(self):
        client=Client({'releases':[release(),release('cd',id=OTHER)]})
        result=physical.resolve_album('Olivia Rodrigo','GUTS',client,include_artwork=False)
        self.assertEqual(len(client.calls),1)
        self.assertEqual(result['artwork_status'],'pending')
        self.assertEqual(physical.available_formats(result),['vinyl','cd'])
        self.assertTrue(result['editions']['cd']['_candidate_releases'])
        api=physical.public(result)
        self.assertNotIn('_candidate_releases',json.dumps(api))
        self.assertEqual(set(api['editions']),{'vinyl','cd'})

    def test_inventory_precedes_artwork_unless_album_is_currently_visible(self):
        s=physical.store(self.root);s.ensure([{'artist':'A','album':'One'},{'artist':'B','album':'Two'}])
        pending=physical.resolve_album('Olivia Rodrigo','GUTS',Client({'releases':[release()]}),include_artwork=False)
        key=metadata.album_identity('A','One');s.save({'key':key,'priority':90},pending,now=100)
        self.assertEqual(s.next_due(now=103)['album'],'Two')
        s.ensure([{'artist':'A','album':'One'}],priority=2_000_000)
        self.assertEqual(s.next_due(now=__import__('time').time()+3)['album'],'One')

    def test_transient_provider_failure_keeps_both_verified_formats(self):
        s=physical.store(self.root);s.ensure([{'artist':'Olivia Rodrigo','album':'GUTS'}]);row=s.next_due()
        result=physical.resolve_album('Olivia Rodrigo','GUTS',Client({'releases':[release(),release('cd',id=OTHER)]}),include_artwork=False)
        s.save(row,result);s.save(row,metadata.fallback('pending','provider_http_503'),retry_after=300)
        self.assertEqual(physical.available_formats(s.get('Olivia Rodrigo','GUTS')),['vinyl','cd'])

    def test_artwork_service_cooldown_does_not_block_catalogue_inventory(self):
        s=physical.store(self.root);s.ensure([{'artist':'A','album':'One'},{'artist':'B','album':'Two'}])
        result=physical.resolve_album('Olivia Rodrigo','GUTS',Client({'releases':[release()]}),include_artwork=False)
        s.save({'key':metadata.album_identity('A','One')},result,now=100)
        s.set_state('artwork_provider_after',2000)
        self.assertEqual(s.next_due(now=103)['album'],'Two')

    def test_real_album_api_counts_one_album_in_each_available_format(self):
        import ast,re,unicodedata
        from flask import jsonify,request
        tree=ast.parse((Path(__file__).resolve().parents[1]/'music.py').read_text(encoding='utf-8'))
        function=next(n for n in ast.walk(tree) if isinstance(n,ast.FunctionDef) and n.name=='_directory_page')
        env={'jsonify':jsonify,'request':request,'re':re,'unicodedata':unicodedata}
        exec(compile(ast.Module(body=[function],type_ignores=[]),'<isolated-directory>','exec'),env)
        result=physical.resolve_album('Olivia Rodrigo','GUTS',Client({'releases':[release(),release('cd',id=OTHER)]}),include_artwork=False)
        rows=[{'key':'both','artist':'Olivia Rodrigo','album':'GUTS','physical':physical.public(result)}]
        app=Flask(__name__);app.add_url_rule('/albums',view_func=lambda:env['_directory_page'](rows,'albums'))
        with app.test_client() as c:
            for kind in ['cd','vinyl']:
                data=c.get('/albums?format='+kind+'&limit=60').json
                self.assertEqual(data['formats'],{'all':1,'vinyl':1,'cd':1,'unknown':0})
                self.assertEqual(data['albums'][0]['physical']['media_type'],kind)
                self.assertEqual(data['albums'][0]['physical']['selected_format'],kind)
                self.assertEqual(set(data['albums'][0]['physical']['editions']),{'vinyl','cd'})

    def test_discogs_artist_link_checks_release_identity_and_format(self):
        aid="6925db17-f35e-42f3-a4eb-84ee6bf5d4b0"
        chosen=release("cd",**{"artist-credit":[{"artist":{"id":aid,"name":"Olivia Rodrigo"}}]})
        artist={"relations":[{"url":{"resource":"https://www.discogs.com/artist/8394844"}}]}
        refs={"releases":[{"id":123,"type":"release","title":"GUTS","role":"Main"}]}
        discogs={"id":123,"title":"GUTS","artists":[{"id":8394844}],"formats":[{"name":"CD"}],"images":[{"type":"primary","uri":"https://i.discogs.com/front.jpg"}]}
        result=physical.discogs_candidate(chosen,"Olivia Rodrigo","GUTS","cd",Client(artist,refs,discogs))
        self.assertEqual(result["source_url"],"https://www.discogs.com/release/123")
        self.assertIsNone(physical.discogs_candidate(chosen,"Olivia Rodrigo","GUTS","cd",Client(artist,refs,{**discogs,"artists":[{"id":444}]})))


if __name__=="__main__":unittest.main()

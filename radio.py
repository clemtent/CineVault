# -*- coding: utf-8 -*-
"""RADIO (contrat R2) : annuaire de radios QUI MARCHENT, ce qui joue, logos, épingles.

Sources
- Sélection SOIGNÉE (Montréal d'abord, français ET anglais) : flux officiels vérifiés un par
  un — StreamTheWorld (Bell, Cogeco…), Radio-Canada/CBC, Radio France, NRJ, iHeart…
- + les radios les plus écoutées du Canada, de la France et des États-Unis dans Radio
  Browser (annuaire libre radio-browser.info).
Chaque flux est ESSAYÉ (toutes les 6 h) : seules les radios qui répondent sont proposées.

Ce qui joue : StreamTheWorld → API publique Triton « nowplaying » ; Radio France → livemeta ;
sinon les métadonnées ICY du flux (StreamTitle). Pochette du morceau via Deezer.
Logos : celui de l'INFOBOX Wikipédia de la station (sinon l'icône du site), posé sur une
tuile carrée 256 px, mis en cache dans cache/radio/logos (récupérés EN SÉRIE : Wikipédia
répond du HTML quand on le bombarde).
Épingles « Tes radios » : 3 au plus par compte, dans cache/radio/radio.db.
"""
from __future__ import annotations

import concurrent.futures as cf
import io
import json
import os
import re
import sqlite3
import threading
import time
import unicodedata
from contextlib import closing

import requests
from flask import Response, abort, jsonify, request

ROOT = os.path.dirname(os.path.abspath(__file__))
DIR = os.path.join(ROOT, "cache", "radio")
LOGOS = os.path.join(DIR, "logos")
STATE = os.path.join(DIR, "stations.json")
DB = os.path.join(DIR, "radio.db")
_UA = "CineVault/2.46 (radio familiale privee)"
# Wikimedia : User-Agent descriptif, faible volume (politique « Wikimedia APIs / Rate limits »)
_WIKI_UA = ("CineVault-Radio/1.0 (self-hosted family media server; fetches each station logo once, then caches it) python-requests")
_WIKI_GAP = 1.5                 # secondes entre deux appels à l'API Wikimedia
_WIKI_IMG_GAP = 4.0             # … et entre deux IMAGES (upload.wikimedia.org limite par adresse IP)
# (vignettes en 500 px : une des tailles « standard » que Wikimedia garde en cache)
_BUA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        "(KHTML, like Gecko) Chrome/126.0 Safari/537.36")
RB = "https://de1.api.radio-browser.info/json/stations/search"
STW = "https://playerservices.streamtheworld.com/api/livestream-redirect/{}"
REFRESH_S = 24 * 3600          # reconstruction de l'annuaire
CHECK_S = 6 * 3600             # nouvel essai de chaque flux
MAX_PINS = 3
LOGO_SIZE = 256

REGIONS = [("montreal", "Montréal"), ("quebec", "Québec"), ("canada", "Canada"),
           ("france", "France"), ("usa", "États-Unis")]
GENRES = [("hits", "Hits"), ("pop", "Pop & adulte"), ("rock", "Rock"), ("talk", "Actualités & talk"),
          ("sport", "Sport"), ("variete", "Francophone & variété"), ("jazz", "Jazz & blues"),
          ("classique", "Classique"), ("country", "Country"), ("hiphop", "Hip-hop & R&B"),
          ("electro", "Électro & dance"), ("retro", "Rétro"), ("alternatif", "Alternatif & indé"),
          ("chill", "Chill & ambiance"), ("metal", "Métal"), ("world", "Monde")]
_GENRE_LABEL = dict(GENRES)

# ── Sélection soignée ────────────────────────────────────────────────────────────
# stw = mount StreamTheWorld (flux {stw}AAC.aac + morceau Triton) ; stwmp3 = mount CBC (.mp3) ;
# url = flux direct (url2 = secours) ; rb = nom cherché dans Radio Browser ;
# rf = id Radio France (livemeta) ; wiki = « langue:Titre » de la page Wikipédia (logo).
_M, _Q, _C, _F, _U = "montreal", "quebec", "canada", "france", "usa"
_IM = "https://{}.ice.infomaniak.ch/{}"
CURATED = [
    # ── Montréal, francophone
    dict(id="ckoi", name="CKOI 96.9", city="Montréal", region=_M, lang="fr", freq="96,9 FM", genre="hits", stw="CKOIFM", wiki="fr:CKOI-FM"),
    dict(id="985", name="98.5 Montréal", city="Montréal", region=_M, lang="fr", freq="98,5 FM", genre="talk", stw="CHMPFM", wiki="fr:CHMP-FM"),
    dict(id="rythme-mtl", name="Rythme 105.7", city="Montréal", region=_M, lang="fr", freq="105,7 FM", genre="pop", stw="CFGLFM", wiki="fr:CFGL-FM"),
    dict(id="energie-mtl", name="Énergie 94.3", city="Montréal", region=_M, lang="fr", freq="94,3 FM", genre="rock", stw="CKMFFM", wiki="fr:CKMF-FM"),
    dict(id="rouge-mtl", name="Rouge 107.3", city="Montréal", region=_M, lang="fr", freq="107,3 FM", genre="pop", stw="CITEFM", wiki="fr:CITE-FM"),
    dict(id="bpm-sports", name="BPM Sports 91.9", city="Montréal", region=_M, lang="fr", freq="91,9 FM", genre="sport", stw="CKLXFM", wiki="fr:CKLX-FM"),
    dict(id="ici-premiere-mtl", name="ICI Première", city="Montréal", region=_M, lang="fr", freq="95,1 FM", genre="talk",
         url="https://rcavliveaudio.akamaized.net/hls/live/2006635/P-2QMTL0_MTL/master.m3u8", hls=True, wiki="fr:CBF-FM"),
    dict(id="ici-musique-mtl", name="ICI Musique", city="Montréal", region=_M, lang="fr", freq="100,7 FM", genre="variete",
         url="https://rcavliveaudio.akamaized.net/hls/live/2006979/M-7QMTL0_MTL/master.m3u8", hls=True, wiki="fr:CBFX-FM"),
    dict(id="ici-classique", name="ICI Musique Classique", city="Montréal", region=_M, lang="fr", genre="classique",
         url="https://rcavliveaudio.akamaized.net/hls/live/2007000/MUSE/master.m3u8", hls=True, wiki="fr:CBFX-FM"),
    dict(id="qub-radio", name="QUB radio 99,5", city="Montréal", region=_M, lang="fr", freq="99,5 FM", genre="talk", stw="QUB_RADIO", wiki="fr:QUB radio"),
    dict(id="circulation-730", name="Radio Circulation 730", city="Montréal", region=_M, lang="fr", freq="730 AM", genre="talk", stw="CKACAM", wiki="fr:CKAC"),
    dict(id="cism", name="CISM 89.3", city="Montréal", region=_M, lang="fr", freq="89,3 FM", genre="alternatif",
         url="http://stream03.ustream.ca/cism128.mp3", wiki="fr:CISM-FM"),
    # ── Montréal, anglophone
    dict(id="chom", name="CHOM 97.7", city="Montréal", region=_M, lang="en", freq="97,7 FM", genre="rock", stw="CHOMFM", wiki="en:CHOM-FM"),
    dict(id="virgin-mtl", name="Virgin Radio 95.9", city="Montréal", region=_M, lang="en", freq="95,9 FM", genre="hits", stw="CJFMFM", wiki="en:CJFM-FM"),
    dict(id="beat-925", name="The Beat 92.5", city="Montréal", region=_M, lang="en", freq="92,5 FM", genre="hits", stw="CKBEFM", wiki="en:CKBE-FM"),
    dict(id="cjad", name="CJAD 800", city="Montréal", region=_M, lang="en", freq="800 AM", genre="talk", stw="CJADAM", wiki="en:CJAD"),
    dict(id="tsn690", name="TSN 690", city="Montréal", region=_M, lang="en", freq="690 AM", genre="sport", stw="CKGMAM", wiki="en:CKGM"),
    dict(id="cbc-one-mtl", name="CBC Radio One", city="Montréal", region=_M, lang="en", freq="88,5 FM", genre="talk", stwmp3="CBMEFM_CBC", wiki="en:CBME-FM"),
    dict(id="ckut", name="CKUT 90.3", city="Montréal", region=_M, lang="en", freq="90,3 FM", genre="alternatif",
         url="https://delray.ckut.ca:8001/ckut-live-128", wiki="en:CKUT-FM"),
    dict(id="cjlo", name="CJLO 1690", city="Montréal", region=_M, lang="en", freq="1690 AM", genre="alternatif",
         url="http://rosetta.shoutca.st:8883/stream", wiki="en:CJLO"),
    dict(id="kic-country", name="KIC Country 89.9", city="Montréal", region=_M, lang="en", freq="89,9 FM", genre="country",
         url="http://andromeda.shoutca.st:8221/stream", wiki="en:CKKI-FM"),
    # ── Québec (province)
    dict(id="radiox-qc", name="Radio X 98.1", city="Québec", region=_Q, lang="fr", freq="98,1 FM", genre="talk",
         url="http://icecast-choi.rncm.ca/choi.aac", wiki="fr:CHOI-FM"),
    dict(id="chyz", name="CHYZ 94.3", city="Québec", region=_Q, lang="fr", freq="94,3 FM", genre="alternatif",
         url="http://ecoutez.chyz.ca:8000/;", wiki="fr:CHYZ-FM"),
    dict(id="rouge-qc", name="Rouge 107.5", city="Québec", region=_Q, lang="fr", freq="107,5 FM", genre="pop", stw="CITFFM", wiki="fr:CITF-FM"),
    dict(id="energie-qc", name="Énergie 98.9", city="Québec", region=_Q, lang="fr", freq="98,9 FM", genre="rock", stw="CHIKFM", wiki="fr:CHIK-FM"),
    dict(id="ici-premiere-qc", name="ICI Première Québec", city="Québec", region=_Q, lang="fr", freq="106,3 FM", genre="talk",
         url="https://rcavliveaudio.akamaized.net/hls/live/2006953/P-2QQUE0_QUE/master.m3u8", hls=True, wiki="fr:CBV-FM"),
    dict(id="rouge-saguenay", name="Rouge 96.9", city="Saguenay", region=_Q, lang="fr", freq="96,9 FM", genre="pop", stw="CFIXFM", wiki="fr:CFIX-FM"),
    dict(id="energie-saguenay", name="Énergie 94.5", city="Saguenay", region=_Q, lang="fr", freq="94,5 FM", genre="rock", stw="CJABFM", wiki="fr:CJAB-FM"),
    dict(id="fm1047", name="104.7 Outaouais", city="Gatineau", region=_Q, lang="fr", freq="104,7 FM", genre="talk", stw="CKOFFM", wiki="fr:CKOF-FM"),
    # ── Québec : toutes les régions (30 sept : « mets le 104.9 et tout le Québec »)
    dict(id="fm93", name="FM93", city="Québec", region=_Q, lang="fr", freq="93,3 FM", genre="talk", stw="CJMFFM", wiki="fr:CJMF-FM"),
    dict(id="rythme-qc", name="Rythme 102.9", city="Québec", region=_Q, lang="fr", freq="102,9 FM", genre="pop", stw="CFOMFM", wiki="fr:CFOM-FM"),
    dict(id="blvd-1021", name="BLVD 102.1", city="Québec", region=_Q, lang="fr", freq="102,1 FM", genre="retro", url="https://stream-cfel-rr01.leclerccom.com/cfel.mp3", wiki="fr:CFEL-FM"),
    dict(id="wknd-919", name="WKND 91.9", city="Québec", region=_Q, lang="fr", freq="91,9 FM", genre="hits", url="https://stream-cjec-rr01.leclerccom.com/cjec.mp3", wiki="fr:CJEC-FM"),
    dict(id="classique-qc", name="Radio Classique 92.7", city="Québec", region=_Q, lang="fr", freq="92,7 FM", genre="classique", url="https://listen.radioking.com/radio/256885/stream/301510", wiki="fr:CJSQ-FM"),
    dict(id="ici-musique-qc", name="ICI Musique Québec", city="Québec", region=_Q, lang="fr", freq="95,3 FM", genre="variete", url="https://rcavliveaudio.akamaized.net/hls/live/2006650/M-7QQUE0_QUE/master.m3u8", hls=True, wiki="fr:CBVX-FM"),
    dict(id="cbc-one-qc", name="CBC Radio One Québec", city="Québec", region=_Q, lang="en", freq="104,7 FM", genre="talk", stwmp3="CBVEFM_CBC", wiki="en:CBVE-FM"),
    dict(id="ckia", name="CKIA 88.3", city="Québec", region=_Q, lang="fr", freq="88,3 FM", genre="alternatif", url="https://stream2.statsradio.com/8148/stream", wiki="fr:CKIA-FM"),
    dict(id="cjmd", name="CJMD 96.9", city="Lévis", region=_Q, lang="fr", freq="96,9 FM", genre="variete", url="https://arcq.streamb.live/SB00213", wiki="fr:CJMD-FM"),
    dict(id="estrie-1077", name="107,7 Estrie", city="Sherbrooke", region=_Q, lang="fr", freq="107,7 FM", genre="talk", stw="CKOYFM", wiki="fr:CKOY-FM"),
    dict(id="rythme-estrie", name="Rythme 93.7", city="Sherbrooke", region=_Q, lang="fr", freq="93,7 FM", genre="pop", stw="CFGEFM", wiki="fr:CFGE-FM"),
    dict(id="energie-estrie", name="Énergie 106.1", city="Sherbrooke", region=_Q, lang="fr", freq="106,1 FM", genre="rock", stw="CIMOFM", wiki="fr:CIMO-FM"),
    dict(id="ici-premiere-estrie", name="ICI Première Estrie", city="Sherbrooke", region=_Q, lang="fr", genre="talk", url="https://rcavliveaudio.akamaized.net/hls/live/2006971/P-2QSHE0_SHE/master.m3u8", hls=True, wiki="fr:CBF-FM-10"),
    dict(id="mauricie-1069", name="106,9 Mauricie", city="Trois-Rivières", region=_Q, lang="fr", freq="106,9 FM", genre="talk", stw="CKOBFM", wiki="fr:CKOB-FM"),
    dict(id="rythme-mauricie", name="Rythme 100.1", city="Trois-Rivières", region=_Q, lang="fr", freq="100,1 FM", genre="pop", stw="CJEBFM", wiki="fr:CJEB-FM"),
    dict(id="energie-mauricie", name="Énergie 102.3", city="Trois-Rivières", region=_Q, lang="fr", freq="102,3 FM", genre="rock", stw="CIGBFM", wiki="fr:CIGB-FM"),
    dict(id="rouge-mauricie", name="Rouge 94.7", city="Trois-Rivières", region=_Q, lang="fr", freq="94,7 FM", genre="pop", stw="CHEYFM", wiki="fr:CHEY-FM"),
    dict(id="ici-premiere-mauricie", name="ICI Première Mauricie", city="Trois-Rivières", region=_Q, lang="fr", genre="talk", url="https://rcavliveaudio.akamaized.net/hls/live/2006974/P-2QTRV0_TRV/master.m3u8", hls=True, wiki="fr:CBF-FM-8"),
    dict(id="energie-gatineau", name="Énergie 104.1", city="Gatineau", region=_Q, lang="fr", freq="104,1 FM", genre="rock", stw="CKTFFM", wiki="fr:CKTF-FM"),
    dict(id="rouge-gatineau", name="Rouge 94.9", city="Gatineau", region=_Q, lang="fr", freq="94,9 FM", genre="pop", stw="CIMFFM", wiki="fr:CIMF-FM"),
    dict(id="m105", name="M105", city="Granby", region=_Q, lang="fr", freq="104,9 FM", genre="hits", stw="CFXMFM", wiki="fr:CFXM-FM"),
    dict(id="o-1065", name="O 106.5", city="Saint-Hyacinthe", region=_Q, lang="fr", freq="106,5 FM", genre="pop", stw="CFEIFM", wiki="fr:CFEI-FM"),
    dict(id="o-1035", name="O 103.5", city="Joliette", region=_Q, lang="fr", freq="103,5 FM", genre="pop", stw="CJLM_FM", wiki="fr:CJLM-FM"),
    dict(id="viva-drummond", name="Viva 105.3", city="Drummondville", region=_Q, lang="fr", freq="105,3 FM", genre="retro", stw="CHRDFM", wiki="fr:CHRD-FM"),
    dict(id="viva-rimouski", name="Viva 102.9", city="Rimouski", region=_Q, lang="fr", freq="102,9 FM", genre="retro", stw="CJOIFM", wiki="fr:CJOI-FM"),
    dict(id="cfyx", name="CFYX 93.3", city="Rimouski", region=_Q, lang="fr", freq="93,3 FM", genre="hits", url="https://stream.statsradio.com:8048/stream", wiki="fr:CFYX-FM"),
    dict(id="ici-premiere-rimouski", name="ICI Première Bas-Saint-Laurent", city="Rimouski", region=_Q, lang="fr", genre="talk", url="https://rcavliveaudio.akamaized.net/hls/live/2006651/P-2QRIM0_RIM/master.m3u8", hls=True, wiki="fr:CJBR-FM"),
    dict(id="viva-thetford", name="Viva 105.5", city="Thetford Mines", region=_Q, lang="fr", freq="105,5 FM", genre="retro", stw="CKLD_FM", wiki="fr:CKLD-FM"),
    dict(id="plaisir-victo", name="Plaisir 101.9", city="Victoriaville", region=_Q, lang="fr", freq="101,9 FM", genre="pop", stw="CFDA_FM", wiki="fr:CFDA-FM"),
    dict(id="plaisir-matane", name="Plaisir 105.3", city="Matane", region=_Q, lang="fr", freq="105,3 FM", genre="pop", stw="CHRM_FM", wiki="fr:CHRM-FM"),
    dict(id="viva-abitibi", name="Viva FM Abitibi", city="Rouyn-Noranda", region=_Q, lang="fr", freq="96,5 FM", genre="retro", stw="CHOA_FM", wiki="fr:CHOA-FM"),
    dict(id="ici-premiere-abitibi", name="ICI Première Abitibi", city="Rouyn-Noranda", region=_Q, lang="fr", genre="talk", url="https://rcavliveaudio.akamaized.net/hls/live/2006955/P-2QROU0_ROU/master.m3u8", hls=True, wiki="fr:CHLM-FM"),
    dict(id="hitcountry-957", name="Hit Country 95.7", city="Plessisville", region=_Q, lang="fr", freq="95,7 FM", genre="country", stw="CKYQ_FM", wiki="fr:CKYQ-FM"),
    dict(id="hitcountry-beauce", name="Hit Country 105.5", city="Beauce", region=_Q, lang="fr", freq="105,5 FM", genre="country", stw="CHCT_FM"),
    dict(id="mix-997", name="Mix 99.7", city="Saint-Georges", region=_Q, lang="fr", freq="99,7 FM", genre="hits", url="https://stream.statsradio.com:8054/stream", wiki="fr:CHJM-FM"),
    dict(id="coolfm-beauce", name="CoolFM Beauce", city="Beauce", region=_Q, lang="fr", genre="hits", url="https://stream.statsradio.com:8040/stream"),
    dict(id="ckaj", name="CKAJ 92.5", city="Saguenay", region=_Q, lang="fr", freq="92,5 FM", genre="alternatif", url="http://stream.statsradio.com:8060/stream", wiki="fr:CKAJ-FM"),
    dict(id="ici-premiere-saguenay", name="ICI Première Saguenay", city="Saguenay", region=_Q, lang="fr", genre="talk", url="https://rcavliveaudio.akamaized.net/hls/live/2006969/P-2QSAG0_SAG/master.m3u8", hls=True, wiki="fr:CBJ-FM"),
    dict(id="ici-musique-saguenay", name="ICI Musique Saguenay", city="Saguenay", region=_Q, lang="fr", genre="variete", url="https://rcavliveaudio.akamaized.net/hls/live/2006988/M-7QSAG0_SAG/master.m3u8", hls=True),
    dict(id="chlc-971", name="CHLC 97.1", city="Baie-Comeau", region=_Q, lang="fr", freq="97,1 FM", genre="hits", url="https://stream2.statsradio.com:8120/stream", wiki="fr:CHLC-FM"),
    dict(id="ici-premiere-cotenord", name="ICI Première Côte-Nord", city="Sept-Îles", region=_Q, lang="fr", genre="talk", url="https://rcavliveaudio.akamaized.net/hls/live/2006970/P-2QSEP0_SEP/master.m3u8", hls=True),
    dict(id="cibm-107", name="CIBM FM107", city="Rivière-du-Loup", region=_Q, lang="fr", freq="107,1 FM", genre="hits", url="https://stream.statsradio.com:8050/stream", wiki="fr:CIBM-FM"),
    dict(id="ciho", name="Charlevoix 96.3", city="Charlevoix", region=_Q, lang="fr", freq="96,3 FM", genre="variete", url="http://stream.cloudmjs.com:8000/ciho.mp3", wiki="fr:CIHO-FM"),
    dict(id="ici-premiere-gaspesie", name="ICI Première Gaspésie", city="Matane", region=_Q, lang="fr", genre="talk", url="https://rcavliveaudio.akamaized.net/hls/live/2006951/P-2QMAT0_MAT/master.m3u8", hls=True),
    dict(id="chnc", name="CHNC 107.1", city="Gaspésie", region=_Q, lang="fr", freq="107,1 FM", genre="variete", url="https://stream2.statsradio.com:8098/stream", wiki="fr:CHNC-FM"),
    # ── Montréal : rive-sud / ouest
    dict(id="ckrk", name="K103.7", city="Kahnawake", region=_M, lang="en", freq="103,7 FM", genre="hits", url="http://stream.statsradio.com:8092/stream", wiki="en:CKRK-FM"),
    dict(id="ckvl", name="CKVL 100.1", city="LaSalle", region=_M, lang="fr", freq="100,1 FM", genre="alternatif", url="https://stream.statsradio.com:8072/stream", wiki="fr:CKVL-FM"),
    # ── Canada
    dict(id="chum-1045", name="CHUM 104.5", city="Toronto", region=_C, lang="en", freq="104,5 FM", genre="hits", stw="CHUMFM", wiki="en:CHUM-FM"),
    dict(id="virgin-to", name="Virgin Radio 99.9", city="Toronto", region=_C, lang="en", freq="99,9 FM", genre="hits", stw="CKFMFM", wiki="en:CKFM-FM"),
    dict(id="newstalk-1010", name="Newstalk 1010", city="Toronto", region=_C, lang="en", freq="1010 AM", genre="talk", stw="CFRBAM", wiki="en:CFRB"),
    dict(id="tsn-1050", name="TSN 1050", city="Toronto", region=_C, lang="en", freq="1050 AM", genre="sport", stw="CHUMAM", wiki="en:CHUM (AM)"),
    dict(id="680-news", name="680 News", city="Toronto", region=_C, lang="en", freq="680 AM", genre="talk",
         url="https://rogers-hls.leanstream.co/rogers/tor680.stream/playlist.m3u8", hls=True, wiki="en:CFTR (AM)"),
    dict(id="kiss-925", name="KiSS 92.5", city="Toronto", region=_C, lang="en", freq="92,5 FM", genre="hits",
         url="https://rogers-hls.leanstream.co/rogers/tor925.stream/playlist.m3u8", hls=True, wiki="en:CKIS-FM"),
    dict(id="q107", name="Q107", city="Toronto", region=_C, lang="en", freq="107,1 FM", genre="rock",
         url="http://live.leanstream.co/CILQFM", wiki="en:CILQ-FM"),
    dict(id="boom-973", name="Boom 97.3", city="Toronto", region=_C, lang="en", freq="97,3 FM", genre="retro",
         url="http://newcap.leanstream.co/CHBMFM", wiki="en:CHBM-FM"),
    dict(id="indie88", name="Indie88", city="Toronto", region=_C, lang="en", freq="88,1 FM", genre="alternatif",
         url="https://localradio.streamb.live/SB00348", wiki="en:CIND-FM"),
    dict(id="jazzfm91", name="JAZZ.FM91", city="Toronto", region=_C, lang="en", freq="91,1 FM", genre="jazz", rb="JAZZ.FM91", wiki="en:CJRT-FM"),
    dict(id="cbc-one-to", name="CBC Radio One Toronto", city="Toronto", region=_C, lang="en", freq="99,1 FM", genre="talk", stwmp3="CBLAFM_CBC", wiki="en:CBLA-FM"),
    dict(id="cbc-music", name="CBC Music", city="Toronto", region=_C, lang="en", genre="variete", stwmp3="CBLFM_CBC", wiki="en:CBL-FM"),
    dict(id="move-1003", name="Move 100.3", city="Ottawa", region=_C, lang="en", freq="100,3 FM", genre="hits", stw="CJMJFM", wiki="en:CJMJ-FM"),
    dict(id="cfra", name="CFRA 580", city="Ottawa", region=_C, lang="en", freq="580 AM", genre="talk", stw="CFRAAM", wiki="en:CFRA"),
    dict(id="virgin-van", name="Virgin Radio 94.5", city="Vancouver", region=_C, lang="en", freq="94,5 FM", genre="hits", stw="CFBTFM", wiki="en:CFBT-FM"),
    dict(id="z953", name="Z95.3", city="Vancouver", region=_C, lang="en", freq="95,3 FM", genre="hits",
         url="http://newcap.leanstream.co/CKZZFM", wiki="en:CKZZ-FM"),
    dict(id="cbc-music-pacific", name="CBC Music Pacifique", city="Vancouver", region=_C, lang="en", genre="variete", stwmp3="CBUFM_CBC", wiki="en:CBU-FM"),
    dict(id="virgin-yyc", name="Virgin Radio 98.5", city="Calgary", region=_C, lang="en", freq="98,5 FM", genre="hits", stw="CIBKFM", wiki="en:CIBK-FM"),
    dict(id="ckua", name="CKUA", city="Edmonton", region=_C, lang="en", genre="variete", rb="CKUA Radio Network", wiki="en:CKUA Radio Network"),
    # ── France
    dict(id="fr-inter", name="France Inter", city="Paris", region=_F, lang="fr", genre="talk", rf=1,
         url="https://icecast.radiofrance.fr/franceinter-hifi.aac", wiki="fr:France Inter"),
    dict(id="fr-info", name="franceinfo", city="Paris", region=_F, lang="fr", genre="talk", rf=2,
         url="https://icecast.radiofrance.fr/franceinfo-hifi.aac", wiki="fr:France Info"),
    dict(id="fr-culture", name="France Culture", city="Paris", region=_F, lang="fr", genre="talk", rf=5,
         url="https://icecast.radiofrance.fr/franceculture-hifi.aac", wiki="fr:France Culture"),
    dict(id="fr-musique", name="France Musique", city="Paris", region=_F, lang="fr", genre="classique", rf=4,
         url="https://icecast.radiofrance.fr/francemusique-hifi.aac", wiki="fr:France Musique"),
    dict(id="fr-fip", name="FIP", city="Paris", region=_F, lang="fr", genre="variete", rf=7,
         url="https://icecast.radiofrance.fr/fip-hifi.aac", wiki="fr:FIP (radio)"),
    dict(id="fr-mouv", name="Mouv'", city="Paris", region=_F, lang="fr", genre="hiphop", rf=6,
         url="https://icecast.radiofrance.fr/mouv-hifi.aac", wiki="fr:Mouv'"),
    dict(id="fr-nrj", name="NRJ", city="Paris", region=_F, lang="fr", genre="hits",
         url="https://streaming.nrjaudio.fm/ou5k6tirv93h", wiki="fr:NRJ"),
    dict(id="fr-skyrock", name="Skyrock", city="Paris", region=_F, lang="fr", genre="hiphop",
         url="http://icecast.skyrock.net/s/natio_mp3_128k", wiki="fr:Skyrock"),
    dict(id="fr-cherie", name="Chérie FM", city="Paris", region=_F, lang="fr", genre="pop",
         url="https://streaming.nrjaudio.fm/ouuku85n3nje", url2="https://cdnradio.streamakaci.com/cheriefm1.mp3", wiki="fr:Chérie FM"),
    dict(id="fr-nostalgie", name="Nostalgie", city="Paris", region=_F, lang="fr", genre="retro",
         url="https://streaming.nrjaudio.fm/ouwgwqsk6j4d", wiki="fr:Nostalgie (France)"),
    dict(id="fr-rireetchansons", name="Rire & Chansons", city="Paris", region=_F, lang="fr", genre="variete",
         url="https://streaming.nrjaudio.fm/ou8o8xgk7oiu", wiki="fr:Rire et Chansons"),
    dict(id="fr-funradio", name="Fun Radio", city="Paris", region=_F, lang="fr", genre="electro",
         url="http://icecast.funradio.fr/fun-1-44-128", wiki="fr:Fun Radio"),
    dict(id="fr-rtl", name="RTL", city="Paris", region=_F, lang="fr", genre="talk",
         url="https://icecast.rtl.fr/rtl-1-44-128", wiki="fr:RTL"),
    dict(id="fr-rtl2", name="RTL2", city="Paris", region=_F, lang="fr", genre="rock",
         url="http://icecast.rtl2.fr/rtl2-1-44-128", wiki="fr:RTL2"),
    dict(id="fr-europe1", name="Europe 1", city="Paris", region=_F, lang="fr", genre="talk",
         url="https://stream.europe1.fr/europe1.aac", wiki="fr:Europe 1"),
    dict(id="fr-europe2", name="Europe 2", city="Paris", region=_F, lang="fr", genre="pop",
         url="http://europe2.lmn.fm/europe2.mp3", wiki="fr:Europe 2"),
    dict(id="fr-rmc", name="RMC", city="Paris", region=_F, lang="fr", genre="sport",
         url="https://audio.bfmtv.com/rmcradio_128.mp3", wiki="fr:RMC"),
    dict(id="fr-rfm", name="RFM", city="Paris", region=_F, lang="fr", genre="pop",
         url="http://stream.rfm.fr/rfm.mp3", wiki="fr:RFM"),
    dict(id="fr-nova", name="Radio Nova", city="Paris", region=_F, lang="fr", genre="alternatif",
         url=_IM.format("novazz", "novazz-128.mp3"), wiki="fr:Radio Nova"),
    dict(id="fr-ouifm", name="OÜI FM", city="Paris", region=_F, lang="fr", genre="rock",
         url=_IM.format("ouifm", "ouifm-high.mp3"), wiki="fr:Oüi FM"),
    dict(id="fr-tsfjazz", name="TSF Jazz", city="Paris", region=_F, lang="fr", genre="jazz",
         url=_IM.format("tsfjazz", "tsfjazz-high.mp3"), wiki="fr:TSF Jazz"),
    dict(id="fr-jazzradio", name="Jazz Radio", city="Lyon", region=_F, lang="fr", genre="jazz",
         url=_IM.format("jazzradio", "jazzradio-high.mp3"), wiki="fr:Jazz Radio"),
    dict(id="fr-classique", name="Radio Classique", city="Paris", region=_F, lang="fr", genre="classique",
         url="https://str0.creacast.com/classique1", wiki="fr:Radio Classique"),
    dict(id="fr-fg", name="Radio FG", city="Paris", region=_F, lang="fr", genre="electro",
         url="http://radiofg.impek.com/fg", wiki="fr:Radio FG"),
    dict(id="fr-latina", name="Latina", city="Paris", region=_F, lang="fr", genre="world",
         url=_IM.format("start-latina", "start-latina-high.mp3"), wiki="fr:Latina (radio)"),
    dict(id="fr-voltage", name="Voltage", city="Paris", region=_F, lang="fr", genre="hits",
         url=_IM.format("start-voltage", "start-voltage-high.mp3"), wiki="fr:Voltage (radio)"),
    dict(id="fr-mradio", name="M Radio", city="Lyon", region=_F, lang="fr", genre="variete",
         url=_IM.format("mfm", "mfm-128.mp3"), wiki="fr:M Radio"),
    dict(id="fr-meuh", name="Radio Meuh", city="La Clusaz", region=_F, lang="fr", genre="chill",
         url=_IM.format("radiomeuh", "radiomeuh-128.mp3"), wiki="fr:Radio Meuh"),
    dict(id="fr-sudradio", name="Sud Radio", city="Paris", region=_F, lang="fr", genre="talk",
         url="https://ice.creacast.com/sudradio", wiki="fr:Sud Radio (France)"),
    dict(id="fr-bfm", name="BFM Business", city="Paris", region=_F, lang="fr", genre="talk",
         url="https://audio.bfmtv.com/bfmbusiness_128.mp3", wiki="fr:BFM Business"),
    dict(id="fr-rfi", name="RFI Monde", city="Paris", region=_F, lang="fr", genre="talk",
         url="http://live02.rfi.fr/rfimonde-64.mp3", wiki="fr:Radio France internationale"),
    # ── États-Unis
    dict(id="us-z100", name="Z100", city="New York", region=_U, lang="en", freq="100,3 FM", genre="hits",
         url="https://stream.revma.ihrhls.com/zc1469", wiki="en:WHTZ"),
    dict(id="us-hot97", name="HOT 97", city="New York", region=_U, lang="en", freq="97,1 FM", genre="hiphop", stw="WQHTFM", wiki="en:WQHT"),
    dict(id="us-power1051", name="Power 105.1", city="New York", region=_U, lang="en", freq="105,1 FM", genre="hiphop",
         url="https://stream.revma.ihrhls.com/zc1481", wiki="en:WWPR-FM"),
    dict(id="us-kiis", name="KIIS FM 102.7", city="Los Angeles", region=_U, lang="en", freq="102,7 FM", genre="hits",
         url="https://stream.revma.ihrhls.com/zc185", wiki="en:KIIS-FM"),
    dict(id="us-kroq", name="KROQ 106.7", city="Los Angeles", region=_U, lang="en", freq="106,7 FM", genre="alternatif",
         url="http://live.amperwave.net/direct/audacy-kroqfmaac-imc", wiki="en:KROQ-FM"),
    dict(id="us-wnyc", name="WNYC 93.9", city="New York", region=_U, lang="en", freq="93,9 FM", genre="talk",
         url="http://fm939.wnyc.org/wnycfm.aac", wiki="en:WNYC-FM"),
    dict(id="us-wqxr", name="WQXR 105.9", city="New York", region=_U, lang="en", freq="105,9 FM", genre="classique",
         url="https://stream.wqxr.org/wqxr-web", wiki="en:WQXR-FM"),
    dict(id="us-npr", name="NPR News", city="Washington", region=_U, lang="en", genre="talk",
         url="http://npr-ice.streamguys1.com/live.mp3", wiki="en:NPR"),
    dict(id="us-kexp", name="KEXP 90.3", city="Seattle", region=_U, lang="en", freq="90,3 FM", genre="alternatif",
         url="http://live-mp3-128.kexp.org/kexp128.mp3", wiki="en:KEXP-FM"),
    dict(id="us-kcrw", name="KCRW Eclectic24", city="Santa Monica", region=_U, lang="en", genre="alternatif",
         url="https://streams.kcrw.com/e24_mp3", wiki="en:KCRW"),
    dict(id="us-wfmu", name="WFMU 91.1", city="New Jersey", region=_U, lang="en", freq="91,1 FM", genre="alternatif",
         url="http://stream2.wfmu.org/freeform-128k", wiki="en:WFMU"),
    dict(id="us-jazz24", name="Jazz24", city="Seattle", region=_U, lang="en", genre="jazz",
         url="https://knkx-live-a.edge.audiocdn.com/6285_256k", wiki="en:KNKX"),
    dict(id="us-wbgo", name="WBGO Jazz 88.3", city="Newark", region=_U, lang="en", freq="88,3 FM", genre="jazz",
         url="https://ais-sa8.cdnstream1.com/3629_128.mp3", wiki="en:WBGO"),
    dict(id="us-wwoz", name="WWOZ 90.7", city="La Nouvelle-Orléans", region=_U, lang="en", freq="90,7 FM", genre="jazz",
         url="http://wwoz-sc.streamguys.com/wwoz-hi.mp3", wiki="en:WWOZ"),
    dict(id="us-kusc", name="KUSC Classical", city="Los Angeles", region=_U, lang="en", freq="91,5 FM", genre="classique",
         rb="KUSC 91.5", wiki="en:KUSC (FM)"),
    dict(id="us-wbez", name="WBEZ 91.5", city="Chicago", region=_U, lang="en", freq="91,5 FM", genre="talk",
         url="http://stream.wbez.org/wbez128.mp3", wiki="en:WBEZ"),
    dict(id="us-kqed", name="KQED 88.5", city="San Francisco", region=_U, lang="en", freq="88,5 FM", genre="talk",
         url="https://hls.kqed.org/hls/kqed_app/playlist.m3u8", hls=True, wiki="en:KQED (FM)"),
    dict(id="us-kutx", name="KUTX 98.9", city="Austin", region=_U, lang="en", freq="98,9 FM", genre="alternatif",
         url="https://streams.kut.org/4428_192.mp3", wiki="en:KUTX"),
    dict(id="us-wxpn", name="WXPN 88.5", city="Philadelphie", region=_U, lang="en", freq="88,5 FM", genre="alternatif",
         url="https://wxpnhi.xpn.org/xpnhi", wiki="en:WXPN"),
    dict(id="us-radio-paradise", name="Radio Paradise", city="Californie", region=_U, lang="en", genre="rock",
         url="http://stream-uk1.radioparadise.com/aac-320", wiki="en:Radio Paradise"),
    dict(id="us-groove-salad", name="SomaFM Groove Salad", city="San Francisco", region=_U, lang="en", genre="chill",
         url="https://ice6.somafm.com/groovesalad-128-mp3", wiki="en:SomaFM"),
    dict(id="us-drone-zone", name="SomaFM Drone Zone", city="San Francisco", region=_U, lang="en", genre="chill",
         url="https://ice6.somafm.com/dronezone-128-mp3", wiki="en:SomaFM"),
    dict(id="us-indie-pop", name="SomaFM Indie Pop Rocks!", city="San Francisco", region=_U, lang="en", genre="alternatif",
         url="https://ice5.somafm.com/indiepop-128-aac", wiki="en:SomaFM"),
    dict(id="us-secret-agent", name="SomaFM Secret Agent", city="San Francisco", region=_U, lang="en", genre="chill",
         url="https://ice2.somafm.com/secretagent-128-mp3", wiki="en:SomaFM"),
    dict(id="us-classic-rock", name="Classic Rock Florida", city="Floride", region=_U, lang="en", genre="rock",
         url="https://streaming.live365.com/a06375"),
]
_FEATURED = {"fm93", "rythme-qc", "energie-qc", "rouge-qc", "radiox-qc", "m105", "ckoi", "985", "rythme-mtl", "energie-mtl", "rouge-mtl", "chom", "virgin-mtl", "beat-925", "cjad",
             "tsn690", "ici-premiere-mtl", "ici-musique-mtl", "cbc-one-mtl", "fr-nrj", "fr-skyrock", "fr-cherie",
             "fr-fip", "fr-inter", "fr-rtl", "fr-nostalgie", "chum-1045", "cbc-music", "us-z100", "us-kexp",
             "us-kiis", "us-groove-salad"}

_CURATED_WIKI = {c["id"]: c.get("wiki", "") for c in CURATED}
_lock = threading.RLock()
_state: dict = {"stations": [], "all": [], "built": 0.0, "checked": 0.0, "building": False}
_now_cache: dict = {}
_art_cache: dict = {}
_logo_fail: dict = {}
_logo_queue: list = []
_logo_evt = threading.Event()
_wiki_lock = threading.Lock()
_wiki_last = [0.0]
_icy_sem = threading.BoundedSemaphore(6)
_cur_user = [lambda: None]


# ── utilitaires ─────────────────────────────────────────────────────────────────
def _norm(s) -> str:
    s = unicodedata.normalize("NFKD", str(s or "")).casefold()
    s = "".join(ch for ch in s if not unicodedata.combining(ch))
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


def _log(msg: str) -> None:
    print("[radio] " + ascii(msg)[1:-1][:300], flush=True)   # console Windows cp1252 : ASCII seulement


_TAG_GENRE = [
    ("metal", ("metal", "metalcore", "hardcore")), ("classique", ("classical", "classique", "opera", "baroque", "symphon")),
    ("jazz", ("jazz", "blues", "swing", "soul", "funk")), ("country", ("country", "bluegrass", "americana")),
    ("hiphop", ("hip hop", "hiphop", "rap", "r b", "rnb", "urban")),
    ("electro", ("electro", "dance", "house", "techno", "edm", "trance", "club")),
    ("retro", ("oldies", "80s", "70s", "60s", "90s", "retro", "classic hits", "nostalgi", "gold")),
    ("chill", ("chill", "ambient", "lounge", "downtempo", "relax", "smooth")),
    ("alternatif", ("alternative", "indie", "college", "community", "university", "eclectic", "freeform")),
    ("talk", ("news", "talk", "information", "public radio", "npr", "actualit", "culture", "info")),
    ("sport", ("sport",)), ("rock", ("rock", "punk")),
    ("variete", ("chanson", "francophone", "french", "variety", "variete")),
    ("world", ("latin", "world", "reggae", "africa", "arab", "salsa", "caribbean")),
    ("pop", ("adult contemporary", "soft", "pop")), ("hits", ("top 40", "hits", "chr", "contemporary", "top")),
]


def _genres_from_tags(tags: str, name: str = "") -> list:
    t = " " + _norm(tags) + " " + _norm(name) + " "
    out = [gid for gid, words in _TAG_GENRE if any(f" {_norm(w)}" in t for w in words)]
    return out[:3] or ["variete"]


def _conn():
    os.makedirs(DIR, exist_ok=True)
    c = sqlite3.connect(DB, timeout=10)
    c.execute("CREATE TABLE IF NOT EXISTS pins(user_id INTEGER, station_id TEXT, pos INTEGER, "
              "PRIMARY KEY(user_id, station_id))")
    return c


# ── construction de l'annuaire ───────────────────────────────────────────────────
def _rb(params: dict, limit: int = 20) -> list:
    try:
        p = {"hidebroken": "true", "order": "votes", "reverse": "true", "limit": limit}
        p.update(params)
        r = requests.get(RB, params=p, headers={"User-Agent": _UA}, timeout=20)
        return r.json() if r.status_code == 200 else []
    except Exception:
        return []


def _pick_rb(name: str, cc: str) -> dict | None:
    cands = [s for s in _rb({"name": name, "countrycode": cc}, 12) if s.get("url_resolved")]
    if not cands:
        return None
    n = _norm(name)
    cands.sort(key=lambda s: (_norm(s["name"]) == n, _norm(s["name"]).startswith(n),
                              int(s.get("lastcheckok") or 0), int(s.get("votes") or 0)), reverse=True)
    return cands[0]


def _lang_of(s: dict) -> str:
    lg = (s.get("language") or "").lower()
    if "french" in lg or "fran" in lg:
        return "fr"
    if "english" in lg:
        return "en"
    return {"FR": "fr", "US": "en"}.get(s.get("countrycode") or "", "")


def _station_from_rb(s: dict, region: str, cc: str) -> dict:
    genres = _genres_from_tags(s.get("tags") or "", s.get("name", ""))
    name = re.sub(r"\s{2,}", " ", s["name"]).strip()
    city = ""
    m = re.search(r",\s*([^,]+),\s*(QC|ON|BC|AB|MB|NS|NB|SK|NL|PE|[A-Z]{2})\b", name)
    if m:
        city = m.group(1).strip()
        name = name[:m.start()].strip() or name
    name = re.sub(r"\s*[\(\[][^)\]]*(kbps|mp3|aac|stream|\d+k)[^)\]]*[\)\]]", "", name, flags=re.I).strip()
    return {"id": "rb-" + s["stationuuid"][:12], "name": name[:60],
            "city": city or (s.get("state") or "").strip()[:30], "region": region, "country": cc,
            "lang": _lang_of(s), "genre": genres[0], "genres": genres, "freq": "",
            "stream": s["url_resolved"], "hls": bool(s.get("hls")), "codec": (s.get("codec") or "").upper(),
            "bitrate": int(s.get("bitrate") or 0), "homepage": s.get("homepage") or "",
            "favicon": s.get("favicon") or "", "stw": "", "wiki": "", "featured": False,
            "votes": int(s.get("votes") or 0), "curated": False}


def _curated_entries() -> list:
    out = []
    for cdef in CURATED:
        st = dict(cdef)
        cc = {"france": "FR", "usa": "US"}.get(st["region"], "CA")
        st.update(country=cc, genres=[st.get("genre", "variete")], homepage="", favicon="", bitrate=0,
                  codec="AAC" if st.get("stw") else ("MP3" if st.get("stwmp3") else ""), votes=10 ** 6,
                  featured=st["id"] in _FEATURED, hls=bool(st.get("hls")), curated=True)
        if st.get("stw"):
            st["stream"] = STW.format(st["stw"] + "AAC.aac")
        elif st.get("stwmp3"):
            st["stream"] = STW.format(st["stwmp3"] + ".mp3")
        elif st.get("url"):
            st["stream"] = st["url"]
        else:
            s = _pick_rb(st.get("rb") or st["name"], cc)
            if not s:
                _log(f"introuvable dans Radio Browser : {st['name']}")
                continue
            st.update(stream=s["url_resolved"], hls=bool(s.get("hls")), favicon=s.get("favicon") or "",
                      homepage=s.get("homepage") or "", codec=(s.get("codec") or "").upper(),
                      bitrate=int(s.get("bitrate") or 0))
        st.setdefault("freq", "")
        st.setdefault("city", "")
        st.setdefault("stw", "")
        st.setdefault("wiki", "")
        for k in ("url", "rb"):
            st.pop(k, None)
        out.append(st)
    return out


_STOP = {"radio", "fm", "am", "france", "montreal", "mtl", "quebec", "toronto", "canada", "officiel",
         "official", "live", "hd", "hq", "the", "la", "le", "les", "de", "du", "en", "direct", "web", "stream",
         "station", "network", "national", "mp3", "aac"}
# Radio-Canada / CBC : déjà dans la sélection (ICI Première, ICI Musique, CBC One, CBC Music…)
_DUP_CA = re.compile(r"radio ?canada|\bici (premiere|musique|radio)|\bcbc\b")


def _core(name: str) -> str:
    """Cœur d'un nom de radio (sans « radio », « FM », ville, fréquence…) pour repérer les doublons."""
    return " ".join(w for w in _norm(name).split() if w not in _STOP and not w.isdigit())


def _build() -> list:
    out = _curated_entries()
    cores = {_core(s["name"]) for s in out} - {""}
    seen_names = {_norm(s["name"]) for s in out}
    seen_urls = {s["stream"].split("?")[0].rstrip("/;").lower() for s in out}
    # + les plus écoutées de chaque pays (Radio Browser), sans doublon
    for cc, n in (("CA", 45), ("FR", 55), ("US", 60)):
        added = 0
        for s in _rb({"countrycode": cc}, n * 3):
            if added >= n:
                break
            url = s.get("url_resolved") or ""
            if not url or int(s.get("lastcheckok") or 0) != 1 or 0 < int(s.get("bitrate") or 0) < 40:
                continue
            nm = _norm(s["name"])
            key = url.split("?")[0].rstrip("/;").lower()
            if (not nm or "test" in nm.split() or key in seen_urls or nm in seen_names or _core(s["name"]) in cores
                    or (cc == "CA" and _DUP_CA.search(nm))
                    or any(len(x) > 4 and (nm.startswith(x + " ") or x.startswith(nm + " ")) for x in seen_names)):
                continue
            region = {"FR": "france", "US": "usa"}.get(cc, "canada")
            if cc == "CA":
                state, low = _norm(s.get("state")), _norm(s["name"])
                if re.search(r"\bmontreal\b|\bmtl\b", f"{state} {low}"):
                    region = "montreal"
                elif state.startswith(("qu", "qc")) or re.search(r"\bqc\b|quebec", low):
                    region = "quebec"
            seen_names.add(nm)
            seen_urls.add(key)
            out.append(_station_from_rb(s, region, cc))
            added += 1
    return out


def _check(url: str, hls: bool) -> bool:
    try:
        r = requests.get(url, headers={"User-Agent": _BUA}, stream=True, timeout=(6, 8), allow_redirects=True)
        ok = r.status_code == 200
        ct = (r.headers.get("content-type") or "").lower()
        if ok:
            if hls or "mpegurl" in ct or url.split("?")[0].endswith(".m3u8"):
                ok = b"#EXTM3U" in next(r.iter_content(2048), b"")
            else:
                ok = ("audio" in ct or "ogg" in ct or "octet-stream" in ct or "aac" in ct or "mpeg" in ct
                      or bool(r.headers.get("icy-name") or r.headers.get("icy-br")))
                if ok:
                    ok = len(next(r.iter_content(4096), b"")) > 0
        r.close()
        return ok
    except Exception:
        return False


def _validate(stations: list) -> list:
    def one(s):
        if _check(s["stream"], s.get("hls", False)):
            return s
        alt = s.get("url2")
        if alt and _check(alt, False):
            return dict(s, stream=alt)
        return None
    with cf.ThreadPoolExecutor(max_workers=16) as ex:
        res = list(ex.map(one, stations))
    good = [s for s in res if s]
    bad = [s["name"] for s, r in zip(stations, res) if not r and s.get("curated")]
    _log(f"{len(good)}/{len(stations)} flux verifies OK" + (f" ; en panne : {', '.join(bad)}" if bad else ""))
    return good


def _save() -> None:
    try:
        os.makedirs(DIR, exist_ok=True)
        tmp = STATE + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump({k: _state[k] for k in ("built", "checked", "stations", "all")}, f, ensure_ascii=False)
        os.replace(tmp, STATE)
    except Exception as exc:
        _log(f"sauvegarde : {exc}")


def _load() -> None:
    try:
        with open(STATE, encoding="utf-8") as f:
            d = json.load(f)
        with _lock:
            _state.update(stations=d.get("stations") or [], all=d.get("all") or [],
                          built=d.get("built") or 0, checked=d.get("checked") or 0)
    except Exception:
        pass


def refresh(force: bool = False) -> None:
    """(Re)construit l'annuaire et essaie les flux — en fond, un seul à la fois."""
    with _lock:
        if _state["building"]:
            return
        now = time.time()
        need_build = force or now - _state["built"] > REFRESH_S or not _state["all"]
        if not need_build and now - _state["checked"] < CHECK_S:
            return
        _state["building"] = True
    try:
        base = _build() if need_build else list(_state["all"])
        good = _validate(base)
        with _lock:
            if need_build and len(base) > 20:
                _state["all"] = base
                _state["built"] = time.time()
            if good:
                _state["stations"] = good
                _state["checked"] = time.time()
        _save()
        _queue_logos([s["id"] for s in good])
    except Exception as exc:
        _log(f"annuaire : {exc}")
    finally:
        _state["building"] = False


def start() -> None:
    """Au démarrage du serveur : annuaire en mémoire, vérifications et logos en fond."""
    _load()

    def _loop():
        time.sleep(20)
        while True:
            refresh()
            time.sleep(1800)
    threading.Thread(target=_loop, name="radio-directory", daemon=True).start()
    threading.Thread(target=_logo_worker, name="radio-logos", daemon=True).start()
    threading.Thread(target=_warm_accents, name="radio-accents", daemon=True).start()
    if _state["stations"]:
        _queue_logos([s["id"] for s in _state["stations"]])


def _stations() -> list:
    if not _state["stations"]:
        _load()
    if (not _state["stations"] or time.time() - _state["checked"] > CHECK_S) and not _state["building"]:
        threading.Thread(target=refresh, daemon=True).start()
    return _state["stations"]


def _by_id(sid: str) -> dict | None:
    return next((s for s in _stations() if s["id"] == sid), None)


# ── ce qui joue ──────────────────────────────────────────────────────────────────
_icy_hist: dict = {}              # sid → titres ICY observés [{artist, title, start, duration}], récent en tête
_hist_cache: dict = {}            # sid → (t, résultat) — « Déjà joué », 30 s
_accent_cache: dict = {}          # URL de pochette → "#rrggbb"
_logo_accents: dict = {}          # sid → "#rrggbb" (couleur du logo, persistée)
_ACCENTS = os.path.join(DIR, "accents.json")
_MUSIC_DB = os.path.join(ROOT, "cache", "music.db")


_np_mod = [None, False]
_np_lock = threading.Lock()


def _np_providers() -> dict:
    """Fournisseurs officiels de « ce qui joue » (radio_np.py) ; {} si le module manque.
    Chargé SOUS VERROU : sans lui, les appels simultanés (lot /api/radio/now?ids=) voyaient
    le module « en cours de chargement » et retombaient sur l'ICY vide."""
    if not _np_mod[1]:
        with _np_lock:
            if not _np_mod[1]:
                try:
                    import radio_np
                    _np_mod[0] = radio_np
                except Exception as exc:
                    _log(f"radio_np indisponible : {exc}")
                _np_mod[1] = True
    return getattr(_np_mod[0], "PROVIDERS", {}) or {}


_SMALL = {"a", "i", "de", "la", "le", "du", "un", "et", "ou", "en", "au", "of", "in", "on", "to", "my",
          "me", "it", "is", "be", "we", "by", "ft", "vs", "ma", "ta", "sa", "je", "tu", "il", "no", "so",
          "up", "do", "go", "oh", "an", "at", "or", "if", "as", "us", "y", "o", "e", "d", "l", "t", "s"}


def _soften(t: str) -> str:
    """« SOMEBODY THAT I USED TO KNOW » → « Somebody That I Used To Know » (les sigles courts,
    DJ, JD, LA, UK… restent en majuscules)."""
    if not t or not any(c.isalpha() for c in t) or t != t.upper():
        return t
    out = []
    for w in t.split(" "):
        core = w.strip("()[]{}.,!?'\"-&+:;/")
        if core.isalpha() and len(core) <= 2 and core.lower() not in _SMALL:
            out.append(w)
        else:
            lw = w.lower()
            i = next((k for k, ch in enumerate(lw) if ch.isalpha()), None)
            out.append(lw if i is None else lw[:i] + lw[i].upper() + lw[i + 1:])
    return " ".join(out)


def _triton(mount: str, n: int = 1) -> list:
    """Derniers titres d'un mount StreamTheWorld, le plus récent en tête :
    [{artist, title, program, start (s epoch), duration (s)}]."""
    r = requests.get("https://np.tritondigital.com/public/nowplaying",
                     params={"mountName": mount, "numberToFetch": max(1, min(20, n)), "eventType": "track"},
                     headers={"User-Agent": _BUA}, timeout=8)
    t = r.content.decode("utf-8", "replace")
    out = []
    for block in re.findall(r"<nowplaying-info\b.*?</nowplaying-info>", t, re.S):
        def prop(name, b=block):
            m = re.search(r'name="' + name + r'"[^>]*><!\[CDATA\[(.*?)\]\]>', b, re.S)
            return (m.group(1) if m else "").strip()
        try:
            start = int(prop("cue_time_start") or 0) / 1000.0
        except ValueError:
            start = 0.0
        try:
            dur = int(float(prop("cue_time_duration") or 0))
        except ValueError:
            dur = 0
        if dur > 3600:                                   # certains flux la donnent en millisecondes
            dur //= 1000
        prog = prop("program_title")
        if re.fullmatch(r"(?i)\s*(n/?a|none|null|-+|\.+)?\s*", prog):
            prog = ""                                    # « N/A » : pas d'émission annoncée
        out.append({"artist": prop("track_artist_name"), "title": prop("cue_title"),
                    "program": prog, "start": start, "duration": dur})
    return out


def _radiofrance(rf_id: int) -> dict:
    """API publique livemeta de Radio France : {now, program, program_art, history}.
    now/history = [{artist, title, artwork, start, duration}] (chansons seulement)."""
    d = requests.get(f"https://api.radiofrance.fr/livemeta/pull/{int(rf_id)}", headers={"User-Agent": _UA},
                     timeout=8).json()
    now = time.time()
    steps = list((d.get("steps") or {}).values())

    def song(s):
        artist = (s.get("authors") or s.get("performers") or ", ".join(s.get("highlightedArtists") or [])).strip()
        vis = s.get("visual") or ""
        st0, en = float(s.get("start") or 0), float(s.get("end") or 0)
        return {"artist": artist, "title": (s.get("title") or "").strip(), "artwork": vis if vis.startswith("http") else "",
                "start": st0, "duration": max(0, int(en - st0))}

    live = sorted((s for s in steps if s.get("start", 0) <= now < s.get("end", 0)), key=lambda s: s.get("depth") or 0)
    program = (live[0].get("title") or "").strip() if live else ""
    top = live[-1] if live else None
    cur = song(top) if top and top.get("embedType") == "song" else None
    pvis = (top or {}).get("visual") or ""
    hist = [song(s) for s in steps if s.get("embedType") == "song" and float(s.get("end") or 0) <= now + 1]
    hist.sort(key=lambda x: x["start"], reverse=True)
    return {"now": cur, "program": program, "program_art": pvis if pvis.startswith("http") else "", "history": hist}


def _icy(url: str) -> str:
    with _icy_sem:
        r = requests.get(url, headers={"User-Agent": _BUA, "Icy-MetaData": "1"}, stream=True,
                         timeout=(5, 8), allow_redirects=True)
        try:
            mi = int(r.headers.get("icy-metaint") or 0)
            if not mi or mi > 65536:
                return ""
            last = ""
            for _ in range(3):
                if len(r.raw.read(mi)) < mi:
                    break
                ln = r.raw.read(1)
                if not ln:
                    break
                if not ln[0]:
                    continue                          # pas de métadonnées dans ce bloc
                raw = r.raw.read(ln[0] * 16)
                try:
                    meta = raw.decode("utf-8")
                except UnicodeDecodeError:
                    meta = raw.decode("latin-1", "replace")
                m = re.search(r"StreamTitle='(.*?)';", meta, re.S)
                t = (m.group(1) if m else "").strip()
                if t and not re.search(r"adw_ad=['\"]?true", meta):
                    return t
                last = last or t
            return last
        finally:
            r.close()


def _parse_icy(text: str) -> tuple:
    """« Artiste - Titre » (+ format iHeart : title="…",artist="…",amgArtworkURL="…")."""
    t = re.sub(r"\s+", " ", text or "").strip()
    art = ""
    m = re.search(r'amgArtworkURL="([^"]+)"', t)
    if m and m.group(1).startswith("http"):
        art = m.group(1)
    mt = re.search(r'(?:^|[\s,])title="([^"]*)"', t)          # iHeart : title="…",artist="…",url="…"
    if mt:
        ma = re.search(r'(?:^|[\s,])artist="([^"]*)"', t)
        return (ma.group(1).strip() if ma else ""), mt.group(1).strip(), art
    m = re.search(r'text="([^"]*)"', t)
    if m:
        head = t[:m.start()]
        artist = head.split(" - ", 1)[0].strip() if " - " in head else ""
        return artist, m.group(1).strip(), art
    if " - " in t:
        a, b = t.split(" - ", 1)
        return a.strip(), b.strip(), art
    return "", t, art


_JUNK = re.compile(r"(?i)\b(adbreak|advert|commercial|spot ?pub|station ?id|end of break|identifier|"
                   r"now playing info|unknown|sans titre|untitled|jingle|liner|promo|music beds)\b")


def _clean(artist: str, title: str, station: str) -> tuple:
    artist = re.sub(r"\s*§\d+\s*$", "", artist or "").strip(" -–")
    title = re.sub(r"\s*§\d+\s*$", "", title or "").strip(" -–")
    title = re.sub(r"\s*\*VF\s*$", "", title)
    for v in (artist, title):
        if v and (_JUNK.search(v) or re.fullmatch(r"[\W\d_]+", v) or re.match(r"\d{4}-\d{1,2}-\d{1,2}", v)):
            return "", ""
    nt, ns, na = _norm(title), _norm(station), _norm(artist)
    if not nt or nt == ns or (not artist and nt in ns):
        return "", ""
    if na and (na == ns or (len(na) > 3 and (ns.startswith(na) or na.startswith(ns)))):
        return "", ""                            # « EUROPE 2 - POP RADIO » : l'habillage, pas un titre
    st_tok = set(ns.split())
    if len(st_tok) >= 2 and st_tok <= set((na + " " + nt).split()):
        return "", ""                            # « Montage 96.9 CKOI » : habillage de la station
    return artist, title


def _artwork(artist: str, title: str) -> str:
    if not artist or not title:
        return ""
    key = _norm(artist) + "|" + _norm(title)
    hit = _art_cache.get(key)
    if hit and time.time() - hit[1] < 7 * 86400:
        return hit[0]
    art = ""
    try:
        clean_title = re.sub(r"[(\[].*", "", title).strip() or title
        first_artist = re.split(r"\s*(?:,|&| feat\.? | ft\.? | x | et )\s*", artist, maxsplit=1, flags=re.I)[0]
        q = f'artist:"{first_artist}" track:"{clean_title}"'
        r = requests.get("https://api.deezer.com/search", params={"q": q, "limit": 1}, timeout=6)
        d = r.json().get("data") or []
        if not d:
            r = requests.get("https://api.deezer.com/search", params={"q": f"{first_artist} {clean_title}", "limit": 1},
                             timeout=6)
            d = r.json().get("data") or []
        if d:
            art = (d[0].get("album") or {}).get("cover_big") or ""
    except Exception:
        art = ""
    if len(_art_cache) > 3000:
        _art_cache.clear()
    _art_cache[key] = (art, time.time())
    return art


# Couleur d'ambiance (plein écran) : la teinte DOMINANTE et vive d'une image, ramenée à une
# clarté lisible sur fond sombre. Calculée côté serveur (pas de souci de CORS côté clients).
def _accent_bytes(data: bytes) -> str:
    import colorsys
    from PIL import Image
    img = Image.open(io.BytesIO(data))
    img.load()
    img = img.convert("RGB")
    img.thumbnail((64, 64))
    q = img.quantize(colors=8)
    pal = q.getpalette() or []
    best, score = None, -1.0
    for count, idx in sorted(q.getcolors() or [], reverse=True):
        r, g, b = pal[idx * 3: idx * 3 + 3]
        h, l, s = colorsys.rgb_to_hls(r / 255, g / 255, b / 255)
        if l < 0.1 or l > 0.93:
            continue                             # le noir et le blanc de fond ne sont pas une couleur
        sc = count * (0.25 + s) * (1.0 - abs(l - 0.5))
        if sc > score:
            best, score = (h, l, s), sc
    if not best:
        return ""
    h, l, s = best
    l = min(max(l, 0.42), 0.6)
    if s > 0.12:
        s = max(s, 0.45)
    r, g, b = colorsys.hls_to_rgb(h, l, s)
    return "#%02x%02x%02x" % (int(r * 255), int(g * 255), int(b * 255))


def _accent_url(url: str) -> str:
    if not url:
        return ""
    hit = _accent_cache.get(url)
    if hit is not None:
        return hit
    acc = ""
    try:
        r = requests.get(url, headers={"User-Agent": _BUA}, timeout=6)
        if r.status_code == 200 and len(r.content) < 5 * 1024 * 1024:
            acc = _accent_bytes(r.content)
    except Exception:
        acc = ""
    if len(_accent_cache) > 2000:
        _accent_cache.clear()
    _accent_cache[url] = acc
    return acc


def _logo_accent(sid: str) -> str:
    acc = _logo_accents.get(sid)
    if acc is not None:
        return acc
    fp = _logo_file(sid)
    if not os.path.exists(fp):
        return ""
    try:
        with open(fp, "rb") as f:
            acc = _accent_bytes(f.read())
    except Exception:
        acc = ""
    _logo_accents[sid] = acc
    return acc


def _save_accents() -> None:
    try:
        tmp = _ACCENTS + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(_logo_accents, f)
        os.replace(tmp, _ACCENTS)
    except Exception:
        pass


def _warm_accents() -> None:
    """Couleur de chaque logo déjà en cache (quelques ms chacun) — au démarrage, en fond."""
    try:
        with open(_ACCENTS, encoding="utf-8") as f:
            _logo_accents.update(json.load(f) or {})
    except Exception:
        pass
    changed = False
    for s in list(_state["stations"]):
        if s["id"] not in _logo_accents and os.path.exists(_logo_file(s["id"])):
            _logo_accent(s["id"])
            changed = True
    if changed:
        _save_accents()


def _radio_title_key(title):
    # Les mix, versions live et versions radio restent distincts. Un remaster ou
    # un crédit d'invité peut figurer sur le fichier et manquer à l'antenne.
    text = re.sub(r"\s*[\[(]\s*(?:(?:feat\.?|ft\.?|featuring)\s+[^\])]+|"
                  r"(?:\d{4}\s+)?remaster(?:ed)?(?:\s+\d{4})?)[\])]\s*$", "", str(title or ""), flags=re.I)
    normalized = unicodedata.normalize("NFKD", text).casefold()
    normalized = "".join(c for c in normalized if not unicodedata.combining(c))
    return re.sub(r"[^\w]+", " ", normalized).strip()


def _library_editions(artist: str, title: str) -> list[dict]:
    """Find the aired recording among indexed music, in a bounded, read-only query."""
    if not artist or not title or not os.path.exists(_MUSIC_DB):
        return []
    from music import _merge_key
    from music_catalog import artist_names

    names = artist_names(artist)
    key = _radio_title_key(title)
    if not key or not names:
        return []
    whole_artist = _merge_key(artist)
    lead_artist = _merge_key(names[0])
    try:
        with closing(sqlite3.connect("file:" + _MUSIC_DB.replace("\\", "/") + "?mode=ro", uri=True, timeout=3)) as conn:
            conn.row_factory = sqlite3.Row
            conn.create_function("radio_title_key", 1, _radio_title_key, deterministic=True)
            tracks = conn.execute(
                "SELECT id,title,artist,album,album_key,duration,has_cover,year FROM tracks "
                "WHERE (merge_key IN (?,?) OR id IN (SELECT track_id FROM track_artists WHERE artist_key IN (?,?))) "
                "AND radio_title_key(title)=? ORDER BY title=? COLLATE NOCASE DESC, "
                "merge_key=? DESC, has_cover DESC, album COLLATE NOCASE, id LIMIT 6",
                (whole_artist, lead_artist, whole_artist, lead_artist, key, title, whole_artist),
            ).fetchall()
            editions = {}
            for row in tracks:
                track = dict(row)
                editions.setdefault((track["id"], track["album_key"]), track)
                for appearance in conn.execute(
                    "SELECT album,album_key,year FROM track_albums WHERE track_id=? ORDER BY album LIMIT 6",
                    (track["id"],),
                ):
                    editions.setdefault((track["id"], appearance["album_key"]), {**track, **dict(appearance)})
            return list(editions.values())[:6]
    except sqlite3.Error:
        return []


def _library_match(artist: str, title: str) -> dict | None:
    editions = _library_editions(artist, title)
    return editions[0] if editions else None


def now_playing(sid: str, full: bool = False) -> dict:
    """Ce qui joue. full=True (la radio qu'on écoute) ajoute la couleur d'ambiance et le
    titre correspondant de la bibliothèque musique."""
    st = _by_id(sid)
    if not st:
        return {"ok": False, "id": sid, "error": "Radio inconnue"}
    hit = _now_cache.get(sid)
    if not (hit and time.time() - hit["at"] < 15):
        artist = title = art = program = source = ""
        started, duration = 0.0, 0
        prov = _np_providers().get(sid)
        npr = None
        if prov:
            try:
                npr = prov(st)
            except Exception:
                npr = None
        try:
            if npr is not None:
                artist, title = npr.get("artist") or "", npr.get("title") or ""
                art, program = npr.get("artwork") or "", npr.get("program") or ""
                if not title and npr.get("program_art"):
                    art = npr.get("program_art") or ""
                started, duration = float(npr.get("start") or 0), int(npr.get("duration") or 0)
                source = npr.get("source") or "officiel"
            elif st.get("rf"):
                d = _radiofrance(st["rf"])
                program = d["program"]
                cur = d["now"] or {}
                artist, title, art = cur.get("artist", ""), cur.get("title", ""), cur.get("artwork", "") or d["program_art"]
                started, duration = cur.get("start", 0.0), cur.get("duration", 0)
                source = "radiofrance"
            elif st.get("stw"):
                rows = _triton(st["stw"], 1)
                if rows:
                    artist, title, program = rows[0]["artist"], rows[0]["title"], rows[0]["program"]
                    started, duration = rows[0]["start"], rows[0]["duration"]
                    # Chanson « terminée » depuis longtemps = pause/publicité : pas de faux « en cours »
                    if duration and started and time.time() > started + duration + 90:
                        artist = title = ""
                source = "triton"
            elif not st.get("hls"):
                artist, title, art = _parse_icy(_icy(st["stream"]))
                source = "icy"
        except Exception:
            pass
        artist, title = _clean(artist, title, st["name"])
        artist, title = _soften(artist), _soften(title)
        if not title and not st.get("rf") and not (npr and npr.get("program_art")):
            art = ""
        if source == "icy" and title:
            h = _icy_hist.setdefault(sid, [])
            if not h or (h[0]["artist"], h[0]["title"]) != (artist, title):
                h.insert(0, {"artist": artist, "title": title, "start": time.time(), "duration": 0})
                del h[15:]
            started = h[0]["start"]
        if not title:
            started, duration = 0.0, 0
        text = f"{artist} - {title}" if artist and title else (title or program)
        hit = {"ok": True, "id": sid, "artist": artist, "title": title, "text": text, "program": program,
               "artwork": art or _artwork(artist, title), "source": source, "at": time.time(),
               "started_at": round(started, 1), "duration": int(duration or 0)}
        _now_cache[sid] = hit
        if len(_now_cache) > 500:
            for k in sorted(_now_cache, key=lambda k: _now_cache[k]["at"])[:250]:
                _now_cache.pop(k, None)
    if not full:
        return hit
    res = dict(hit)
    res["accent"] = _accent_url(res.get("artwork") or "") or _logo_accent(sid)
    res["library"] = _library_match(res.get("artist") or "", res.get("title") or "")
    return res


def history(sid: str) -> dict:
    """« Déjà joué » : les derniers titres de la radio (hors titre en cours), récent en tête."""
    st = _by_id(sid)
    if not st:
        return {"ok": False, "id": sid, "error": "Radio inconnue"}
    hit = _hist_cache.get(sid)
    if hit and time.time() - hit[0] < 30:
        return hit[1]
    rows: list = []
    prov = _np_providers().get(sid)
    npr = None
    if prov:
        try:
            npr = prov(st)
        except Exception:
            npr = None
    try:
        if npr is not None:
            rows = list(npr.get("history") or [])
        elif st.get("stw"):
            rows = _triton(st["stw"], 14)[1:]
        elif st.get("rf"):
            rows = _radiofrance(st["rf"])["history"]
        elif not st.get("hls"):
            rows = list(_icy_hist.get(sid, []))[1:]
    except Exception:
        rows = []
    items, seen = [], set()
    for r in rows:
        artist, title = _clean(r.get("artist", ""), r.get("title", ""), st["name"])
        artist, title = _soften(artist), _soften(title)
        key = (_norm(artist), _norm(title))
        if not title or key in seen:
            continue
        seen.add(key)
        items.append({"artist": artist, "title": title, "artwork": r.get("artwork") or "",
                      "at": round(float(r.get("start") or 0), 1), "duration": int(r.get("duration") or 0)})
        if len(items) >= 12:
            break
    todo = [it for it in items if not it["artwork"]]
    if todo:
        with cf.ThreadPoolExecutor(max_workers=6) as ex:
            for it, art in zip(todo, ex.map(lambda x: _artwork(x["artist"], x["title"]), todo)):
                it["artwork"] = art
    for it in items:
        editions = _library_editions(it["artist"], it["title"])
        it["library"] = editions[0] if editions else None
        it["library_editions"] = editions
    res = {"ok": True, "id": sid, "items": items, "at": time.time()}
    _hist_cache[sid] = (time.time(), res)
    if len(_hist_cache) > 300:
        _hist_cache.clear()
    return res


# ── logos ────────────────────────────────────────────────────────────────────────
def _wiki_api(lang: str, params: dict) -> dict:
    """Appel API Wikipédia EN SÉRIE (≥ 1 s d'écart). Wikimedia limite le débit par
    User-Agent : un 429 porte Retry-After (~30 s), qu'on RESPECTE avant de réessayer."""
    last = ""
    for attempt in range(4):
        with _wiki_lock:
            wait = _WIKI_GAP - (time.time() - _wiki_last[0])
            if wait > 0:
                time.sleep(wait)
            try:
                host = f"{lang}.org" if "." in lang else f"{lang}.wikipedia.org"   # www.wikidata / commons.wikimedia
                r = requests.get(f"https://{host}/w/api.php",
                                 params=dict(params, format="json", formatversion="2"),
                                 headers={"User-Agent": _WIKI_UA, "Api-User-Agent": _WIKI_UA}, timeout=15)
            finally:
                _wiki_last[0] = time.time()
            if r.status_code == 429:
                try:
                    pause = min(90, max(5, int(r.headers.get("retry-after") or 30)))
                except ValueError:
                    pause = 30
                last = f"429 (pause {pause} s)"
                time.sleep(pause)            # sous le verrou : personne ne relance entre-temps
                continue
        try:
            return r.json()
        except Exception as exc:
            last = f"{r.status_code} {exc}"
            time.sleep(3 + attempt * 5)
    raise RuntimeError(f"wikipedia {lang} : {last}")


_INFOBOX_LOGO = re.compile(r"\|\s*(?:logo|logo_image|image|logo image)\s*=\s*(?:\[\[\s*(?:File|Fichier|Image)\s*:\s*)?"
                           r"([^\]\|\n{}=]+?\.(?:svg|png|jpe?g|gif|webp))", re.I)


def _wiki_logo(spec: str) -> str:
    """URL d'une vignette du LOGO de la station (infobox), sinon image de page si c'est un logo."""
    lang, _, title = spec.partition(":")
    d = _wiki_api(lang, {"action": "query", "prop": "revisions|pageimages|pageprops", "rvprop": "content",
                         "rvslots": "main", "rvsection": "0", "piprop": "thumbnail|name", "pithumbsize": "500",
                         "pilicense": "any", "ppprop": "wikibase_item", "titles": title, "redirects": "1"})
    pages = (d.get("query") or {}).get("pages") or []
    if not pages:
        return ""
    page = pages[0]
    try:
        wt = page["revisions"][0]["slots"]["main"]["content"]
    except Exception:
        wt = ""
    m = _INFOBOX_LOGO.search(wt or "")
    if m:
        u = _file_thumb(lang, m.group(1).strip())
        if u:
            return u
    # Infobox sans logo écrit (les infobox françaises le lisent souvent dans Wikidata) :
    # propriété P154 « logo » de l'élément Wikidata, fichier hébergé sur Commons.
    qid = (page.get("pageprops") or {}).get("wikibase_item")
    if qid:
        try:
            dd = _wiki_api("www.wikidata", {"action": "wbgetclaims", "entity": qid, "property": "P154"})
            for cl in (dd.get("claims") or {}).get("P154") or []:
                fname = ((cl.get("mainsnak") or {}).get("datavalue") or {}).get("value")
                if isinstance(fname, str) and fname:
                    u = _file_thumb("commons.wikimedia", fname)
                    if u:
                        return u
        except Exception:
            pass
    th = (page.get("thumbnail") or {}).get("source") or ""
    pim = page.get("pageimage") or ""
    nm = pim.lower()
    if th and ("logo" in nm or nm.endswith(".svg")):
        return _file_thumb(lang, pim) or th
    return ""


def _file_thumb(site: str, fname: str) -> str:
    """URL d'une VIGNETTE d'un fichier (wiki local ou Commons ; SVG → PNG). Tailles « standard »
    (330 puis 250 px) : pour une petite image, Wikimedia renverrait sinon l'ORIGINAL, que
    upload.wikimedia.org limite bien plus sévèrement (429 en série)."""
    original = ""
    for width in ("330", "250", "120"):
        d2 = _wiki_api(site, {"action": "query", "titles": "File:" + fname, "prop": "imageinfo",
                              "iiprop": "url", "iiurlwidth": width})
        for p in (d2.get("query") or {}).get("pages") or []:
            ii = p.get("imageinfo") or []
            if ii:
                url, thumb = ii[0].get("url") or "", ii[0].get("thumburl") or ""
                original = original or url
                if thumb and thumb.split("?")[0] != url.split("?")[0]:
                    return thumb
    return original


def _tile(data: bytes, min_side: int = 48) -> bytes | None:
    """Logo → tuile carrée LOGO_SIZE (fond blanc, ou sombre si le logo est clair ; image opaque
    complétée par sa couleur de bord). None si l'image est trop petite ou illisible."""
    from PIL import Image, ImageStat
    img = Image.open(io.BytesIO(data))
    try:
        img.seek(0)
    except Exception:
        pass
    img.load()
    img = img.convert("RGBA")
    if max(img.size) < min_side:
        return None
    alpha = img.getchannel("A")
    bbox = alpha.point(lambda a: 255 if a > 10 else 0).getbbox()
    if not bbox:
        return None
    img = img.crop(bbox)
    alpha = img.getchannel("A")
    total = img.width * img.height
    transparent = sum(alpha.histogram()[:16]) / max(1, total)
    size = LOGO_SIZE
    if transparent > 0.04:
        mask = alpha.point(lambda a: 255 if a > 128 else 0)
        st = ImageStat.Stat(img.convert("L"), mask)
        lum = (st.mean[0] / 255.0) if st.count and st.count[0] else 0.0
        bg = (20, 21, 26, 255) if lum > 0.72 else (255, 255, 255, 255)
        pad = 0.14
    else:
        px = img.getpixel((1, 1))
        bg = (px[0], px[1], px[2], 255)
        pad = 0.0 if abs(img.width - img.height) < 0.08 * max(img.width, img.height) else 0.05
    canvas = Image.new("RGBA", (size, size), bg)
    inner = max(8, int(size * (1 - 2 * pad)))
    k = min(inner / img.width, inner / img.height, 3.0)
    img = img.resize((max(1, int(img.width * k)), max(1, int(img.height * k))), Image.LANCZOS)
    canvas.alpha_composite(img, ((size - img.width) // 2, (size - img.height) // 2))
    out = io.BytesIO()
    canvas.convert("RGB").save(out, "PNG", optimize=True)
    return out.getvalue()


def _wiki_image(url: str):
    """Image Wikimedia EN SÉRIE ; un 429 (limite par User-Agent) → on attend Retry-After."""
    r = None
    for _ in range(3):
        with _wiki_lock:
            wait = _WIKI_IMG_GAP - (time.time() - _wiki_last[0])
            if wait > 0:
                time.sleep(wait)
            try:
                r = requests.get(url, headers={"User-Agent": _WIKI_UA}, timeout=15)
            finally:
                _wiki_last[0] = time.time()
            if r.status_code != 429:
                return r
            try:
                pause = min(120, max(10, int(r.headers.get("retry-after") or 60)))
            except ValueError:
                pause = 60
            time.sleep(pause)
    return r


def _logo_file(sid: str) -> str:
    return os.path.join(LOGOS, re.sub(r"[^a-z0-9_-]", "_", sid.lower()) + ".png")


def fetch_logo(st: dict) -> bool:
    """Télécharge et met en tuile le logo d'une station (appel BLOQUANT, réseau)."""
    fp = _logo_file(st["id"])
    if os.path.exists(fp):
        return True
    os.makedirs(LOGOS, exist_ok=True)
    srcs = []
    spec = _CURATED_WIKI.get(st["id"]) or st.get("wiki")     # la sélection fait foi (titres corrigés)
    if spec:
        try:
            u = _wiki_logo(spec)
            if u:
                srcs.append(u)
        except Exception as exc:
            _log(f"logo wiki {st['id']} : {exc}")
    if st.get("favicon"):
        srcs.append(st["favicon"])
    home = st.get("homepage") or ""
    if st.get("curated") and not st.get("favicon"):
        # Sélection sans logo Wikipédia joignable : l'icône connue de Radio Browser / du site
        try:
            rb = _pick_rb(st["name"], st.get("country") or "CA")
            if rb:
                if rb.get("favicon"):
                    srcs.append(rb["favicon"])
                home = home or rb.get("homepage") or ""
        except Exception:
            pass
    m = re.match(r"https?://([^/:?#]+)", home)
    if m:                                       # icône haute définition du site (sinon globe 16 px → refusé)
        srcs.append(f"https://www.google.com/s2/favicons?domain={m.group(1)}&sz=256")
    for u in srcs:
        try:
            if "wikimedia.org" in u:
                r = _wiki_image(u)
            else:
                r = requests.get(u, headers={"User-Agent": _BUA}, timeout=12)
            if r.status_code != 200 or not r.content or len(r.content) > 6 * 1024 * 1024:
                continue
            png = _tile(r.content, min_side=48 if "wiki" in u else 64)
            if not png:
                continue
            tmp = fp + ".tmp"
            with open(tmp, "wb") as f:
                f.write(png)
            os.replace(tmp, fp)
            _logo_accents.pop(st["id"], None)
            if _logo_accent(st["id"]):
                _save_accents()
            return True
        except Exception:
            continue
    _logo_fail[st["id"]] = time.time()
    return False


def _queue_logos(ids: list) -> None:
    with _lock:
        for sid in ids:
            if sid not in _logo_queue and not os.path.exists(_logo_file(sid)):
                _logo_queue.append(sid)
    _logo_evt.set()


def _logo_worker() -> None:
    """Récupère les logos manquants UN PAR UN (Montréal d'abord : l'annuaire est déjà trié)."""
    while True:
        _logo_evt.wait(3600)
        _logo_evt.clear()
        while True:
            with _lock:
                sid = _logo_queue.pop(0) if _logo_queue else None
            if not sid:
                break
            if time.time() - _logo_fail.get(sid, 0) < 12 * 3600:
                continue
            st = _by_id(sid)
            if st:
                try:
                    fetch_logo(st)
                except Exception:
                    pass


_LOGO_ALIAS = (("ici-premiere-", "ici-premiere-mtl"), ("ici-musique-", "ici-musique-mtl"),
               ("cbc-one-", "cbc-one-mtl"), ("cbc-music-", "cbc-music"))


def logo_path(sid: str) -> str | None:
    fp = _logo_file(sid)
    if os.path.exists(fp):
        return fp
    # Stations régionales d'un même réseau (ICI Première Estrie, CBC Music Pacifique…) :
    # même logo que la station de Montréal en attendant le leur.
    for pre, base in _LOGO_ALIAS:
        if sid.startswith(pre) and sid != base and os.path.exists(_logo_file(base)):
            if time.time() - _logo_fail.get(sid, 0) > 12 * 3600:
                _queue_logos([sid])
            return _logo_file(base)
    if time.time() - _logo_fail.get(sid, 0) > 12 * 3600:
        _queue_logos([sid])       # jamais de réseau dans la requête : le worker s'en charge
    return None


# ── épingles ─────────────────────────────────────────────────────────────────────
def get_pins(uid) -> list:
    c = _conn()
    try:
        return [r[0] for r in c.execute("SELECT station_id FROM pins WHERE user_id=? ORDER BY pos", (uid,))]
    finally:
        c.close()


def set_pins(uid, ids: list) -> list:
    ids = list(dict.fromkeys(str(x) for x in ids if isinstance(x, (str, int)) and str(x).strip()))[:MAX_PINS]
    c = _conn()
    try:
        c.execute("DELETE FROM pins WHERE user_id=?", (uid,))
        for i, sid in enumerate(ids):
            c.execute("INSERT INTO pins(user_id, station_id, pos) VALUES (?,?,?)", (uid, sid, i))
        c.commit()
    finally:
        c.close()
    return get_pins(uid)


def stream_headers(url: str) -> dict:
    """En-têtes pour LIRE un flux radio. StreamTheWorld (CKOI, 98.5, Rouge, Énergie, CJAD…)
    FERME la connexion après 32 Ko (~4 s) sans « Range: bytes=0- » (les navigateurs l'envoient,
    ExoPlayer et requests non). Leanstream (Q107, Boom, Z95.3) répond 403 à ce même Range :
    on ne l'envoie qu'à StreamTheWorld."""
    h = {"User-Agent": _BUA}
    if "streamtheworld.com" in (url or "").lower():
        h["Range"] = "bytes=0-"
    return h


# ── routes ───────────────────────────────────────────────────────────────────────
_CURATED_META = {c["id"]: c for c in CURATED}


def _public(s: dict) -> dict:
    # La sélection fait foi (nom, style…) : une correction dans CURATED s'applique au
    # redémarrage, sans attendre la reconstruction quotidienne de l'annuaire.
    c = _CURATED_META.get(s["id"])
    if c:
        s = dict(s, name=c["name"], city=c.get("city", s.get("city", "")), freq=c.get("freq", s.get("freq", "")),
                 lang=c.get("lang", s.get("lang", "")), genre=c.get("genre", s.get("genre", "")),
                 genres=[c.get("genre", s.get("genre", ""))])
    return {"id": s["id"], "name": s["name"], "city": s.get("city", ""), "region": s["region"],
            "country": s.get("country", ""), "lang": s.get("lang", ""), "genre": s.get("genre", ""),
            "genre_label": _GENRE_LABEL.get(s.get("genre", ""), ""), "genres": s.get("genres") or [],
            "freq": s.get("freq", ""), "logo": f"/api/radio/logo/{s['id']}", "stream": s["stream"],
            "hls": bool(s.get("hls")), "codec": s.get("codec", ""), "bitrate": s.get("bitrate", 0),
            "relay": f"/api/radio/relay/{s['id']}", "homepage": s.get("homepage", ""),
            "featured": bool(s.get("featured")), "curated": bool(s.get("curated")),
            "accent": _logo_accents.get(s["id"], ""),
            "has_now": bool(s.get("stw") or s.get("rf")) or not s.get("hls") or s["id"] in _np_providers()}


def _sorted_public() -> list:
    order = {r: i for i, (r, _) in enumerate(REGIONS)}
    return sorted((_public(s) for s in _stations()),
                  key=lambda s: (order.get(s["region"], 9), not s["featured"], not s["curated"], _norm(s["name"])))


def register_radio_routes(app, current_user=None, music_allowed=None):
    if current_user:
        _cur_user[0] = current_user

    def _uid():
        u = _cur_user[0]() or {}
        return u.get("id")

    @app.route("/api/radio/stations")
    def _radio_stations():
        pub = _sorted_public()
        counts: dict = {}
        gcounts: dict = {}
        for s in pub:
            counts[s["region"]] = counts.get(s["region"], 0) + 1
            for g in s["genres"]:
                gcounts[g] = gcounts.get(g, 0) + 1
        resp = jsonify({"ok": True, "building": bool(_state["building"] and not pub),
                        "regions": [{"id": r, "label": lab, "count": counts.get(r, 0)} for r, lab in REGIONS],
                        "genres": [{"id": g, "label": lab, "count": gcounts[g]} for g, lab in GENRES if gcounts.get(g)],
                        "stations": pub})
        resp.headers["Cache-Control"] = "private, max-age=300"
        return resp

    @app.route("/api/radio/now/<sid>")
    def _radio_now(sid):
        result = now_playing(sid, full=True)
        if music_allowed is not None and not music_allowed():
            result = {**result, "library": None}
        return jsonify(result)

    @app.route("/api/radio/history/<sid>")
    def _radio_history(sid):
        result = history(sid)
        if music_allowed is not None and not music_allowed() and "items" in result:
            result = {**result, "items": [{**item, "library": None, "library_editions": []} for item in result["items"]]}
        return jsonify(result)

    @app.route("/api/radio/now")
    def _radio_now_batch():
        ids = [x for x in (request.args.get("ids") or "").split(",") if x][:12]
        with cf.ThreadPoolExecutor(max_workers=4) as ex:
            res = list(ex.map(now_playing, ids))
        return jsonify({"ok": True, "items": {r["id"]: r for r in res}})

    @app.route("/api/radio/logo/<sid>")
    def _radio_logo(sid):
        from flask import send_file
        fp = logo_path(sid)
        if not fp:
            resp = jsonify({"ok": False, "error": "logo pas encore récupéré"})
            resp.status_code = 404
            resp.headers["Cache-Control"] = "no-store"
            return resp
        return send_file(fp, mimetype="image/png", max_age=7 * 86400, conditional=True)

    @app.route("/api/radio/relay/<sid>")
    def _radio_relay(sid):
        """Relais d'un flux http(s) direct (page servie en https, ou flux sans CORS) — liste
        blanche implicite : seulement les stations de l'annuaire."""
        st = _by_id(sid)
        if not st:
            return abort(404)
        if st.get("hls"):
            return abort(400)
        def open_up():
            try:
                up = requests.get(st["stream"], headers=stream_headers(st["stream"]), stream=True,
                                  timeout=(6, 30), allow_redirects=True)
            except Exception:
                return None
            if up.status_code not in (200, 206):
                up.close()
                return None
            return up

        r = open_up()
        if r is None:
            return abort(502)
        ct = r.headers.get("content-type") or "audio/mpeg"

        def gen():
            up = r
            recon: list = []
            try:
                while up is not None:
                    for chunk in up.iter_content(16 * 1024):
                        if chunk:
                            yield chunk
                    up.close()
                    # L'amont a coupé (serveur qui ferme au bout de N Ko, coupure réseau) :
                    # on se reconnecte sans que le lecteur s'en aperçoive — 6 fois / minute au plus.
                    now = time.time()
                    recon[:] = [t for t in recon if now - t < 60]
                    if len(recon) >= 6:
                        break
                    recon.append(now)
                    up = open_up()
            finally:
                if up is not None:
                    up.close()
        return Response(gen(), content_type=ct, headers={"Cache-Control": "no-store"})

    @app.route("/api/radio/pins", methods=["GET", "PUT", "POST"])
    def _radio_pins():
        uid = _uid()
        if not uid:
            return jsonify({"ok": False, "error": "Connexion requise"}), 401
        if request.method == "GET":
            return jsonify({"ok": True, "pins": get_pins(uid), "max": MAX_PINS})
        b = request.get_json(silent=True) or {}
        pins = b.get("pins")
        if not isinstance(pins, list):
            return jsonify({"ok": False, "error": "pins attendu (liste)"}), 400
        if len(pins) > MAX_PINS:
            return jsonify({"ok": False, "error": f"{MAX_PINS} radios au plus à l'accueil"}), 400
        return jsonify({"ok": True, "pins": set_pins(uid, pins), "max": MAX_PINS})

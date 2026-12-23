# Lecteur vidéo web v2 — inventaire, conception, bugs

3 octobre 2026. Demande : « il y a des bugs avec le lecteur quand films ou vidéo ou série,
fais-moi un lecteur perso bien mieux, complet, mais que web ». Périmètre : le SITE
(`static_next/`), pas l'APK. Le site en ligne (`static/`) n'est pas touché.

Fichiers :

| Fichier | Rôle |
|---|---|
| `static_next/js/player-engine.js` (neuf) | **Moteur** `window.CvEngine` : choix du mode (direct, HLS, progressif, URL de clip, TV en direct), timeline ABSOLUE, sauts, pistes, qualité, reprise sur erreur, secours en cascade, statistiques. Aucune interface. |
| `static_next/js/player.js` (réécrit) | **Interface** `Player` : chrome, panneaux, clavier, tactile, TV, sous-titres, épisodes, progression… Même API publique qu'avant. |
| `static_next/css/player.css` (réécrit) | Design v2, jetons uniquement (0 couleur en dur, 0 `!important`, 0 flou). |
| `static_next/index.html` | Balisage `#player-overlay` v2 + `<script player-engine.js>` (avant player.js). |
| `server.py` | + route `/api/music/video/hls/<id>` (clips illisibles tels quels → HLS), factorisation de `/api/hls`. |

Ancien lecteur conservé pour comparaison : `scratchpad/player_v1/`.

---

## 1. Cause principale des bugs (vérifiée)

Tout ce qui n'était pas « direct » (91 % des films, ~tous les .mkv) passait par
`/api/stream?t=…` : un **fMP4 transcodé en continu, non navigable** (`empty_moov`,
`Accept-Ranges: none`). Conséquences mesurées dans le code de l'ancien `player.js` :

- chaque saut hors tampon, changement de piste audio ou de qualité **relance ffmpeg** à `t`
  (`_loadStreamAt`) → écran noir 2 à 10 s, son coupé ;
- le `<video>` ignore la durée (Infinity) → bricolage `_realDuration`, `_startOffset`,
  `_calibrateStart` (le vrai départ arrive APRÈS le début de la lecture → saut visible de
  l'heure et des sous-titres), `_tsPreserved`, `_pendingTarget`, `_pendingSeekRequest` ;
- une **pause longue** ferme la connexion (waitress `channel_timeout`, ffmpeg tué) → au
  retour, flux mort : « Connexion lente… » puis Réessayer ;
- une **fin prématurée** du pipe (disque lent, ffmpeg tué) ressemble à une vraie fin →
  2 relances silencieuses puis erreur ;
- même un .mp4 direct repassait par le transcodage dès qu'on changeait de piste audio ;
- `/api/hls` (playlist VOD complète, segments SANS état, préchargés, cache disque, NVENC),
  déjà utilisé par l'APK, n'était jamais utilisé par le site.

## 2. Moteur v2 (`CvEngine`)

### 2.1 Modes

| Mode | Quand | URL | Saut / pause |
|---|---|---|---|
| `direct` | `/api/stream/check` dit `direct:true` (C2), piste audio par défaut, qualité d'origine | `/api/stream?path=…` (fichier brut, plages d'octets) | natifs |
| `hls` | tout le reste (mkv, HEVC, AC3/DTS, AV1, 10 bits, autre piste audio, palier de qualité) | `/api/hls?path=…&audio=…&quality=…&hevc=0` via **hls.js** (MSE) ; HLS natif si `canPlayType("application/vnd.apple.mpegurl")` et pas de MSE (iPhone) | natifs, **timeline absolue** |
| `progressive` | secours « compatible » (`compat=1`) ; option « 4K » (source 4K + navigateur HEVC ou AV1, `quality=original`) | `/api/stream?…&t=…` (fMP4 continu, logique de décalage C3 conservée) | rechargement à `t` (regroupé) |
| `live` | TV en direct | `/api/livetv/stream/<id>` (relais `?proxy=1` au 1er blocage), hls.js | — |
| `url` | clip (`directUrl`) | URL brute ; repli `/api/music/video/hls/<id>` si le navigateur ne la lit pas | natifs |

- `hevc=0` est **imposé** en HLS : hls.js 1.5.17 refuse le HEVC en MPEG-TS
  (« Unsupported HEVC in M2TS found ») ; le serveur sert donc du H.264 ≤ 1080p (HDR
  converti en SDR par son tone-mapping). La vraie 4K reste disponible en mode
  `progressive` (choix « 4K » dans Qualité, retenu dans `cv_player_4k`).
- Si le flux « 4K » arrive en moins de 2400 px de large (serveur sans encodeur AV1/HEVC,
  accès distant…), le moteur repasse **tout seul** en HLS 1080p à la même position
  (« 4K indisponible ici : retour en 1080p fluide ») et l'option est retirée pour la
  session (`cv_4k_ko`, sessionStorage). Constaté sur ce serveur : `av1_nvenc indisponible`
  et Edge sans HEVC → la 4K complète n'est pas atteignable depuis ce navigateur.
- Les segments mpegts portent des PTS absolus (`-output_ts_offset i*6`, vérifié : le
  segment 300 commence à 1800,000 s) → `video.currentTime` **est** la position dans le
  fichier, dès le 1er segment chargé (`startPosition`). Plus aucun décalage.
- `video.duration` = somme des `EXTINF` (durée exacte dès le manifeste) ; la durée de la
  sonde C2 s'affiche encore plus tôt.

### 2.2 Secours en cascade (jamais d'écran noir muet)

```
direct ──(erreur média, sonde C2 « ok »)──▶ hls ──(fatale après reprises)──▶ progressive compat ──▶ écran d'erreur
   │                                          │                                   │
   └─ sonde C2 missing/unreadable/forbidden ──┴── 404 / 502 / 403 du serveur ─────┴──▶ écran d'erreur (vraie cause)
```

- hls.js : erreurs réseau → `startLoad()` avec délai croissant (3 fois) ; erreurs média →
  `recoverMediaError()`, puis `swapAudioCodec()` + reprise ; manifeste 503 (« analyse en
  cours ») → 3 réessais espacés (politique `manifestLoadPolicy`) ; segment lent : premier
  octet attendu 35 s (un segment 4K se fabrique en 1 à 6 s, plus si NVENC est occupé).
- **Chien de garde** (1 s) : lecture demandée mais rien ne bouge (ni image, ni octet reçu)
  depuis 12 s en direct, 25 s en HLS, 18 s en progressif, 15 s en TV (45 s / 30 s au
  premier démarrage HLS / progressif) → relance du chargement à la position courante ;
  au 3e échec → mode suivant de la cascade.
- Réseau coupé (`offline`) → message « Connexion perdue » ; `online` → reprise auto.
- Serveur injoignable (requêtes refusées, relais cloudflared qui répond 502/503/504/52x à
  sa place) → carte « Serveur injoignable · la lecture reprendra toute seule » ; le moteur
  resonde `/api/stream/check` toutes les 5 s et relance la lecture À LA MÊME POSITION dès
  que le serveur répond (carte effacée d'elle-même). Mesuré : reprise 4,6 s après le retour.
- Avant chaque secours, la sonde C2 est relancée : fichier absent / disque illisible /
  accès refusé → écran d'erreur immédiat avec la vraie cause. Une erreur 5xx vue en route
  (playlist, flux) devient « Erreur de conversion sur le serveur (ffmpeg) · Code <vrai
  code> · conversion » si tout échoue (plus de « format non lisible » menteur).
- « Réessayer » rejoue la sonde C2 quand l'échec est survenu AVANT le moteur (disque,
  fichier absent), sinon relance le moteur à la dernière position.
- Sauts hors tampon regroupés (250 ms en HLS/direct, 400 ms en progressif) : une rafale
  de ±10 s = un seul chargement ; la barre et l'heure suivent la cible immédiatement.
- Changement de piste audio / qualité / mode : **image figée** (capture canvas de l'image
  courante) par-dessus la vidéo pendant le rechargement, même position, lecture ou pause
  conservée.

### 2.3 API du moteur (interne)

`CvEngine.create(video, hooks)` → `{ openLibrary(desc), openUrl(url, opts), openLive(url),
stop(), play(), pause(), toggle(), wantsPlay(), seek(t), time(), duration(), bufferedEnd(),
pendingTarget(), isBusy(), setAudio(i), setQuality(q), forceCompat(), retry(), info(),
stats(), mode, kind, hls, fatalInfo, hasMse(), canNativeHls(), setDuration(d) }` ;
`desc = { path, start, check, duration, audio, quality ('native'|'1080p'|'720p'|'480p'|'4k'),
compat, autoplay }`. Événements via `hooks` : `busy(on, {reason, target, slow})`,
`state(playing)`, `mode(info)`, `fatal({status, reason, mode})`, `ended()`, `codecs()`,
`seeked()`, `switching()`, `fallback({from, to, why})`, `retrying({target})`, `net(online)`,
`quality4kFailed()`, `liveReset()`, `liveTracks(found)`, `liveCues(data)`.

## 3. API publique `Player` (inchangée)

`const Player` (portée globale du script, pas `window.Player`) — appelants : app.js,
catalog.js, clips.js, music.js.

| Membre | Contrat |
|---|---|
| `open(filePath, title = "", startSec = 0, episodeCtx = null, liveUrl = null, directUrl = null)` | film/épisode/YouTube (`filePath`), chaîne (`liveUrl`), clip (`directUrl`). `episodeCtx = {seriesName, showKey, episodes[], currentIndex, isChannel?}`. **Propriété réinscriptible** : app.js l'enveloppe (`_wrapPlayerOpen`) ; les enchaînements internes appellent la fonction interne (pas l'enveloppe). |
| `close()` | sauvegarde UNE fois, coupe tout, rend le focus à l'élément d'origine. |
| `minimize()` / `expand()` | mini-lecteur flottant. |
| `playClips(items, index, name)` | file de clips `{id, title, artist, stream?}`, enchaînement auto. |
| `queueClips(items, next)` → bool | insère dans la file en cours (false = pas de file). |
| `clipQueueInfo()` → `{index, total, current}` \| null | |
| évènement `document` `cv:clip-start` `{id, title, artist, index, total}` | à chaque clip. |
| DOM | `#player-overlay` (classes `hidden`, `visible`, `minimized` lues par app.js, clips.js, tv-nav.js, catalog.js), `#player-video`, `#player-vol` (app.js y pose le volume des Paramètres), `.show-controls` (outil de captures). |
| Clés localStorage | `cv_player_vol`, `cv_player_speed`, `cv_player_time`, `cv_quality_max` (plafond), `cv_auto_subs3` (+2, +1 écrites), `cv_ser_aud_<show>`, `cv_ser_sub_<show>`, `cv_live_subs`, `cv_sub` (CvSubs), sessionStorage `cv_live_proxy` ; neuves : `cv_player_4k` (localStorage), `cv_4k_ko` (sessionStorage). |

## 4. Inventaire des fonctions (parité, toutes gardées)

- [x] Reprise de lecture (position fournie par l'appelant ; titre terminé → 0, C4)
- [x] Sauvegarde de progression toutes les 5 s en lecture, à la pause, au départ (`keepalive`), au changement d'épisode ; jamais de durée 0 ; garde de reprise ; `session_id` + `playing`
- [x] Règle « terminé » C4 (92 % ou début du générique) ; fin réelle enregistrée
- [x] Resynchro au retour sur l'onglet (un autre appareil a avancé)
- [x] Épisode suivant / précédent (spéciaux sautés), panneau Épisodes (saisons, progression par épisode, vu)
- [x] Carte « Épisode suivant » 10 s figée en pause/saut/survol/panneau, « Regarder le générique », scène post-générique (pas d'enchaînement), carte de fin sans décompte
- [x] Écran de fin (film / dernier épisode) + 3 suggestions
- [x] Passer l'intro / le récap / le générique (segments serveur, relances 12 s → 4,5 min, bouton qui se vide, rangé après 8 s, « Épisode suivant » quand la carte a été refusée)
- [x] Chapitres (menu avec vignettes, fentes sur la barre, nom du chapitre)
- [x] Sous-titres CvSubs v4 (rendu, 29 réglages, aperçu, délai G/H, auto `cv_auto_subs3` défaut « jamais », forcés, SDH, extraction progressive 202, IA à partir de la position)
- [x] Pistes audio (mémoire par série), qualité (paliers, plafond `cv_quality_max`), vitesse (mémorisée), minuterie (fin d'épisode, 15/30/60/120 min)
- [x] « Vous regardez » (10 s de pause)
- [x] Image dans l'image, plein écran (repli iPhone), mini-lecteur
- [x] Volume mémorisé (priorité aux Paramètres modifiés), temps restant/écoulé, « Fin à »
- [x] Aperçu au survol de la barre (`/api/frame`, arrondi 5 s, cache partagé avec la vignette de chargement)
- [x] TV en direct (relais `?proxy=1`, sous-titres du flux CUES_PARSED, pistes IA)
- [x] Chaînes Canal TV (programmes enchaînés, saut des illisibles ×3, pas de progression)
- [x] Clips en file, vidéos YouTube téléchargées
- [x] Raccourcis clavier, télécommande TV (flèches entre rangées et calques, Retour par couche), tactile (tap, double tap ±10 cumulables)
- [x] Erreur : vraie cause (C2), code discret, Réessayer, Mode compatible, Épisode suivant, Retour

**Nouveau** : moteur HLS (saut/pause natifs), cascade de secours, chien de garde, image
figée pendant les changements, panneau Réglages unique (Sous-titres · Audio · Qualité ·
Vitesse · Minuterie · Chapitres · Infos), « Infos de lecture » en direct (mode, définition
affichée/source, codecs, débit, tampon, images perdues), « Toujours là ? » (3 épisodes
enchaînés sans aucun geste → pause), Envoyer sur un appareil (hub `/api/devices`, si un
appareil est en ligne), Media Session (touches média du système, écran verrouillé),
musique et radio mises en pause à l'ouverture, raccourcis N / P sans Maj, I (infos),
sous-titres posés sur l'IMAGE réelle (format 2,39 compris).

## 5. Interface

- Calques : vidéo · image figée · dégradés · sous-titres · centre · en-tête · barre ·
  Passer · Épisode suivant · panneaux · chargement · erreur. **Aucun flou** au-dessus de la
  vidéo (§6.19) ; surfaces `--cv-surface-player`.
- Haut : Retour · surtitre (FILM / nom de série / EN DIRECT / CLIP) + titre + « S1 · É3 · Titre »
  · pastilles (4K, HDR, Compatible) · Appareils · PiP · Réduire.
- Centre : grand Lecture/Pause (souris : en pause ; tactile : toujours avec ±10 s).
- Bas : temps (écoulé / restant au clic, « Fin à »), barre épaisse au survol (tampon,
  chapitres, intro/récap teintés, point du générique, info-bulle heure + image + chapitre),
  rangée : Lecture · −10 · +10 · Volume │ Épisodes · Suivant · Sous-titres · Réglages ·
  Plein écran.
- Panneau Réglages : popover (ordinateur), feuille du bas (téléphone), panneau droit
  (tablette, TV) ; pages : Sous-titres et audio (2 colonnes), Apparence des sous-titres,
  Qualité, Vitesse, Minuterie, Chapitres, Infos de lecture, Lire sur…
- Masquage auto 3 s (4 s tactile/TV) ; jamais en pause, menu ouvert, souris sur la barre.

### Clavier (ignoré dans les champs, sans Ctrl/Alt/Cmd)

Espace / K lecture · ← → et J L ±10 s (Maj : 30 s) · ↑ ↓ volume ±5 % · M muet ·
F plein écran · C sous-titres · G / H synchro sous-titres · S panneau sous-titres ·
N / P épisode (ou clip) suivant / précédent · 0-9 = 0-90 % · < > vitesse · I infos ·
Échap : couche la plus haute, puis quitte. Touches média (lecture, pause, ±10, piste).

### Télécommande (html.tv)

OK = contrôles + focus Lecture ; flèches = navigation entre rangées (en-tête, centre,
barre, actions, Passer) et piégées dans un calque ouvert ; ←/→ sur la barre = ±10 s ;
contrôles masqués : ←/→ = ±10 s avec aperçu ; Retour = calque, puis masque, puis quitte.

## 6. Bugs de l'ancien lecteur et leur sort

Captures : `scratchpad/shots_lv2/` (banc `lv2_bench.py`, Edge, sans connexion).

| # | Bug de l'ancien lecteur (cause) | Sort | Vérifié |
|---|---|---|---|
| 1 | Saut hors tampon = écran noir 2 à 10 s : chaque saut relançait ffmpeg à `t` (`_loadStreamAt`, fMP4 continu non navigable) | **Supprimé par conception** : HLS VOD (saut natif, une seule playlist par lecture), direct = saut natif sur la même source | `hls_4_apres_saut` (saut à 60 %, 1 playlist, même blob), `direct_3_apres_saut` (même `src`) |
| 2 | Pause longue → flux mort au retour (connexion fermée, ffmpeg tué) → « Connexion lente… » puis Réessayer manuel | **Supprimé** : segments HLS sans état, fichier direct en plages d'octets ; le chien de garde relance seul si un flux cale | `direct_4_pause30s`, `hls` (reprise après 30 s de pause, sans rechargement) |
| 3 | Heure et sous-titres qui sautent juste après le départ (vrai début annoncé APRÈS la lecture : `_calibrateStart`, `_startOffset`) | **Supprimé** en HLS (PTS absolus : `currentTime` = position du fichier) ; décalage C3 conservé seulement pour le secours progressif | `hls_2_lecture`, `compat_1_lecture` |
| 4 | Durée inconnue (Infinity) au départ → barre et « Fin à » faux | **Corrigé** : durée de la sonde C2 avant la 1re image, puis somme des EXTINF | toutes les captures de départ |
| 5 | Changer de piste audio sur un .mp4 direct repassait par le transcodage continu (rechargement, noir) | **Corrigé** : HLS à la même position, image figée pendant la bascule, lecture/pause conservée (écart mesuré 0,5 à 0,7 s) | `direct_6_changement_piste`, `hls_8_piste_audio`, `hls_7_changement_qualite` |
| 6 | Aucun chien de garde : un flux qui calait laissait le rond tourner indéfiniment (bouton Réessayer à la main après 8 s) ; serveur coupé = erreur définitive | **Corrigé** : relance automatique à la position courante (segment pendu → reprise seule en 27,7 s), puis mode suivant de la cascade, puis vraie erreur ; serveur injoignable → reprise seule dès son retour | `stall_1_blocage`, `stall_2_reprise`, `net_3_serveur_injoignable`, `net_4_reprise_auto`, `compat_1_lecture` |
| 7 | Fin prématurée du flux continu (ffmpeg arrêté, disque lent) sur TOUT film non direct : 2 relances (noir) puis « Flux interrompu » | **Restreint** au seul secours progressif (même règle) ; n'existe plus en HLS (segments indépendants) | code (`onEnded`) |
| 8 | Échec de conversion du serveur (5xx, ffmpeg) annoncé « Ce format n'est pas lisible par le navigateur » ; « Mode compatible » proposé même quand il ne pouvait rien y changer | **Corrigé** : 5xx vu en route → « Erreur de conversion sur le serveur (ffmpeg) · Code 500 » ; sonde C2 (déjà présente au départ) rejouée avant chaque secours ; « Mode compatible » absent pour disque / fichier absent / accès / réseau | `error_1_disque`, `error_1b_reessai`, `error_2_format` |
| 9 | Deux sons à la fois : la musique (`#music-audio`) continuait sous le film (seules les bandes-annonces étaient coupées ; la radio se coupait d'elle-même via radio.js) | **Corrigé** : musique (et radio, par sécurité) mises en pause à l'ouverture ; Media Session rendue à la musique à la fermeture | code (`_pauseOtherAudio`, `_msRelease`) |
| 10 | Clip musical en .mkv / HEVC / AC3 : erreur, aucun repli | **Corrigé** : repli HLS par l'identifiant du clip (nouvelle route serveur `/api/music/video/hls/<id>`) | `clipfallback_1` |
| 11 | 4K « pixelisée » sans explication (le navigateur reçoit du 1080p H.264) | **Expliqué + option** : pastille « 1080p · source 4K », choix « 4K Ultra HD » si le navigateur décode l'AV1/HEVC, retour automatique au 1080p fluide si le serveur ne peut pas servir la 4K | `fourk_1_defaut`, `fourk_2_qualite`, `fourk_4_qualite_apres` |
| 12 | Sous-titres calés sur un cadre 16:9 supposé (`--pl-vid-h: min(100vh, 56.25vw)`) : sur un film 2,39 le texte tombait dans la bande noire et était dimensionné pour une image plus haute que la vraie | **Corrigé** : position et taille calculées sur l'image réellement affichée (`_layoutSubs`) | `subs_*` |
| 13 | Réglages répartis entre trois boutons et six menus séparés (Audio et sous-titres, Vitesse, Plus › Qualité / Chapitres / Minuterie / Infos) | **Regroupé** : un seul panneau à pages (Audio et sous-titres · Qualité · Vitesse · Minuterie · Chapitres · Infos · Lire sur…) ; deux pistes homonymes affichent leur source | `hls_5_reglages`, `direct_5_panneau_audio`, `tv_4_panneau` |

Trouvés et corrigés pendant les essais du nouveau lecteur (jamais livrés) : « Réessayer »
après un échec de la sonde ne relançait rien (rond infini) ; 4K demandée mais servie en
1080p par le serveur (option trompeuse) ; bouton Lecture resté sur « Pause » sous la
carte d'erreur ; « Fin à » coincé entre deux boutons sur TV ; valeurs tronquées dans le
panneau TV (libellé et valeur désormais sur deux lignes) ; option active illisible sous le
focus TV (blanc sur blanc) ; chapitre actif cyan sur blanc au focus TV.

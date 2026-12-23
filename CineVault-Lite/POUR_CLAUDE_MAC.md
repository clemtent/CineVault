# Brief pour Claude (sur le Mac) — construire « CineVault Lite.app »

Bonjour Claude. Ce dossier contient **CinéVault Lite**, une application de bureau écrite
en **Rust (Tauri 2)**. Elle tourne déjà sous Windows. Ton travail : **produire l'application
macOS identique** (`CineVault Lite.app` + un `.dmg`), la tester, et corriger seulement ce
qui est propre au Mac. Le propriétaire parle français : réponds-lui en français.

> ⚠️ C'est une **application à part**, nommée « Lite ». Elle ne remplace PAS la grosse
> application CinéVault (Electron) ni l'app Android. Ne touche à rien d'autre.
> Le serveur CinéVault (Python/Flask, sur le PC de la maison) **ne doit pas être modifié**.

---

## 1. Ce qu'est l'application

- Client léger, style « streaming » (fond noir, rangées d'affiches, fiche en surimpression,
  lecteur plein écran). **Aucun effet de verre, aucun flou, aucune animation lourde** : elle
  est faite pour les PC peu puissants… et pour le Mac.
- Fonctions : accueil (héros, Reprendre, nouveaux épisodes, tendances, genres), films,
  séries (saisons, épisodes, reprise, épisode suivant automatique), Ma liste, recherche
  globale, lecteur vidéo (direct / HLS / mode compatible, pistes audio, sous-titres,
  qualité, passer l'intro, aperçu au survol de la barre), Chaînes CinéVault (films en
  continu), Sagas, musique (accueil, albums, artistes, playlists, titres likés, file
  d'attente, radio continue, paroles synchronisées, touches multimédia), Clips musicaux, Jam (écoute synchronisée à plusieurs, sondage
  `/api/jam/state` chaque seconde), radio en direct, TV en direct, YouTube, demandes de
  films/séries, Communauté & idées, profil, paramètres. (Pages nouvelles : `ui/js/extras.js`.)

## 2. Architecture (important pour comprendre les choix Mac)

```
CineVault-Lite/
├─ src-tauri/            ← le programme Rust
│  ├─ src/main.rs        fenêtre native (Tauri) ; ouvre http://127.0.0.1:<port>/?k=<clé>
│  ├─ src/proxy.rs       relais HTTP local (axum + reqwest) :
│  │                       • sert l'interface (dossier ui/, embarqué dans le binaire)
│  │                       • relaie /api/* et /static/* vers le serveur CinéVault (flux, Range)
│  │                       • /lite/* : adresse du serveur, jeton, préférences, plein écran
│  ├─ src/config.rs      réglages (lite.json dans ~/Library/Application Support/ca.cinevault.lite)
│  ├─ tauri.conf.json    nom, identifiant (ca.cinevault.lite), icônes, bundle
│  ├─ Info.plist         FUSIONNÉ dans l'app Mac : ATS + permission « Réseau local »
│  ├─ icons/             icônes déjà générées (icon.icns inclus)
│  └─ Cargo.lock         versions exactes des dépendances (utiliser --locked)
├─ ui/                   l'interface (HTML/CSS/JS sans build, aucun npm)
│  ├─ js/player-engine.js  moteur vidéo repris tel quel du site CinéVault (ne pas modifier)
│  └─ lib/hls.min.js       hls.js (licence Apache-2.0)
├─ scripts/build_mac.sh  construction Mac en une commande
└─ Windows/              l'exécutable Windows déjà construit (référence)
```

Pourquoi un relais local ? La page est servie depuis `http://127.0.0.1` et **tout** passe
par la même origine : pas de CORS, pas de « contenu mixte » (le serveur est en `http://`),
et sous macOS pas de blocage **App Transport Security** pour la WebView (le trafic vers le
serveur est fait par Rust/reqwest, qui n'est pas soumis à ATS). Le même code marche donc
à l'identique sous Windows et macOS. **Garde cette architecture.**

Le serveur : celui de la personne qui utilise l'application
(valeurs par défaut dans `config.rs`, modifiables dans l'app : Paramètres › Serveur).
Authentification : `POST /api/auth/login` → jeton envoyé en en-tête `X-Auth-Token`
(et `?tk=` sur les URL média). Le jeton est gardé par Rust dans `lite.json`.

## 3. Construire sur le Mac

Prérequis (une seule fois) :

```bash
xcode-select --install                                   # outils de compilation Apple
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
source "$HOME/.cargo/env"
cargo install tauri-cli --version "^2" --locked          # ~5 min
```

Puis, depuis ce dossier :

```bash
cd CineVault-Lite
bash scripts/build_mac.sh
```

Le script compile pour la puce du Mac (Apple Silicon ou Intel) et produit :
- `src-tauri/target/release/bundle/macos/CineVault Lite.app`
- `src-tauri/target/release/bundle/dmg/CineVault Lite_1.0.0_<arch>.dmg`

Il copie ensuite l'app et le dmg dans `CineVault-Lite/Mac/`.

Option universelle (Intel + Apple Silicon dans un seul binaire) :
`rustup target add x86_64-apple-darwin aarch64-apple-darwin` puis
`cargo tauri build --target universal-apple-darwin`.

**Signature** : il n'y a pas de compte développeur Apple. L'app est signée « ad hoc »
(automatique sur Apple Silicon). Au premier lancement, macOS peut refuser l'app
téléchargée/copiée : clic droit › **Ouvrir**, ou `xattr -cr "CineVault Lite.app"`.
Explique-le simplement au propriétaire.

## 4. À vérifier sur le Mac (liste de tests)

1. La fenêtre s'ouvre (fond noir, pas de flash blanc), écran de connexion CinéVault.
2. **Permission « Réseau local »** (macOS 15+) : accepter. Sans elle, l'adresse locale
   192.168.x ne répond pas (l'adresse publique, elle, marche quand même).
3. Connexion avec le compte du propriétaire (c'est LUI qui tape son mot de passe).
4. Accueil : héros + rangées avec affiches. Films / Séries : grilles, filtres, tri.
5. Lecture d'un film : la vidéo démarre, barre de progression, pistes audio, sous-titres,
   qualité, plein écran (bouton, touche F, double-clic) et sortie (Échap).
   - Sur Mac, `API.hevcSupported()` est souvent vrai (décodage matériel) : le serveur peut
     alors envoyer du HEVC. Si une vidéo reste noire, tester « Mode compatible » et le
     signaler ; le moteur bascule tout seul direct → HLS → compatible en cas d'erreur.
6. Épisode : à la fin (ou au générique), carte « Épisode suivant » puis lecture automatique.
   ⚠️ **WKWebView peut bloquer la lecture automatique sans geste** (sous Windows, c'est
   réglé par `--autoplay-policy=no-user-gesture-required` dans `main.rs`). Si l'épisode
   suivant ne démarre pas tout seul, cherche dans l'API Tauri/wry de la version installée
   le réglage macOS équivalent (WKWebViewConfiguration
   `mediaTypesRequiringUserActionForPlayback = []`) — par exemple via
   `WebviewWindowBuilder::with_webview` / `on_webview_ready` et l'objet WKWebView natif —
   ou, à défaut, laisse le bouton « Lancer » de la carte (déjà présent).
7. Reprise : quitter un film à mi-chemin → il apparaît dans « Reprendre » avec la bonne
   position (le serveur reçoit `POST /api/movies/progress`).
8. Musique : lire un album, suivant/précédent, paroles (bouton bulle), file d'attente,
   touches multimédia du clavier Mac (Media Session).
9. Radio : lancer une station (98.5 Montréal par exemple) → son + « en cours ».
10. TV en direct : lancer une chaîne → image.
11. Chaînes : une chaîne démarre au milieu du film en cours (horloge), puis enchaîne.
    Clips et YouTube : la vidéo se lit. Sagas : la liste s'ouvre, un titre ouvre sa fiche.
12. Jam (menu Plus) : « Lancer un Jam » donne un code ; le rejoindre depuis un autre
    appareil CinéVault (PC, Android) → même musique au même moment.
13. Paramètres : changer d'adresse serveur, se déconnecter / reconnecter.
14. Fermer la fenêtre quitte l'application ; relancer garde la session.

Pour déboguer l'interface : en mode debug (`cargo tauri dev` ou `cargo build`), lance
`CV_LITE_DEV_KEY=unecle123 ./src-tauri/target/debug/cinevault-lite` puis ouvre
`http://127.0.0.1:47821/?k=unecle123` dans Safari (Développement › Inspecteur web).
Cette clé fixe n'existe QUE dans les compilations debug.

## 5. Règles

- Ne change pas le style (pas de verre, pas de flou, pas de `backdrop-filter`).
- Couleurs : celles du **logo CinéVault** — doré `#E8B84B` (clair `#F8E880`, foncé `#C8A030`)
  sur fond bleu-nuit `#090B10` (variables en haut de `ui/css/lite.css`). **Jamais de rouge.**
- Mêmes fonctions que la grande application : on allège l'apparence, pas les fonctions.
- Ne modifie pas `ui/js/player-engine.js` ni `ui/lib/hls.min.js` (repris du site).
- Garde l'identifiant `ca.cinevault.lite` et le nom « CineVault Lite ».
- Ne touche pas au serveur et n'enregistre aucun mot de passe dans le code.
- Toute correction Mac doit rester compatible Windows (`#[cfg(target_os = "macos")]`).
- À la fin : dis au propriétaire où se trouvent `CineVault Lite.app` et le `.dmg`
  (dossier `CineVault-Lite/Mac/`), comment l'ouvrir la première fois, et ce que tu as
  testé ou pas.

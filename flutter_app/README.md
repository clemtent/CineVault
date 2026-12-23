# CinéVault — App native Flutter

Réécriture **native** (Flutter/Dart) de CinéVault : vrai rendu natif, fluide, design
**liquid glass** (flou + dégradés), **adaptatif** téléphone / tablette / TV, qui tape les
**mêmes endpoints** que le serveur Flask.

## ✅ Déjà fonctionnel
- **Design glass** natif (BackdropFilter blur, dégradés, accent cyan) — `lib/src/theme.dart` + `glass.dart`.
- **Adaptatif** phone / tablette / TV (`lib/src/responsive.dart`).
- **Connexion serveur local → public** automatique (teste l'IP locale, sinon publique).
- **Login** (token gardé en local).
- **Accueil** : héros, « Reprendre la lecture », rangées Films / Séries en affiches glass, pull-to-refresh.
- **Fiche film** + **Lecteur vidéo natif** (video_player + chewie) qui lit `/api/stream`, plein écran paysage + wakelock.

## 🚧 À venir (itérations suivantes)
- Lecture des **séries** (saisons/épisodes).
- Pages **Demandes**, **Bilan**, **Profil**, **Paramètres**.
- **Chromecast**, **téléchargement hors-ligne**, **notifications**.
- Navigation **télécommande (D-pad)** pour Android TV.

## 🛠️ Lancer / construire
```bash
cd flutter_app
flutter pub get
flutter run                                   # appareil/émulateur branché
flutter build apk --debug                     # gros (test)
flutter build apk --release --split-per-abi   # léger (réel)
```
APK debug : `build/app/outputs/flutter-apk/app-debug.apk`.

## Veille APK 2.46.12

Veille cinéma sur TV/tablette : décors et logos de la bibliothèque, fondus lents,
panoramique, titre et horloge. Veille musicale sur téléphone, tablette et TV :
pochette locale ou serveur, fond de pochette animé, progression réelle et titre
suivant. Veille radio : pochette du morceau ou logo, titre/émission annoncés,
station et fréquence, égaliseur réel et horloge. La file et la lecture restent
dans leurs contrôleurs audio existants, sans nouveau polling de métadonnées.

Paramètres › Affichage : activations séparées et délais. La veille musicale est
active par défaut après deux minutes d’inactivité dans l’APK au premier plan.
Musique et radio disposent chacune de leur activation et délai (deux minutes par
défaut). Lecteur musique › ⋮ › Mode veille musical ouvre cette vue immédiatement.
Les écrans radio proposent également un bouton Veille.
Retour, OK ou toucher ferment la veille et restaurent le focus sans activer la page
dessous. Les touches média et volume restent utilisables. Une vidéo ou un dialogue
empêchent le déclenchement automatique. Le lecteur radio plein écran rejoint
également la veille radio après le délai choisi.

Tests : `flutter test test/screensaver_test.dart` ; banc Android sans serveur réel :
`flutter run --debug -t tools/screensaver_preview.dart`. Le banc diffuse un fichier
audio de test et n’utilise aucun compte ou catalogue de production.

## Android TV : connexion et lecture à la télécommande

Les écrans de connexion et d'adresse serveur ont une présentation TV et un clavier
D-pad avec majuscules, chiffres, symboles, correction, validation et annulation.
La validation d'un champ conduit au suivant ; une erreur conserve les données.
Les rangées suivantes du catalogue sont préparées pour la navigation verticale.
OK sur un onglet actif rejoint son contenu immédiatement.

Le lecteur TV propose Retour à la fiche, pause, repérage, panneaux de réglages,
pistes et épisodes, et les boutons de saut quand le serveur connaît les segments.
Retour quitte la lecture TV après fermeture des contrôles, sans mini-lecteur vidéo.
Les comportements tactiles des téléphones restent distincts.

Banc fictif : `tools/android_tv_auth_preview.dart` pour la connexion,
`tools/android_tv_preview.dart` pour le catalogue et les vidéos synthétiques.
`tools/check_android_tv_complete.py` rejoue les touches sur l'émulateur QA uniquement.
Référence : [navigation Android TV](https://developer.android.com/training/tv/get-started/navigation).

### Affichage TV 2.46.14

La TV utilise une densité plus compacte : commandes de 36 à 46 dp, textes de liste
plus courts en hauteur et davantage d'affiches visibles. Les cartes gardent une
largeur suffisante pour leurs actions, y compris avec le texte agrandi. Ces valeurs
ne changent pas les formats téléphone et tablette.

Accueil, Films et Séries partagent une capsule flottante de 52 dp, entourée de
marges de 12 dp et posée sur les images. Les filtres défilent avec le catalogue ; un contrôle focalisé est ramené
sous cette barre. Le lecteur dispose de nœuds stables et de trajets explicites
entre réglages, transport, timeline, commandes de pause et actions. Retour ferme
un panneau puis restitue son bouton d'origine. Tous les panneaux du lecteur APK
sont flottants, arrondis et translucides ;
le mode performance retire le flou en gardant leur transparence. Les touches média
fonctionnent aussi dans ces panneaux. Pause reste mémorisée pendant un seek natif.
Le panneau d'épisodes TV utilise une liste virtualisée, des saisons accessibles au
D-pad et des nœuds stables ; les épisodes indisponibles sont sautés au défilement.

Tests : android_tv_density_test.dart, android_tv_navigation_test.dart et
android_tv_connection_test.dart, puis recette native ADB sur vidéo synthétique.

### Informations et commandes TV 2.46.15

Les fiches films et séries proposent Informations et la touche Info : synopsis
intégral et métadonnées défilent avec Haut/Bas ou Page Haut/Bas. Retour restitue
le bouton d'origine. Depuis les onglets, Haut ramène aux commandes de la fiche.

Pendant une vidéo, Informations est accessible à gauche des réglages et avec
Info, dans un panneau translucide qui conserve la lecture. Volume règle le niveau
propre au lecteur par pas de 5 % avec Gauche/Droite, y compris en appuis rapides ;
les touches volume système de la télévision gardent leur comportement natif.
Les boutons Épisode précédent/suivant et les touches CH−/CH+ sont disponibles
pour les séries. Les commandes tactiles du téléphone restent inchangées.

Validation : `android_tv_information_test.dart` et recette native fictive
`check_android_tv_complete.py --navigation --details --player --series --live`,
puis `--continue --episode-shortcuts`. L'émulateur ne remplace pas une recette
sur téléviseur physique.

## 🌐 Serveur
Aucune adresse par défaut : l'application demande celle de ton serveur au premier lancement. Le serveur Flask doit tourner.

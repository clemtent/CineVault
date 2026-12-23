# Sous-titres dynamiques — spécification commune (web + APK)

## Révision web — 15 octobre 2026

Le lecteur propose désormais un accès direct « Style des sous-titres » depuis la
roue dentée, et « Style et animations » depuis les pistes. Trois onglets regroupent
le texte, les effets et la synchronisation. Les réglages d’apparence restent
partagés avec la page Paramètres ; les curseurs ne reconstruisent pas le panneau
pendant leur déplacement. Quatre profils servent de point de départ : Cinéma,
Très lisible, Dynamique et Minimal. La remise à zéro du style conserve la langue,
les préférences SDH et les pistes forcées.

Les nouvelles préférences `animStyle` (adaptatif, cinéma, glissé, impulsion),
`animDuration` (120–600 ms) et `songMotion` (balancement optionnel) sont persistées.
Les entrées restent opaques, se limitent à 45 % du temps restant de la réplique et
suivent l’horloge, la pause, la mise en tampon et la vitesse du média. Un saut au
milieu d’une réplique l’affiche directement. Le bouton de test rejoue uniquement
l’aperçu. Aucun affichage mot par mot n’est inventé en l’absence de repères de mots.

Le décalage reste propre à la lecture courante : boutons ±0,1 / ±0,5 s, curseur
±10 s et saisie précise ±30 s. Il s’applique immédiatement aux répliques et aux
animations ; il ne prétend pas supprimer le délai de génération des pistes IA.

La demande de stabilité du lecteur web prend priorité sur les anciennes valeurs
ci-dessous ; les applications APK conservent leur comportement actuel.

- Les paramètres web utilisent un formulaire à plat et un aperçu séparé. L'exemple
  normal reste sélectionné ; la démonstration automatique se lance explicitement.
- Le texte parlé conserve la couleur, l'opacité et la police choisies. Un
  chuchotement détecté ne devient plus automatiquement translucide ou italique.
  Les italiques présents dans la piste restent contrôlés par leur réglage dédié.
- L'emphase utilise une échelle bornée, sans changer la taille de police : cris
  ×1,06 / ×1,12 / ×1,18, exclamations ×1,02 / ×1,03 / ×1,05, chuchotements
  ×0,99 / ×0,97 / ×0,95. Les animations ne modifient plus l'opacité du dialogue.
- Les identifiants des répliques dépendent du début et du contenu. Un fichier
  progressif conserve l'analyse et les éléments déjà affichés ; un réglage
  d'apparence ne rejoue pas l'animation d'entrée.
- Les navigateurs compatibles vérifient les limites des répliques sur les images
  vidéo, avec le minuteur existant en secours. Les sauts, pauses et changements
  de vitesse utilisent l'horloge du média.
- L'assistance audio conserve une référence sur les intervalles parlés, y compris
  entre les répliques. Après calibration, un niveau soutenu de +9 dB pendant au
  moins 150 ms et trois mesures peut confirmer un cri. Une énergie majoritairement
  hors de la bande vocale ou un pic isolé ne suffit pas. Le faible volume ne crée
  plus un verdict de chuchotement. Un verdict audio ne bascule plus de
  chuchotement à cri pendant la même réplique ; un saut réinitialise la mesure.

La mesure audio reste une heuristique de niveau et de bande fréquentielle ; elle
ne prétend pas isoler parfaitement une voix des autres sons de la bande-son.

---

27 septembre 2026. Demande : « que les sous-titres puissent être dynamiques : s'il crie ou
chuchote, en taille ou en animation ; le fond, en mettre ou pas ; tout complet ».

Les deux clients (web `static/js/player.js`, APK `flutter_app/.../player/`) appliquent
les MÊMES règles, pour qu'un film se regarde pareil sur le PC et sur la TV.

## 1. Découpage

Une réplique (cue) peut contenir plusieurs lignes (`\n`). L'emphase se calcule **par
ligne** : « - Salut ! » puis « - NON, ARRÊTE ! » = deux personnes, deux niveaux.
Les balises VTT `<i>`, `<b>`, `<u>` sont CONSERVÉES pour l'affichage (voix off, téléphone
en italique) et retirées pour l'analyse.

## 2. Nature d'une ligne (`kind`)

Ordre d'évaluation — la première règle qui s'applique gagne.

| kind      | Détection (texte sans balises, espaces rognés, tiret de dialogue « - » ignoré) |
|-----------|-------------------------------------------------------------------------------|
| `sound`   | La ligne ENTIÈRE est une description sonore : entre `[...]`, `(...)` ou `*...*` (ex. « [Rires] », « (musique dramatique) », « [BRUIT DE PAS] »). |
| `song`    | Contient `♪` ou `♫`, ou commence / finit par `#`. |
| `whisper` | Commence par une étiquette `[..]` / `(..)` dont le texte (minuscules, sans accents) contient : `chuchot`, `murmur`, `voix basse`, `tout bas`, `doucement`, `bas`, `whisper`, `murmur`, `quietly`, `softly`, `under breath`, `sotto voce`. |
| `shout`   | Étiquette contenant : `cri`, `hurl`, `s'ecri`, `s'exclam`, `furieu`, `enrag`, `fort`, `shout`, `yell`, `scream`, `exclaim`, `angrily` — OU texte EN MAJUSCULES (≥ 4 lettres et ≥ 80 % de majuscules parmi les lettres, ou 2-3 lettres toutes majuscules suivies de « ! ») — OU contient « !! », « ?! » ou « !? ». |
| `exclaim` | Finit par « ! » (une seule exclamation). |
| `normal`  | Tout le reste. |

**Précisions (alignées web ⇄ APK le 27/09)** : les mots des étiquettes se cherchent en
DÉBUT de mot, en minuscules sans accents (« criant » oui, « description » non) ; « bas »
et « fort » en mots entiers (« effort », « Sébastien » ne comptent pas) ; « ? ! » avec
espace typographique compte comme « ?! » ; une ligne faite de plusieurs descriptions
(« [Rires] [Applaudissements] ») est une ligne `sound` ; une étiquette juste après un nom
compte (« PAUL : [chuchotant] … » = chuchotement) ; guillemets et espaces après le « ! »
final sont ignorés (« « Arrête ! » » = exclamation).

**Garde-fou « fichier tout en majuscules »** : si plus de 50 % des lignes du fichier sont
en majuscules (certains sous-titres sont écrits ainsi), la règle des majuscules est
désactivée pour CE fichier (les étiquettes et « !! » restent actives).

**Nom de personnage** (sous-titres pour sourds) : `^-?\s*([A-ZÀ-Ý][A-ZÀ-Ý' .-]{1,24})\s*:\s*`
→ le nom est affiché en gras et en couleur, suivi du reste de la ligne. Couleur = FNV-1a
32 bits sur les codes UTF-16 du nom en MAJUSCULES, modulo 6, dans la palette ambre
#FFD166, ciel #7FDBFF, corail #FF9E9E, vert tendre #A8E6A1, lavande #CDA8FF, orange
#FFB86B (même ordre partout : un personnage garde sa couleur sur le PC et sur la TV). Le nom ne compte pas dans la détection des majuscules.

**Étiquettes** : l'étiquette de tête (`[en criant]`) est affichée en petit et estompé
(mode « Estomper »), retirée (mode « Masquer ») ou laissée telle quelle (« Normal »),
selon le réglage des descriptions sonores. Même réglage pour les lignes `sound`.

## 3. Rendu par intensité

| kind      | Subtile           | Normale (défaut)   | Forte              |
|-----------|-------------------|--------------------|--------------------|
| `shout`   | ×1,10, gras       | ×1,22, gras        | ×1,38, extra-gras  |
| `exclaim` | ×1,03             | ×1,06              | ×1,10              |
| `whisper` | ×0,94, opacité 0,9, italique | ×0,86, opacité 0,78, italique | ×0,78, opacité 0,65, italique |
| `song`    | italique, `♪` en couleur d'accent | idem | idem |
| `sound`   | ×0,9, italique, opacité 0,72 (mode Estomper) | idem | idem |

## 4. Animations (réglage « Animations », coupé si « Réduire les animations »)

- `shout` : « coup de poing » — apparaît à ×1,18 de sa taille cible puis se pose (220 ms),
  avec 3 petites secousses horizontales (±2 px, 300 ms).
- `exclaim` : petit « pop » (150 ms).
- `whisper` : fondu d'entrée lent (400 ms) avec une légère montée (4 px).
- `song` : léger balancement continu (±1°, 2,4 s) tant que la ligne est affichée.
- Une ligne ne s'anime qu'à SON apparition (jamais en boucle, sauf la chanson).

## 5. Détection par la VOIX (web uniquement, Chrome / Edge)

Option « Suivre le volume de la voix ». Jamais de `createMediaElementSource` (il coupait le
son quand l'AudioContext était suspendu) ni de boucle par image (gel PLY-09) :
- `video.captureStream()` → filtre passe-bande voix (150 Hz – 3,8 kHz) → `AnalyserNode`,
  **non relié aux haut-parleurs** (le son de la vidéo n'est jamais touché) ;
- mesure RMS toutes les 50 ms seulement quand une réplique est affichée ;
- référence = moyenne glissante (≈ 8 s) du niveau de parole ;
- ≥ +7 dB au-dessus de la référence → `shout` ; ≤ −9 dB (signal présent) → `whisper` ;
  la voix ne fait que RENFORCER une ligne `normal` / `exclaim` (jamais annuler une étiquette) ;
- navigateur sans `captureStream` (Firefox, Safari) → repli automatique sur le texte seul.

## 6. Réglages

| Réglage                         | Valeurs                                  | Défaut     |
|---------------------------------|------------------------------------------|------------|
| Sous-titres dynamiques          | oui / non                                | oui        |
| Intensité                       | subtile / normale / forte                | normale    |
| Animations                      | oui / non                                | oui        |
| Détection                       | texte / texte + voix (web)               | texte      |
| Descriptions sonores            | normal / estomper / masquer              | estomper   |
| Noms des personnages en couleur | oui / non                                | oui        |

Plus l'apparence classique : police, taille, graisse, couleur et opacité du texte,
majuscules, interligne, contour (aucun, fin, épais, ombre, relief, creux, halo) et sa
couleur, fond (aucun, par ligne, bloc, bandeau) + couleur + opacité + coins arrondis,
position (bas / haut) + hauteur, alignement, largeur des lignes, synchronisation.

## 7. Différences assumées entre clients

- Web : « Descriptions sonores » et « Noms en couleur » s'appliquent même quand les
  sous-titres dynamiques sont coupés (réglages rangés à part). APK : ils sont rangés sous
  « Sous-titres dynamiques » et suivent son interrupteur (coupé = sous-titres classiques).
- Web seulement : police, interligne, couleur du contour et du fond, coins arrondis,
  position en haut, largeur des lignes, synchronisation (G / H), détection par la voix.

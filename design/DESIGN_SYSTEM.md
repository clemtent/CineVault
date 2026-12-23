# CinéVault · Design system v3

## Identité commune

Le site, les lecteurs et Régie partagent un fond anthracite `#101113`, des panneaux gris `#1D1F23`, un texte clair `#F2F3F5` et un accent ambre `#FFC583` pour les actions et la sélection. Un bleu-gris distingue les courbes secondaires. Les affiches et les fonds des médias conservent leurs couleurs. Les apparences claire et sombre ainsi que les préférences personnelles utilisent les mêmes rôles visuels.

- Régie montre en premier l’état du serveur, les lectures, le stockage et les incidents qui demandent une action. Les détails restent accessibles depuis les sections de la console. [Grafana](https://grafana.com/docs/grafana/latest/visualizations/dashboards/build-dashboards/best-practices/) · [Synology Storage Manager](https://kb.synology.com/en-af/DSM/tutorial/Quick_Start_Storage_Manager_admin) · [Tableau de bord Unraid](https://docs.unraid.net/unraid-os/getting-started/explore-the-user-interface/tour-the-web-gui/)
- Les lecteurs donnent la priorité à la reprise, aux affiches et aux contrôles essentiels. À la télécommande, le contour indique le focus même lorsque les animations sont réduites. [Jellyfin](https://jellyfin.org/) · [Android TV](https://developer.android.com/design/ui/tv/guides/styles/focus-system)
- Les contrôles utilisent des transitions de 120 ms et les changements de panneau de 180 à 240 ms. Le réglage de mouvement réduit garde visibles les états, le focus et la sélection. [Jetons Fluent 2](https://fluent2.microsoft.design/design-tokens) · [Mouvement Fluent 2](https://fluent2.microsoft.design/motion/)

Les références au cyan dans le reste de ce document décrivent l’ancien accent des composants. Utilise le jeton sémantique d’accent pour leur rendu actuel.

> **Base** : proposition « Hybride » (Plex × Disney+), total du panel 148 sur 180 devant Cinématique (147,5) et Épuré (141,5).
> **Greffes** : Cinématique (CTA blanc, budget perf, alias de sélecteurs, fiche desktop en modale, billboard TV dynamique, écran de fin, bouton secondaire inversé sur TV) et Épuré (roving tabindex, clavier TV 6×6, épisodes en rangée sur TV, « Vous regardez », Passer qui s'efface, carte paysage = 2 colonnes, repli d'image « C » or).
> **Livrables** : ce document + `tokens.css` (web) + `cv_tokens.dart` (APK). Les deux fichiers de jetons ont été vérifiés : `flutter analyze` sans aucun problème, 6 tests de widget passés (thème construit pour les 3 formats, focus clavier, dialogue, feuille, snackbar, transition de page, interpolation de thème, mouvement réduit) ; valeurs CSS calculées dans Edge à 4 largeurs et en mode TV (960 et 1920) ; 53 couleurs identiques entre CSS et Dart.
> **Public** : les ~12 agents qui appliquent le système en parallèle sur le web (`static_next/`) et l'APK (`flutter_app/`). **DOIT** = obligatoire, **INTERDIT** = refusé en revue.

---

## Sommaire

0. Mode d'emploi pour les agents
1. Décisions clés
2. Principes
3. Jetons
4. Mise en page et points de rupture
5. Navigation par format (coque)
6. Composants : anatomie et états
7. Langage de focus TV et clavier
8. Mouvement
9. Performance
10. Correspondance (fichiers, classes, widgets)
11. Arbitrages
12. Plan de livraison et répartition
13. Critères d'acceptation

---

## 0. Mode d'emploi pour les agents

1. **Copier sans modifier** : `design/tokens.css` → `static_next/css/tokens.css` ; `design/cv_tokens.dart` → `flutter_app/lib/src/design/cv_tokens.dart`. Un jeton ne se change **jamais** d'un seul côté : on modifie les deux fichiers (plus tard `design/tokens.json`) dans le même commit, et `tools/check_tokens_parity.py` doit passer (§10.5).
2. **Web** : on travaille UNIQUEMENT dans `static_next/` (CONTRACTS.md). Les URL restent `/static/…` : `static_next` remplacera `static` au déploiement. Ne jamais toucher `static/`.
3. **Références de code par NOM** (fonction, classe, sélecteur), jamais par numéro de ligne : d'autres agents modifient les mêmes fichiers en même temps.
4. **Aucune valeur en dur** dans un code neuf ou migré : couleur, taille, rayon, durée, ombre viennent de `var(--cv-*)` (web) ou de `CvColors`, `CvSpace`, `CvRadius`, `CvType`, `CvMotion`, `CvShadows`, `CvSizes` (APK). Exceptions tolérées : `0`, `1px` (filet), `100%`, `50%` (cercle).
5. **Noms figés** : les classes CSS et les widgets du registre (§10.2.4 et §10.3.3) sont un contrat entre agents. Un agent peut écrire le balisage `.cv-btn--play` ou appeler `CvButton.play(...)` avant que l'agent propriétaire ait livré le style : le nom ne changera pas.
6. **En cas de doute** : ce document > specs d'audit (`audit/*_spec.md`) > propositions. Un cas non couvert se résout avec les principes (§2) et se signale dans le rapport de lot.
7. **Contrats serveur** (CONTRACTS.md) utilisés par l'UI : C2 (sonde `/api/stream/check` → état « indisponible »), C4 (terminé = position ≥ 92 % ou début du générique → « Revoir », disque VU), C5 (épisode suivant), C6 (favoris par compte = « Ma liste »).

---

## 1. Décisions clés

| # | Décision | Valeur |
|---|---|---|
| D1 | Fond gris anthracite et panneaux gris neutres | `#101113`, `#1D1F23` |
| D2 | **Bouton Lecture BLANC**, encre sombre | `#FFFFFF` / `#090B10`, 19,7:1 sur toute image |
| D3 | Ambre pour les actions, la progression et la sélection. Contour clair distinct pour le focus | `#FFC583`, focus `#FFD69E` |
| D4 | Or historique pour le logo et les repères éditoriaux | `#E8B84B`, reflet `#F8E880`, ombre `#C8A030` |
| D5 | Focus = **anneau blanc 3 dp + écart sombre opaque 2 dp + halo cyan**, échelle 1.06 (TV 1.08) | identique clavier, télécommande, D-pad |
| D6 | Liquid glass **vivant** (flou) seulement sur le chrome flottant ; **peint** (0 flou) partout ailleurs ; **0 flou sur TV** et **0 flou au-dessus d'une vidéo** | budget ≤ 2 surfaces floutées (téléphone, web), ≤ 1 (tablette) |
| D7 | Navigation : **barre d'onglets en bas** (< 600), **rail** 80 (tablette), **barre latérale repliable** 72 ↔ 240 (≥ 1024), **rail focusable** 72 ↔ 260 (TV) | 5 onglets : Accueil · Films · Séries · Musique · **Plus**, identiques web et APK |
| D8 | Chaque affiche dit son état **sans survol** : 1 badge au repos, disque VU, barre « en cours » | 4K seulement au survol, au focus et sur la fiche |
| D9 | Fiche : **modale** sur desktop (≥ 1024) adossée à une route `#/film/:id`, **page** plein écran ailleurs ; ligne d'état personnelle à la place de « Mon activité » | pas d'affiche flottante, bande-annonce au tap sur mobile |
| D10 | Unité unique **dp** : le web TV suit `--cv-dp = largeur / 960` | une seule table de valeurs web + APK |
| D11 | Largeur d'affiche = `(visible − cols × écart) / (cols + 0,3)` ; carte paysage = 2 affiches + 1 écart | paliers 720 / 1024 / 1280 / 1440 / 1760 / 2200 |
| D12 | Inter **embarquée** (web variable, APK statique), aucune police par le réseau | graisses 400-700 ; 800 titres ; 900 chiffre Top 10 |
| D13 | Avertissement (hors ligne, disque absent) **orange + icône**, jamais confondu avec l'or | `#FF9F43` ; le rouge est réservé aux erreurs et au direct |
| D14 | TV : billboard qui suit le focus (58 % → 36 %), ←/→ **ne changent pas** de diapo, carte focalisée tenue à la gouttière, épisodes en rangée horizontale | Retour sur l'accueil = dialogue « Quitter ? » (Annuler) |
| D15 | Une seule source de jetons, alias des anciennes variables CSS et de `CV`, compteurs CI qui ne remontent jamais | `!important`, littéraux de couleur, `fontSize:`, `Color(0x` |

---

## 2. Principes

1. **La bibliothèque parle d'abord.** Vu, en cours (avec le temps restant), nouveau, indisponible se lisent sur l'affiche **sans survol et à 3 m**. Aucune information ne dépend du survol.
2. **L'image est l'interface.** Billboard et rangées sont plein cadre, bord à bord, sans boîte ni bordure ; chaque rangée démarre sur la gouttière et laisse voir 30 % de la carte suivante. Au repos, le chrome occupe au plus 10 % de l'écran.
3. Le blanc garde les contrôles de lecture lisibles sur les images. L’ambre indique une action ou une sélection et l’or historique identifie la marque. Le texte et l’icône accompagnent les couleurs d’état. Le vert signale une activité saine ou terminée, l’orange une attention et le rouge une erreur ou un direct.
4. **Le verre est un événement, pas un décor.** Flou uniquement là où du contenu passe dessous et bouge (barre d'onglets, topbar après défilement, mini-lecteur téléphone, feuilles, menus, toasts). Même reflet, sans flou, partout ailleurs.
5. **Un seul langage de focus** pour le clavier, la télécommande et le D-pad ; la souris a son propre rendu (échelle et ombre, jamais d'anneau).
6. **Le 10-foot est un format à part entière** : détection système, zone sûre de 5 %, cibles ≥ 56 dp, focus initial défini sur chaque écran, Retour prévisible.
7. **Des jetons, jamais des valeurs, et un budget écrit** : 60 i/s en navigation D-pad sur une box Mali-G31, animations limitées à `transform` et `opacity`, images décodées à la taille affichée.

---

## 3. Jetons

### 3.1 Architecture et nommage

- **Deux niveaux consommables** : sémantique (`--cv-text-2`) et composant (`--cv-btn-h-md`). Les valeurs brutes (palette du logo, rampes) ne vivent que dans ce document et dans `tokens.json`.
- **Correspondance des noms** : `--cv-kebab-case` ⇄ `CvClasse.camelCase`.

| Web (`tokens.css`) | APK (`cv_tokens.dart`) |
|---|---|
| `--cv-bg`, `--cv-surface-1` … `--cv-text-on-light` | `CvColors.bg`, `CvColors.surface1` … `CvColors.textOnLight` |
| `--cv-new`, `--cv-new-ep`, `--cv-glass-bg` | `CvColors.newBadge`, `CvColors.newEpisode`, `CvColors.glassFill` |
| `--cv-grad-hero-bottom` | `CvGradients.heroBottom` |
| `--cv-sp-4` | `CvSpace.s4` |
| `--cv-gutter`, `--cv-card-gap`, `--cv-row-gap` | `CvSpace.gutterFor(largeur, isTv:)`, `CvSpace.cardGap(f)`, `CvSpace.rowGap(f)` |
| `--cv-r-md` | `CvRadius.md` (+ `CvRadius.brMd`) |
| `--cv-fs-body`, `--cv-type-body` | `CvType.body(f)` |
| `--cv-e2`, `--cv-e-focus` | `CvShadows.e2`, `CvShadows.focusRing()` |
| `--cv-dur-fast`, `--cv-ease-standard` | `CvMotion.fast`, `CvMotion.standard` |
| `--cv-poster-w`, `--cv-btn-h-md` | `CvSizes.posterWidth(...)`, `CvSizes.buttonHeight(f)` |
| `--cv-ambient` (posé par le JS) | `CvGradients.heroAmbient(couleurDominante)` |

- **Unité** : toute dimension CSS vaut `calc(N * var(--cv-dp))`. `--cv-dp = 1px`, sauf `html.tv` où `--cv-dp = clamp(1px, 100vw / 960, 2.25px)`. Côté Flutter, 1 dp logique = 1 unité. Les tables ci-dessous sont donc en **px CSS = dp**.
- ⚠️ **Piège CSS** : une variable composée se calcule là où elle est **déclarée**. Redéfinir `--cv-accent` sur un élément enfant ne met PAS à jour `--cv-focus-glow` de `:root`. Règles : l'accent personnalisé et `--cv-ambient` se posent sur `<html>` (style inline) ; une rangée dans un conteneur qui n'est pas pleine largeur porte la classe `.cv-cards-scope` et redéfinit `--cv-row-visible` (§4.3).

### 3.2 Couleurs

Contrastes WCAG 2.x calculés (luminance relative). « Au pire » = la surface translucide ou le voile posé sur une image **blanche**.

**Fonds et surfaces**

| Jeton | Valeur | Usage |
|---|---|---|
| `--cv-bg` | `#090B10` | fond d'app, lecteur, fiches ; écart de l'anneau de focus |
| `--cv-surface-1` | `#10141C` | rail, cartes de liste, groupes de réglages, modale de fiche |
| `--cv-surface-2` | `#171C27` | feuilles, menus, champs, toasts, squelette |
| `--cv-surface-3` | `#212836` | survol, ligne focalisée, reflet du squelette |
| `--cv-surface-overlay` | `rgba(9,11,16,.92)` | topbar opaque, repli de tout verre, panneau de recherche |
| `--cv-surface-player` | `rgba(16,20,28,.94)` | toute surface au-dessus d'une vidéo |
| `--cv-fill-1/2/3` | blanc `.06 / .12 / .18` | survol discret / contrôle translucide au repos / son survol |
| `--cv-stroke-1/2/3` | blanc `.08 / .14 / .24` | séparateur / bord de verre, menu, champ / contour marqué |
| `--cv-scrim` | `rgba(9,11,16,.85)` | sous tout texte posé sur une image |
| `--cv-veil` | `rgba(0,0,0,.72)` | derrière une modale, **jamais de flou** |

**Texte**

| Jeton | Valeur | sur bg | sur s-1 | sur s-2 | sur s-3 | au pire sous scrim .85 | au pire sur verre .78 | Règle |
|---|---|---|---|---|---|---|---|---|
| `--cv-text-1` | `#F3F5F8` | 18,02 | 16,88 | 15,61 | 13,53 | 12,10 | 8,40 | titres, libellés, valeurs |
| `--cv-text-2` | `#B9C0CC` | 10,75 | 10,08 | 9,32 | 8,07 | 7,22 | 5,01 | synopsis, méta, inactifs |
| `--cv-text-3` | `#8D96A6` | 6,60 | 6,19 | 5,72 | 4,96 | 4,44 ✗ | 3,08 ✗ | légendes sur surface unie **uniquement** |
| `--cv-text-disabled` | `#6B7384` | 4,13 | 3,87 | 3,58 | 3,10 | — | — | désactivé (exempté WCAG) |
| `--cv-text-on-light` | `#090B10` | — | — | — | — | — | — | encre sur blanc |

Règles : **sur une image ou sur du verre, seulement `text-1` et `text-2`**. Plus aucun texte en alpha (l'ancien `--text3: rgba(160,160,160,.4)` était à 2,10:1).

**Action principale (blanc)**

| Jeton | Valeur | Contraste |
|---|---|---|
| `--cv-cta` / `-hover` / `-pressed` | `#FFFFFF` / `#E6E8EC` / `#D5D8DE` | encre dessus : 19,68 / 16,04 / 13,78 |
| `--cv-cta-ink` | `#090B10` | — |
| `--cv-cta-disabled` | blanc `.24` | encre `text-disabled` |

**Accent cyan**

| Jeton | Valeur | Contraste |
|---|---|---|
| `--cv-accent` | `#4FC3FF` | 9,92 sur bg · 8,59 sur s-2 · 7,44 sur s-3 |
| `--cv-accent-hover` | `#7BD2FF` (= accent mêlé de 25 % de blanc) | 11,72 sur bg ; encre dessus 11,28 |
| `--cv-accent-pressed` | `#43A6D9` (= accent mêlé de 15 % de noir) | 7,21 sur bg ; encre dessus 6,94 |
| `--cv-accent-ink` | `#04121C` | 9,55 sur accent |
| `--cv-accent-soft` | `#142836` (= 16 % d'accent sur bg, opaque) | accent dessus 7,63 ; text-1 13,87 ; text-3 5,08 |
| `--cv-accent-rgb` | `79, 195, 255` | pour `rgba(var(--cv-accent-rgb), a)` |

**Or de marque** (échantillonné sur `cinevault-mark.png` : reflet `#F8E880`, corps `#E8C050`→`#E0B848`, ombre `#C8A030` ; `#E8B84B` = `CV.gold` actuel de l'APK)

| Jeton | Valeur | Contraste |
|---|---|---|
| `--cv-gold` | `#E8B84B` | 10,67 sur bg · 9,25 sur s-2 |
| `--cv-gold-hi` / `--cv-gold-deep` | `#F8E880` / `#C8A030` | dégradés uniquement |
| `--cv-gold-ink` | `#1A1204` | 10,06 sur or |
| `--cv-gold-soft` | `#282318` | or dessus 8,48 ; gold-hi dessus 12,54 |

Usages de l'or, **limitatifs** : logo « C » ; kicker éditorial en capitales (« À LA UNE · FILM », « N° 2 CETTE SEMAINE », « NOUVEAUTÉ », « MIX DU JOUR ») ; chiffres du Top 10 en **contour** dégradé `gold-hi → gold` (jamais en aplat) ; badge NOUVEAU ; badge TOP n (contour) ; étoile ★ de la note ; marque « C » en filigrane des images absentes. **INTERDIT** : fond de bouton, 4K, focus, sélection, progression.

**États et signaux**

| Jeton | Valeur | Rendu | Contraste |
|---|---|---|---|
| `--cv-watched` (+ `-ink` `#04140B`, `-soft` `#0F231F`) | `#3DD68C` | disque VU, texte « Vu » | 10,49 sur bg ; coche 10,09 ; vert sur soft 8,74 ; blanc dessus ✗ 1,88 |
| `--cv-progress` | = accent | barre « en cours » | — |
| `--cv-progress-track` | blanc `.25` | piste sur surface unie | accent contre piste 4,62 |
| `--cv-progress-track-on-image` | `rgba(9,11,16,.75)` | piste posée sur une image (affiche, vignette) | accent contre piste sur image blanche 4,62 |
| `--cv-progress-buffer` | blanc `.45` | tampon du scrubber | — |
| `--cv-new` / `--cv-new-ink` | or / gold-ink | badge NOUVEAU (ajouté il y a moins de 14 jours) | 10,06 |
| `--cv-new-ep` / `--cv-new-ep-ink` | accent / accent-ink | « +3 ÉP. », « NOUVEL ÉP. », « À SUIVRE » (c'est « pour toi ») | 9,55 |
| `--cv-live` / `--cv-live-ink` | `#CC2B31` / blanc | fond du badge EN DIRECT | 5,31 |
| `--cv-live-text` | `#FF5A5F` | point et texte « direct » sur fond sombre | 6,45 sur bg · 4,84 sur s-3 |
| `--cv-danger` (+ `-ink` `#1A0505`, `-soft` `#2B181D`) | `#FF6B6B` | erreur de requête, action destructive | 7,09 sur bg ; sur soft 6,05 ; **blanc dessus INTERDIT (2,78)** |
| `--cv-warning` (+ `-ink` `#1F1206`, `-soft` `#2B2017`) | `#FF9F43` | hors ligne, disque absent, non téléchargé : **toujours avec l'icône `cloud_off`** | 9,65 sur bg ; sur soft 7,79 ; ink dessus 8,97 |
| `--cv-success` / `--cv-info` | = watched / = accent | toasts | — |
| `--cv-grad-jam` | `#FF6BA8` → `#A06BFF` | **Écoute à plusieurs (Jam) uniquement** | — |
| `--cv-ambient` | transparent par défaut | teinte dominante du backdrop d'une fiche, alpha ≤ .12, posée par le JS sur `<html>` | texte protégé par le scrim |

**Focus** : `--cv-focus-ring` `#FFFFFF` (19,68 sur bg), `--cv-focus-gap` = bg, `--cv-focus-glow` accent `.40`, `--cv-focus-gap-w` 2 dp, `--cv-focus-ring-w` 3 dp. Pourquoi blanc : le cyan sur une affiche claire tombe à 1,98:1 ; le blanc séparé par un écart sombre opaque reste visible sur n'importe quelle image.

**Contour sur image** : `--cv-image-outline` = `0 0 0 2px rgba(9,11,16,.72)` autour des badges et disques posés sur une affiche (8,18:1 contre une affiche blanche). `--cv-inner-outline` = filet intérieur blanc `.06` qui détache les affiches sombres du fond.

### 3.3 Accent personnalisable (web)

Le réglage existant (Paramètres › Apparence) est conservé : **4 préréglages validés + « Personnalisée »** protégée par une garde.

| Préréglage | accent | hover | pressed | soft | encre | accent/bg | accent/s-2 | encre/accent |
|---|---|---|---|---|---|---|---|---|
| **Cyan (défaut)** | `#4FC3FF` | `#7BD2FF` | `#43A6D9` | `#142836` | `#04121C` | 9,92 | 8,59 | 9,55 |
| Bleu | `#7AA7FF` | `#9BBDFF` | `#688ED9` | `#1B2436` | `#04121C` | 8,25 | 7,14 | 7,94 |
| Violet | `#A78BFA` | `#BDA8FB` | `#8E76D4` | `#221F35` | `#04121C` | 7,23 | 6,26 | 6,96 |
| Rose | `#FF7AB6` | `#FF9BC8` | `#D9689B` | `#301D2B` | `#04121C` | 8,16 | 7,07 | 7,86 |

- Vert, orange et jaune ne sont plus proposés : ils se confondent avec vu, avertissement et or. Une valeur stockée `#64c8ff` devient `#4FC3FF` ; une valeur stockée `#34d399`, `#fb923c` ou `#facc15` (anciens préréglages) devient `#4FC3FF` une seule fois.
- **Personnalisée** : la couleur est éclaircie jusqu'à **≥ 4,5:1 sur `--cv-surface-2`** ; si sa teinte tombe dans [130°, 170°], [20°, 55°] ou [340°, 15°], le panneau affiche « Cette couleur se confond avec un état (vu, nouveau, direct). » sans bloquer.
- L'APK n'a pas de réglage d'accent en v3 : `CvColors.accent` fait foi.
- Algorithme (web, copié tel quel dans `app.js`) :

```js
/* Accent → 6 jetons posés en style inline sur <html>. Même calcul pour les
   préréglages et « Personnalisée » (le préréglage Cyan redonne exactement
   les valeurs par défaut de tokens.css). */
function cvAccentTokens(hex) {
  const rgb = h => [1, 3, 5].map(i => parseInt(h.slice(i, i + 2), 16));
  const lin = c => { c /= 255; return c <= .04045 ? c / 12.92 : Math.pow((c + .055) / 1.055, 2.4); };
  const lum = ([r, g, b]) => .2126 * lin(r) + .7152 * lin(g) + .0722 * lin(b);
  const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); };
  const mix = (a, b, t) => a.map((v, i) => Math.round(v * (1 - t) + b[i] * t));
  const hexOf = c => "#" + c.map(v => v.toString(16).padStart(2, "0")).join("").toUpperCase();
  const S2 = [23, 28, 39], BG = [9, 11, 16], INK = [4, 18, 28], W = [255, 255, 255], K = [0, 0, 0];
  let a = rgb(/^#[0-9a-f]{6}$/i.test(hex || "") ? hex : "#4FC3FF");
  for (let i = 0; i < 20 && ratio(a, S2) < 4.5; i++) a = mix(a, W, .08);   // garde ≥ 4,5:1
  const ink = ratio(INK, a) >= ratio(W, a) ? INK : W;
  return {
    "--cv-accent": hexOf(a),
    "--cv-accent-hover": hexOf(mix(a, W, .25)),
    "--cv-accent-pressed": hexOf(mix(a, K, .15)),
    "--cv-accent-ink": hexOf(ink),
    "--cv-accent-soft": hexOf(mix(BG, a, .16)),
    "--cv-accent-rgb": a.join(", "),
  };
}
```

### 3.4 Typographie

**Famille** : Inter 4.1 (licence OFL), **embarquée**, aucune requête réseau.
- Web : `static_next/fonts/InterVariable.woff2` et `InterVariable-Italic.woff2` (release officielle rsms/inter 4.1, dossier `web/`), déclarées dans `static_next/css/fonts.css` (§10.2.2) avec `font-display: swap` et `<link rel="preload" as="font" type="font/woff2" crossorigin>`. `font-optical-sizing: auto` sur display, headline et numeral. Tant que le fichier n'est pas posé, **ne pas retirer Google Fonts** : `--cv-font` fonctionne avec les deux.
- APK : instances **statiques** (`extras/ttf/` de la release) dans `flutter_app/assets/fonts/` : famille `Inter` = `Inter-Regular` 400, `Inter-Medium` 500, `Inter-SemiBold` 600, `Inter-Bold` 700 ; famille `InterDisplay` = `InterDisplay-ExtraBold` 800 (display, headline) et `InterDisplay-Black` 900 (chiffre Top 10). `google_fonts` n'est retiré qu'une fois les fichiers présents (contrôle : `grep -r google_fonts lib/` vide).
- Repli : `system-ui, -apple-system, "Segoe UI", Roboto, "Noto Sans", "Noto Sans CJK SC", "Noto Sans CJK KR"` (titres musicaux russes, chinois, coréens). Mono : `ui-monospace, "Cascadia Mono", Consolas, "Roboto Mono"` (journaux admin).
- **Chiffres tabulaires** (`.cv-tnum`, `CvType.tabular`) pour les durées, le temps restant, le scrubber, les compteurs.
- **Graisses** : 400, 500, 600, 700 pour le texte ; 800 réservé à display et headline ; 900 réservé au chiffre du Top 10. Tout autre usage de 800-900 est INTERDIT.
- **Racine web inchangée** : `html { font-size: 14px }` reste (333 `font-size` en rem dans `style.css`) ; les jetons `--cv-fs-*` sont en dp, indépendants de la racine.

**Échelle** (taille en px CSS = dp)

| Rôle | Compact < 600 | Medium 600-1023 | Expanded ≥ 1024 | TV (dp) | Graisse | Interligne | Approche | Usage | Flutter `TextTheme` |
|---|---|---|---|---|---|---|---|---|---|
| `display` | 32 | 40 | clamp(40, 3,6vw, 60) | 48 | 800 | 1,05 | −0,02 em | titre de héros sans logo | `displayLarge`, `displayMedium` |
| `headline` | 26 | 30 | 34 | 36 | 800 | 1,15 | −0,015 em | titre de fiche, titre de page | `displaySmall`, `headlineLarge` |
| `title-lg` | 18 | 20 | 22 | 24 | 700 | 1,25 | −0,01 em | titre de rangée, de section, de dialogue | `headlineMedium/Small`, `titleLarge` |
| `title` | 16 | 16 | 17 | 20 | 700 | 1,3 | 0 | épisode, carte large, feuille, lecteur | `titleMedium` |
| `body` | 15 | 15 | 16 | 18 | 400 | 1,5 | 0 | synopsis (65 caractères max) | `bodyLarge` |
| `body-sm` | 13 | 13 | 14 | 16 | 500 | 1,4 | 0 | méta, lignes de liste | `bodyMedium` (couleur text-1) |
| `label` | 14 | 14 | 15 | 18 | 700 | 1,2 | +0,01 em | boutons, onglets, chips | `labelLarge`, `titleSmall` |
| `caption` | 12 | 12 | 12,5 | 15 | 500 | 1,35 | 0 | sous-titre de carte, temps restant | `bodySmall` (text-2) |
| `overline` | 11 | 11 | 12 | 14 | 700 | 1,3 | +0,12 em | kicker, EN CAPITALES | `labelSmall` (text-2) |
| `badge` | 11 | 11 | 11 | 13 | 700 | 1 | +0,04 em | badges, EN CAPITALES | — |
| `tab` | 11 | 12 | 12 | 15 | 600 | 1,2 | 0 | barre d'onglets, rail replié | `labelMedium` |
| `numeral` | 96 | 120 | 150 | 140 | 900 | 0,8 | −0,04 em | chiffre du Top 10 | — |
| `player-time` | 13 | 14 | 14 | 20 | 600 tnum | 1 | 0 | temps du lecteur | — |

- **Planchers** : 11 px sur téléphone, réservé aux capitales grasses (overline, badge, tab) ; 12 px ailleurs ; 13 dp sur TV ; 16 px pour tout champ de saisie mobile (sinon iOS zoome).
- Web : classes `.cv-t-display` … `.cv-t-player-time` (tokens.css) ou `font: var(--cv-type-*)` + `letter-spacing: var(--cv-ls-*)`. Capitales par `text-transform`, jamais dans la chaîne.
- APK : `CvType.body(f)` etc. ; `Theme.of(context).textTheme` est déjà `CvType.textTheme(f)`. Le `textScaler` est borné à 1,3 (§10.3.2).

### 3.5 Espacements (base 4)

Échelle : `--cv-sp-0` 0 · `-1` 4 · `-2` 8 · `-3` 12 · `-4` 16 · `-5` 20 · `-6` 24 · `-8` 32 · `-10` 40 · `-12` 48 · `-16` 64 · `-20` 80.

| Sémantique | Compact | Medium | Expanded ≥ 1024 | TV (dp) |
|---|---|---|---|---|
| `--cv-gutter` (marge de page = départ des rangées) | 16 | 32 | clamp(40, 3,5vw, 72) | 48 (+ zone sûre verticale 27) |
| `--cv-card-gap` (entre cartes) | 8 | 12 | 12 | 16 |
| `--cv-row-gap` (entre rangées) | 28 | 32 | 40 | 36 |
| `--cv-section-gap` (blocs de fiche) | 32 | 40 | 48 | 40 |
| `--cv-pad-inner` (cartes, feuilles, menus) | 16 | 16 | 20 | 24 |
| `--cv-row-head-gap` (titre de rangée → piste) | 8 | 8 | 12 | 12 |
| `--cv-track-pad-y` (réserve pour l'échelle de focus) | 12 | 12 | 12 | 20 |
| `--cv-list-row-h` (ligne de liste, de réglage) | 56 | 56 | 52 | 64 |
| `--cv-hit-min` (cible minimale) | 44 (APK 48) | 44 (APK 48) | 44 | 56 |

### 3.6 Rayons (6 valeurs au lieu de 29)

| Jeton | Valeur | Usage |
|---|---|---|
| `--cv-r-xs` | 4 | badges, extrémités de barres (2 pour une barre de 4) |
| `--cv-r-sm` | 8 | **affiches et vignettes 16:9** (`--cv-card-radius`, TV **10**) |
| `--cv-r-md` | 12 | boutons rectangulaires, champs, menus, toasts, lignes |
| `--cv-r-lg` | 16 | panneaux, mini-lecteur, cartes de réglages, **modale de fiche**, carte Épisode suivant |
| `--cv-r-xl` | 24 | feuilles (bord haut), dialogues |
| `--cv-r-pill` | 999 | chips, recherche, boutons icône ronds, pilule Passer |

Billboard, rangées, rail, topbar et barre d'onglets : **rayon 0** (collés aux bords).

### 3.7 Élévations

| Jeton | CSS | Flutter | Usage |
|---|---|---|---|
| `--cv-e0` | none | `CvShadows.e0` | cartes au repos (l'image suffit) |
| `--cv-e1` | `0 1px 2px rgba(0,0,0,.40)` | `CvShadows.e1` | boutons, badges sur image |
| `--cv-e2` | `0 8px 24px rgba(0,0,0,.45)` | `CvShadows.e2` | survol, focus, menus, toasts |
| `--cv-e3` | `0 24px 64px rgba(0,0,0,.60)` | `CvShadows.e3` | modales, feuilles, carte Épisode suivant |
| `--cv-sheen` | `inset 0 1px 0 rgba(255,255,255,.14)` | `CvColors.sheen` (filet haut) | reflet du verre, **conservé sur tout verre, vivant ou peint** |
| `--cv-e-focus` | écart + anneau + halo + e2 | `CvShadows.focusRing()` | focus des cartes (§7) |
| `--cv-e-focus-row` | `inset 3dp 0 0 0 #FFF` | barre blanche de 3 dp à gauche | focus des lignes |
| `--cv-e-focus-field` | `0 0 0 4dp rgba(accent,.20)` | bordure accent 2 | focus des champs |

⚠️ Flutter peint `boxShadow` dans l'ordre de la liste (le 1ᵉʳ est dessous) ; le CSS fait l'inverse.

### 3.8 Matériaux et flou

| Matériau | Recette web | Recette APK | Où | Où jamais |
|---|---|---|---|---|
| **Verre vivant** `.cv-glass` | fond `rgba(16,20,28,.78)` + `backdrop-filter: blur(20px) saturate(150%)` (feuilles : `.cv-glass--sheet`, 24 px) + bord `stroke-2` + `--cv-sheen` | `GlassBlur(sigma: 16)` pour la navigation, `20` pour le mini-lecteur, `24` pour les feuilles, rempli de `CvDecorations.glass()` | barre d'onglets, topbar **après défilement**, mini-lecteur téléphone, feuilles, menus, toasts | cartes, badges, boutons, rangées, rail, panneau de recherche, **tout ce qui est au-dessus d'une vidéo**, TV |
| **Verre peint** `.cv-painted` | `linear-gradient(160deg, #21242C, #151921)` + bord `stroke-1` + `--cv-sheen`, 0 flou | `CvDecorations.painted()` | boutons icône de fiche, cartes éditoriales (Mix du jour), rail TV, panneaux latéraux | — |
| **Plein** | `--cv-surface-1/2/3` | `CvDecorations.solid()` | listes, grilles, réglages, squelettes | — |
| **Lecteur** `.cv-player-surface` | `--cv-surface-player` + bord `stroke-1` | `CvDecorations.player()` | panneaux, carte Épisode suivant, menus du lecteur | — |

- **Budget** : au plus **2** surfaces floutées visibles en même temps (téléphone, web) ; **1** sur tablette ; **0** sur TV (`html.tv`, PerfMode forcé) ; **0 au-dessus d'une vidéo, en lecture comme en pause** ; **aucun flou plein écran** (modales : voile uni `--cv-veil` ; panneau de recherche : `--cv-surface-overlay`).
- **Sous une couche modale**, le verre de la coque passe au repli opaque pour ne pas dépasser le budget : web `body.cv-modal-open .cv-tabbar, body.cv-modal-open .cv-miniplayer, body.cv-modal-open .cv-topbar { background: var(--cv-surface-overlay); backdrop-filter: none; }` (classe posée à l'ouverture de toute feuille, modale ou panneau) ; APK : la coque teste `ModalRoute.of(context)?.isCurrent == false` et rend `CvDecorations.glassFallback()` sans `GlassBlur`.
- **Replis automatiques** (déjà dans `tokens.css`) : `@supports not (backdrop-filter)`, `prefers-reduced-transparency: reduce`, `html.perf`, `html.tv`, `.no-animations` → `--cv-surface-overlay` opaque, même bord et même reflet. APK : `GlassBlur` rend l'enfant sans flou en PerfMode ; remplir alors avec `CvDecorations.glassFallback()`.
- Arrière-plans flous (lecteur musique, chargement) : une image basse définition (w185 à w300) floutée **une seule fois** (`ImageFiltered` dans un `RepaintBoundary` ; web : `<img>` + `filter: blur(40px)`, jamais `backdrop-filter`). Ordre de grandeur : un `BackdropFilter` plein écran sigma 24 coûte 6 à 8 ms sur Mali-G31, la moitié d'une image.

### 3.9 Couches (web)

`--cv-z-base` 0 · `raised` 2 (carte survolée) · `sticky` 50 (barre de chips) · `rail` 100 · `topbar` 200 · `dropdown` 300 · `search` 400 · `rail-open` 450 (dépliée PAR-DESSUS la recherche) · `miniplayer` 500 · `tabbar` 550 · `modal` 600 · `toast` 700 · `player` 800 · `screensaver` 900. Tout `z-index` littéral d'un bloc réécrit est remplacé par un jeton (les `z-index: 1200 !important` des blocs LIQUID GLASS disparaissent avec eux).

### 3.10 Icônes et images

- Icônes : grille 24 ; web = SVG inline existants (trait 2) ; APK = `Icons.*_rounded`. Tailles `--cv-icon-sm/md/lg/xl` 16 / 20 / 24 / 32 ; rail TV 28 ; lecteur TV 32. Cible toujours ≥ `--cv-hit-min`. Aucun emoji dans l'interface.
- Images TMDB : affiche `w342` (densité ≤ 2,5) sinon `w500` ; still et backdrop de carte `w780` ; héros téléphone = **affiche** `w780` ; héros tablette, desktop, TV = backdrop `w1280` ; `original` seulement pour la fiche TV ; logo `w500` ; portrait `w185`. APK : `memCacheWidth = decodeCap(context, largeurLogique)` partout.

---

## 4. Mise en page et points de rupture

### 4.1 Points de rupture

| Classe | Largeur | Appareils | Navigation | Gouttière | Topbar |
|---|---|---|---|---|---|
| **compact** | < 600 | téléphone portrait | barre d'onglets en bas (64 + zone sûre) | 16 | 56 |
| **medium** | 600-1023 | tablette portrait, téléphone paysage | rail 80 | 32 | 64 |
| **expanded** | 1024-1439 | portable, tablette paysage | barre latérale 72 ↔ 240 (superposée) | clamp(40, 3,5vw, 72) | 64 |
| **large** | ≥ 1440 | grand écran | barre latérale, **épinglable** (`html.cv-rail-pinned`, pousse le contenu de 240) | idem | 64 |
| **TV** | détectée, **indépendante de la largeur** | Android TV, Google TV, box, PC branché sur une télé | rail focusable 72 ↔ 260 | 48 dp + zone sûre 27 dp | aucune |

APK : `CvFormat.phone` (< 600 dp), `CvFormat.tablet` (≥ 600 dp, y compris tablette paysage ≥ 1024), `CvFormat.tv`. L'APK n'a pas de colonne typographique « expanded » : une tablette ≥ 1024 dp garde les tailles tablette, seules la gouttière et les colonnes suivent la largeur.

### 4.2 Détection TV

- **APK** : `DeviceProfile` (responsive.dart) existe déjà (canal `cinevault/device` : UI_MODE_TYPE_TELEVISION ou FEATURE_LEANBACK, repli ≥ 1100 dp si le canal ne répond pas). **Ne pas le recréer.** Y ajouter `lowRam` (`ActivityManager.isLowRamDevice()`) côté `MainActivity.kt`. `CvFormat.resolve(width:, isTv: DeviceProfile.isTvFor(w, h))`.
- **Web** : `html.tv` si `?tv=1` (mémorisé dans `localStorage.cv_tv = "1"`, `?tv=0` l'annule), ou si le réglage Paramètres › Affichage › « Mode TV » vaut Activé, ou (réglage Auto) si l'UA correspond à `/Android TV|GoogleTV|AFT[A-Z]|BRAVIA|SMART-TV|SmartTV|Tizen|Web0S|HbbTV|CrKey/i`. **Jamais** par `(pointer: coarse)` ni par la largeur (faux positifs sur tablette). Script inline dans `<head>`, avant les feuilles de style :

```html
<script>
(function () { try {
  var q = new URLSearchParams(location.search).get("tv");
  if (q !== null) localStorage.setItem("cv_tv", q === "1" ? "1" : "0");
  var s = localStorage.getItem("cv_tv");
  var ua = /Android TV|GoogleTV|AFT[A-Z]|BRAVIA|SMART-TV|SmartTV|Tizen|Web0S|HbbTV|CrKey/i.test(navigator.userAgent);
  if (s === "1" || (s !== "0" && ua)) document.documentElement.classList.add("tv");
} catch (e) {} })();
</script>
```

`static_next/js/tv-nav.js` n'est chargé que si `html.tv` (injection dynamique d'un `<script>` à la fin de `app.js`).

### 4.3 Grille de cartes

Formule unique (web et APK) :

```
visible   = largeur − nav − gouttière          (la rangée déborde à droite)
affiche   = (visible − cols × écart) / (cols + 0,3)
paysage   = 2 × affiche + écart                 (téléphone : min(72 % de la largeur, 280))
Top 10    = affiche × 1,5
```

| Largeur | cols | nav | Affiche obtenue | Paysage |
|---|---|---|---|---|
| 360 / 390 / 412 | 3 | 0 | 97 / 106 / 113 | 259 / 280 / 280 |
| 600 → 719 | 3 | 80 | 137 → 173 | 2 × affiche + 12 |
| 720 → 1023 (768 : 141 ; 800 : 149) | 4 | 80 | 130 → 201 | 295 à 768 |
| 1024 → 1279 | 5 | 72 | 161 → 208 | — |
| 1280 → 1439 | 6 | 72 | 173 → 198 | 358 à 1280 |
| 1440 → 1759 | 7 | 72 | 169 → 211 | — |
| 1760 → 2199 | 8 | 72 | 184 → 236 | — |
| ≥ 2200 | 9 | 72 | ≥ 209 | — |
| **TV** (960 dp) | 5 | 72 | **143** | **303** |

- Densité « Taille des affiches » : `<html data-cv-density="compact|large">` ajoute ou retire une colonne (`--cv-density-delta`) ; APK : paramètre `densityDelta`.
- **Grilles** (catalogue, Ma liste, genre, recherche) : `grid-template-columns: repeat(var(--cv-grid-cols), minmax(0, 1fr))`, écarts `--cv-grid-gap-x` / `--cv-grid-gap-y` (20), largeur max `--cv-content-max` 1760. APK : `SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: CvSizes.cols(...))` et `mainAxisExtent` = hauteur d'affiche + 2 lignes de texte calculées avec le `textScaler`.
- **Conteneur non pleine largeur** (modale de fiche, panneau) : classe `.cv-cards-scope` + `--cv-row-visible: calc(var(--cv-modal-w) - var(--cv-gutter))` (et au besoin `--cv-cols`) sur le conteneur.
- Rangées **plein cadre** : `padding-inline: var(--cv-gutter)` et `scroll-padding-inline: var(--cv-gutter)` ; la première carte de **chaque** rangée tombe au pixel sur la gouttière.

### 4.4 Largeurs de contenu

- Billboard, héros de fiche, rangées : plein cadre, sans `max-width`.
- Texte long : `--cv-text-max` 65 caractères.
- Pages formulaire ou liste (Paramètres, Demandes, Idées) : `--cv-form-max` 960, alignées à gauche sur la gouttière.
- Fiche desktop : modale `--cv-modal-w` = min(1040, 94vw) ; contenu sous le héros en grille `minmax(0,2fr) minmax(280px,1fr)`, écart 48, max `--cv-detail-max` 1440 en page.
- Panneau de recherche : contenu max `--cv-search-panel-max` 1040, centré.

### 4.5 Gabarit de page (web)

- `.view` : `padding: 0 0 calc(var(--cv-tabbar-h) + var(--cv-safe-bottom) + var(--cv-miniplayer-h) + 24px)`. Les `padding-top: 88/90px !important` par id (bloc PREMIUM 2027) sont **supprimés**.
- Pages avec billboard (Accueil, Films, Séries, Musique) : le billboard passe **sous** la topbar transparente.
- Autres pages : `.cv-page-head` en tête (§6.18) avec `padding-top: calc(var(--cv-topbar-h) + 24px)`.
- TV : pas de topbar ; titre de page en `headline` dans la zone sûre (Accueil sans titre).

---

## 5. Navigation par format (coque)

### 5.1 Vue d'ensemble

| Format | Web | APK | Entrées |
|---|---|---|---|
| **Compact < 600** | `nav.cv-tabbar` bord à bord, en bas | `CvTabBar` bord à bord | **Accueil · Films · Séries · Musique · Plus** |
| **Medium 600-1023** | `#sidebar.cv-rail` 80, opaque | `CvRail(tablet)` 80 | Recherche, Accueil, Films, Séries, Musique, Ma liste, Plus ; en bas avatar et Paramètres |
| **Expanded, large ≥ 1024** | `#sidebar.cv-rail` 72 ↔ 240 superposée, épinglable ≥ 1440 | (tablette paysage : rail 80) | sections complètes (§5.5) |
| **TV** | `#sidebar.cv-rail` mode TV 72 ↔ 260 | `CvRail(tv)` 72 ↔ 260 | Profil (avatar), Recherche, Accueil, Films, Séries, Musique, Ma liste, Guide TV, Plus ; en bas Paramètres |

Un seul DOM web : `#sidebar` reste l'unique navigation ; `nav.cv-tabbar` est un second élément réservé au compact (les deux ne sont jamais visibles ensemble). « Scanner » et le compteur de titres **quittent la coque** (→ Paramètres › Admin › Bibliothèque). `#sources-list` et `#genres-list` quittent la barre latérale (genres → chips du catalogue ; sources → Admin › Stockage).

### 5.2 Barre d'onglets (compact) `nav.cv-tabbar` / `CvTabBar`

- **Anatomie** : bord à bord, collée en bas, hauteur 64 + `env(safe-area-inset-bottom)`, verre vivant (`.cv-glass`, bord haut `stroke-2` seulement, rayon 0), `z` tabbar. 5 onglets de largeur égale ; chacun = icône 24 au-dessus d'un libellé `tab` (11/600), cible pleine hauteur.
- **États** : inactif = icône contour + libellé `text-2` ; **actif** = pastille `accent-soft` 56 × 32 derrière l'icône (façon M3), icône pleine `accent`, libellé `text-1` (`aria-current="page"`) ; pressé = pastille `fill-2` ; focus clavier = anneau autour de la pastille.
- **Comportements** : toucher l'onglet actif remonte en haut de page (défilement 300 ms, instantané en mouvement réduit) ; badge de compteur (Demandes, Idées) 18 × 18 `accent` + `accent-ink` en haut à droite de l'icône de « Plus ».
- Le mini-lecteur (§5.8) se pose **juste au-dessus**, pleine largeur ; les toasts au-dessus des deux.
- APK : remplace `_FloatingGlassNav` (la pilule flottante disparaît : elle coûtait ~80 dp et se heurtait au mini-lecteur) ; `_phoneDest` devient Accueil, Films, Séries, Musique, **Plus** (Profil → Plus).

### 5.3 Feuille « Plus » `.cv-more-sheet` / `CvMoreSheet`

Feuille du bas (compact), menu déroulant ancré au rail (medium), panneau droit (TV). Lignes de 56 (TV 64) : icône 24 `text-2` + libellé `body` 600 `text-1` + compteur éventuel à droite. Groupes avec titre `overline` :

1. **Regarder** : Ma liste · Canal TV · TV en direct · Guide TV (APK) · Clips · YouTube · Téléchargements (APK)
2. **Communauté** : Demander un film · Boîte à idées · Communauté
3. **Compte** : Profil · Paramètres · Admin (si `is_admin`)

### 5.4 Rail tablette (medium) `#sidebar.cv-rail` / `CvRail(tablet)`

Largeur 80, `surface-1` **opaque** (aucun contenu ne passe dessous), bord droit `stroke-1`, rayon 0. Éléments 56 × 56 : icône 24 + libellé `tab` 12 dessous. Actif = pastille `accent-soft` 56 × 32 + icône `accent` + libellé `text-1`. Recherche en tête ouvre la page de recherche. Avatar 32 et Paramètres en bas.

### 5.5 Barre latérale desktop (expanded, large) `#sidebar.cv-rail`

- **Repliée** 72 (icônes 24 centrées, cibles 48, infobulle au survol) ; **dépliée** 240 **en superposition** (le contenu ne bouge pas) : au survol après `--cv-delay-rail-intent` 150 ms, au `:focus-within`, ou au clic sur ☰. Largeur animée 300 ms `ease-standard`, `--cv-e3`, libellés `body-sm` 600 en fondu de 120 ms avec 60 ms de retard. `z` rail-open quand dépliée.
- **Épinglée** (option ≥ 1440, réglage « Garder la barre latérale ouverte ») : `html.cv-rail-pinned`, le contenu se décale de 240.
- **Contenu** : logo « C » or 32 en tête (+ « CinéVault » `title` 700 déplié) ; **Principal** : Accueil, Films, Séries, Ma liste ; **Divertissement** : Canal TV, TV en direct, Musique, Clips, YouTube ; **Communauté** : Demander (+ badge), Idées (+ badge), Communauté ; **en bas** : Profil, Paramètres, Admin. Titres de section `overline` `text-3`, visibles déplié seulement ; séparateurs `stroke-1`.
- **États d'un élément** (`a.cv-rail__item`, `aria-current="page"`) : repos icône `text-2` ; survol fond `fill-1`, `text-1` (ni échelle, ni translation) ; actif fond `accent-soft`, icône `accent`, libellé `text-1` ; focus clavier = règle « ligne » (§7).
- Fond : `surface-1` opaque sur les pages, **dégradé `bg .85 → transparent`** au-dessus d'un billboard (le billboard passe dessous en mode replié).

### 5.6 Rail TV `CvRail(tv)` / `#sidebar.cv-rail` sous `html.tv`

- Replié 72 dp (icônes 28) quand le contenu a le focus ; **déplié 260 dp** quand le rail a le focus (← depuis la première colonne) : icône 28 + libellé `title` 20 ; largeur animée 300 ms ; voile `--cv-grad-row-edge-start` sur le contenu pendant le dépliage.
- **Opaque** (`surface-1` ou `.cv-painted`), jamais de flou.
- Élément **focalisé** = pastille blanche pleine (`cta`), icône et texte `cta-ink` ; élément **actif non focalisé** = barre `accent` 4 × 24 à gauche + icône `text-1`.
- OK sur un élément change de vue et **rend le focus au contenu** (1ʳᵉ carte ou élément mémorisé).

### 5.7 Barre du haut `#topbar.cv-topbar` / `CvTopBar`

- **Compact** : 56, pleine largeur, rayon 0, marge 0. Transparente sur le héros (dégradé `--cv-grad-hero-top` dessous), puis **verre vivant** après 24 px de défilement (`.is-scrolled`, posée par un IntersectionObserver sur une sentinelle) ; **masquée à la descente** (`translateY(-100%)` 200 ms) et réaffichée à la remontée. Contenu : logo « C » 28 (Accueil) ou titre de vue `title-lg` ; à droite recherche 44, Cast (APK), avatar 32.
- **Medium, expanded** : 64, même comportement transparent → verre ; titre de vue `title-lg` à gauche (masqué sur l'Accueil) ; bouton retour 40 seulement si la pile de sous-pages n'est pas vide ; au centre (≥ 1024) le champ de recherche 360 → 520 au focus ; à droite Surprise (icône shuffle 40, infobulle), avatar 36.
- **TV** : aucune topbar.
- APK : `CvTopBar` généralise la barre d'accueil actuelle ; les écrans poussés gardent `AppBar` (thème : fond `bg`, puis `surface-overlay` quand du contenu passe dessous).

### 5.8 Mini-lecteur `.cv-miniplayer` / `CvMiniPlayer`

Un seul à la fois (musique ou vidéo minimisée). Hauteur 64, pochette 48 (`r-sm`), titre `body-sm` 600 + artiste `caption`, lecture/pause 44, suivant 44, barre de progression 2 en haut (accent). Téléphone : collé au-dessus de la barre d'onglets, **verre vivant** sigma 20 (compte dans le budget : avec la barre d'onglets = 2). Tablette et desktop : ancré en bas du contenu, **opaque** `surface-1`, rayon `r-lg`. TV : pilule en bas à droite, focusable (↓ depuis la dernière rangée), OK = plein écran. Toucher = plein écran ; glisser ←/→ = titre précédent/suivant (APK).

### 5.9 Ordre des rangées de l'Accueil (web et APK identiques)

Billboard → Reprendre (paysage) → Nouveaux épisodes → Nouveautés → Ma liste → Parce que tu as regardé X (2 max) → Top 10 de la semaine → Tendances dans ta biblio → 4 à 6 genres (tirage quotidien déterministe, dédoublonnés) → En direct → À demander (dernier). Une rangée vide n'est **jamais** rendue. Le Bilan ne s'ouvre plus tout seul : carte de 88 en tête de l'Accueil (« Ton bilan est prêt » + [Voir] secondaire + ✕).

---

## 6. Composants : anatomie et états

États standard (chaque composant les définit tous) : **repos · survol** (`(hover:hover) and (pointer:fine)` seulement) **· focus** (§7) **· pressé · désactivé · chargement · vide · erreur**. Toutes les transitions : `--cv-dur-fast` `--cv-ease-standard` sauf mention.

### 6.1 Boutons `.cv-btn` / `CvButton`, `CvButtonStyles`

| Variante | Web | APK | Repos | Survol | Pressé | Focus clavier | Focus TV | Désactivé | Chargement |
|---|---|---|---|---|---|---|---|---|---|
| **Lecture** | `.cv-btn--play` | `CvButton.play` · `FilledButton` | fond `cta`, encre `cta-ink` | `cta-hover` | `cta-pressed` + échelle .97 | anneau + 1.04 | anneau + 1.06 | fond `cta-disabled`, encre `text-disabled`, `aria-disabled`, **raison visible** (« Indisponible · disque hors ligne ») | spinner 18 encre à la place de l'icône, largeur figée, `aria-busy` |
| **Secondaire** | `.cv-btn--secondary` | `CvButton.secondary` · `OutlinedButton` | `fill-2` + bord `stroke-2` + `sheen`, texte `text-1` | `fill-3` | `fill-3` + .97 | anneau + 1.04 | **inversion** : fond `cta`, encre `cta-ink`, 1.06 | opacité .38 | idem |
| **Accent** | `.cv-btn--accent` | `CvButton.accent` · `ElevatedButton` | fond `accent`, encre `accent-ink` | `accent-hover` | `accent-pressed` | anneau + 1.04 | anneau + 1.06 | .38 | idem |
| **Fantôme** | `.cv-btn--ghost` | `CvButton.ghost` · `TextButton` | transparent, `text-2` | `fill-1`, `text-1` | .97 | anneau | inversion | .38 | — |
| **Danger** | `.cv-btn--danger` | `CvButton.danger` | transparent, texte `danger`, bord `stroke-2` | `danger-soft` | .97 | anneau | anneau + `danger-soft` | .38 | — |
| **Icône ronde** | `.cv-iconbtn` | `CvIconButton` (`CvButtonStyles.iconRound`) | fond `surface-1` (web : dégradé `.cv-painted`), bord `stroke-2`, icône `text-1` | `surface-3` | .94 | anneau + 1.04 | inversion + 1.06 | .38 | anneau de progression 2 `accent` (téléchargement) |
| **Icône nue** | `.cv-iconbtn--bare` | `IconButton` (thème) | transparent, `text-1`, ombre `0 1px 8px rgba(0,0,0,.6)` sur image | `fill-2` | .94 | anneau | inversion | .35 | — |
| **Bascule** (Ma liste, Vu) | `.cv-iconbtn[aria-pressed]` | `CvIconButton(toggled:)` | icône contour « + » / « ✓ » | — | — | — | — | — | activé = icône pleine `accent` (Ma liste) ou `watched` (Vu) + toast « Annuler » |

- **Tailles** (hauteur × padding horizontal) : `--sm` 36 × 14 (outils desktop) · défaut **44 × 20** · `--lg` **52 × 24** (CTA de fiche et de billboard sur mobile) · TV **56 × 28** pour toutes. Icône ronde 40 / 44 / **48** (fiche) / 56 TV. Rayon `r-md` (rectangulaire), `r-pill` (icône). Libellé `label` ; icône 20 (TV 24) à 8 du libellé.
- Largeur minimale du bouton Lecture : 148 (billboard), 180 (fiche desktop) ; **pleine largeur** sur la fiche mobile.
- **Règles** : un seul bouton Lecture par écran ; aucun bouton en or ; tout bouton icône a `aria-label` et infobulle ; un bouton désactivé dit pourquoi.
- APK : `AccentButton(filled: true)` devient un adaptateur de `CvButton.play`, `filled: false` de `CvButton.secondary` (même signature).

### 6.2 Carte affiche 2:3 `.cv-card` / `PosterCard`

```
┌─────────────────────┐  A  haut-gauche (inset 6, TV 8) : 1 badge au repos, priorité
│[NOUVEAU]       [4K] │     INDISPONIBLE/NON TÉLÉCHARGÉ > NOUVEAU > +N ÉP./NOUVEL ÉP. > TOP n
│                     │  B  haut-droite : 4K > HDR/DV — au survol, au focus et sur la fiche SEULEMENT
│       affiche       │
│                     │  C  bas-droite (inset 6) : disque VU `--cv-watched-d` 22 (TV 26),
│▔▔▔▔▔▔▔▔▔░░░░░░  (✓) │     vert + coche `watched-ink` 14, contour `--cv-image-outline`
└─────────────────────┘  D  bas (inset 6, bas 6) : barre 4, piste `progress-track-on-image`,
 Titre (1 ligne)            remplissage accent, si 2 % < p < 92 % et non terminé (C4)
 2014 · Film | Reste 42 min (grille seulement)
```

- **Balisage** : `<div class="cv-card" data-id="ID">` > `<a class="cv-card__link" href="#/film/ID" aria-label="Interstellar, 2014, film, en cours, reste 42 min" data-nav-row="R" data-nav-col="C" data-focus-id="card-ID" tabindex="0|-1">` > [`.cv-card__art` (`<img loading="lazy" decoding="async">`, fond `surface-2`, rayon `--cv-card-radius`, filet `--cv-inner-outline` posé par un `::after`) contenant `.cv-card__badge-a`, `.cv-card__badge-b`, `.cv-card__watched`, `.cv-card__progress` (`style="--p:.42"`, rendu en `transform: scaleX(var(--p))`)] + `.cv-card__title` + `.cv-card__meta` `</a>` + `.cv-card__actions` (**frère** du lien, posé sur le bas de l'image ; 3 `<button tabindex="-1" aria-label>`). Jamais de bouton dans un lien (HTML invalide).
- **L'anneau de focus entoure l'image, pas le texte** : `.cv-card__link:focus-visible { outline: none } .cv-card__link:focus-visible .cv-card__art { box-shadow: var(--cv-e-focus); scale: var(--cv-scale-focus-card); }` (mêmes jetons que `.cv-focus-card`, réservée aux cartes sans texte dessous). APK : `CvFocusable` n'enveloppe que l'image.
- **Largeur** : `--cv-poster-w` (rangée) ou colonne de grille.
- **Titre sous l'affiche** : **grilles et recherche** : titre `body-sm` 600 `text-1` sur 2 lignes + méta `caption` `text-3` (« 2014 · Film ») ou « Reste 42 min » en `accent` tnum. **Rangées sur appareil tactile** (`(hover: none)`, APK téléphone et tablette) : titre seul, 1 ligne, `caption` 600 `text-2`. **Rangées desktop** : aucun titre au repos ; il apparaît dans les actions rapides au survol et au focus. **TV** : jamais sous la carte ; il vit dans la zone d'info (billboard dynamique ou légende, §6.9).

| État | Rendu |
|---|---|
| Repos | `e0`, filet intérieur |
| Survol (desktop) | à 0 ms : échelle `--cv-scale-hover-card` 1.04, `e2`, image `brightness(1.06)`, `z` raised ; **après 600 ms** : bandeau d'actions rapides en bas (`--cv-grad-card`) = titre `label` 1 ligne + [▶ rond blanc 32] [+ Ma liste 32] [✓ Vu 32]. **Pas de carte agrandie** qui masque la rangée voisine |
| Focus | anneau + halo + `e2` + échelle 1.06 (TV 1.08) sur l'image ; au clavier les actions rapides ne prennent **pas** le focus (une tabulation par rangée) : Maj+F10 ou la touche Menu ouvre le menu contextuel (Lecture, Ma liste, Vu, Voir la fiche) |
| Pressé | .97 (80 ms) |
| Vu | disque C ; option Paramètres « Estomper les titres vus » (désactivée par défaut) = image `brightness(.7)` (`.is-dimmed`) |
| En cours | barre D |
| Indisponible (disque absent, C2 `unreadable/missing`) | image `grayscale(1)` opacité .55, badge A « INDISPONIBLE » (warning, icône) ; **reste focusable**, ouvre la fiche qui explique (`.is-unavailable`) |
| Non téléchargé (APK hors ligne) | idem, badge « NON TÉLÉCHARGÉ » |
| Chargement | bloc `.cv-skel` au ratio exact tant que l'image n'est pas décodée, puis fondu 200 ms ; en grille 2 barres (70 % × 12, 40 % × 10) |
| Image absente | dégradé 2 teintes tiré du hash du titre (t1 = hash mod 360, t2 = t1 + 40, saturation 35 %, luminosité 18 % → 26 %) + titre centré `label` 700 `text-1` (3 lignes max) + « C » or à 16 % d'opacité, 24 px, en bas à droite. Jamais l'icône de pellicule grise |
| Vide | une rangée ou une grille vide n'est jamais rendue |

- **Top 10** `.cv-card--top10` / `TopTenCard` : cellule `--cv-top10-w` ; chiffre `numeral` (SVG `<text>` web, `CustomPaint` APK) haut de 100 % de l'affiche, **contour** 3 (TV 4) en dégradé vertical `gold-hi → gold`, remplissage `bg`, derrière l'affiche qui est collée à droite et recouvre 12 % du chiffre. L'anneau de focus n'entoure que l'affiche. Pas de médailles.
- **Carte « Voir tout » TV** `.cv-card--more` : dernière carte de chaque rangée sur TV, taille d'une affiche, `surface-2`, texte `title` « Voir les 124 titres » centré, icône flèche 28.

### 6.3 Carte paysage 16:9 `.cv-card--landscape` / `LandscapeCard`

- **Anatomie** : image 16:9 (`--cv-landscape-w`, still d'épisode `w780`, sinon backdrop `w780`), rayon `--cv-card-radius` ; barre **4 pleine largeur collée au bord bas de l'image** (piste `progress-track-on-image`) ; badge A (« NOUVEL ÉP. », « PROCHAIN ÉP. » en `new-ep` ; « EN DIRECT » en `live`). **Sous l'image** (écart 8) : ligne 1 = titre de série ou de film `title` 1 ligne `text-1` ; ligne 2 = `caption` `text-2` « S2 · É5 · Titre de l'épisode » + à droite « **Reste 18 min** » `accent` tnum. Le temps s'exprime **toujours** en temps restant, jamais en pourcentage.
- **Survol / focus** : disque de lecture 48 (TV 56) centré, fond `rgba(9,11,16,.55)`, bordure 2 blanche ; desktop : ⋯ 32 en haut à droite au survol ; téléphone : ⋯ 32 (cible 44) toujours visible à droite de la ligne 1 ; TV : touche Menu ou OK long.
- **Menu ⋯** : Reprendre · Recommencer · Voir la fiche · Marquer vu · Retirer de « Reprendre » · Envoyer sur un écran.
- **États** : chargement (bloc 16:9 + 2 barres 60 % × 14 et 40 % × 12) ; terminé (C4) → la carte quitte Reprendre et l'épisode suivant (C5) prend sa place avec « PROCHAIN ÉP. » ; indisponible comme §6.2.
- **Variante chaîne** (Canal, Direct) : badge EN DIRECT, ligne 2 « 18:54 – 21:28 · reste 42 min », la barre montre la position dans le programme.

### 6.4 Tuile carrée et cercle

- **Tuile musique** `.cv-card--tile` / `SquareTile` : carré `--cv-tile-w` (140 / 164 / 180 / 200 TV), `r-sm` ; titre `label` 1 ligne + sous-titre `caption` `text-2` 1 ligne dessous ; bouton lecture rond blanc 40 en bas à droite **au survol ET au focus** ; mêmes états que l'affiche.
- **Cercle** (acteur, artiste, profil) `.cv-card--person` / `PersonCircle` : diamètre `--cv-person-d` (72 / 88 / 88 / 112 TV), portrait `w185` ; nom `body-sm` 600 (2 lignes max), rôle `caption` `text-3` ; focus = anneau circulaire + 1.06 ; image absente = initiales sur couleur tirée du hash.

### 6.5 Badges `.cv-badge--*` / `CvBadge(kind)`

Hauteur `--cv-badge-h` (18 / 20 / 20 / 24 TV), padding 0 6, `r-xs`, police `badge` (capitales). Sur une image : `--cv-image-outline` en plus.

| Kind | Fond | Texte | Contraste | Où |
|---|---|---|---|---|
| `new` NOUVEAU | or | gold-ink | 10,06 | affiche A (ajout < 14 j), rangée Nouveautés |
| `new-ep` +3 ÉP. / NOUVEL ÉP. / À SUIVRE / PROCHAIN ÉP. | accent | accent-ink | 9,55 | affiche série A, carte paysage, épisode |
| `top` TOP 3 | gold-soft, bord or 1 | or | 8,48 | affiche A (hors rangée Top 10) |
| `watched` disque | vert | coche watched-ink | 10,09 | affiche C, vignette d'épisode |
| `watched` texte « VU » | watched-soft | vert | 8,74 | fiche, ligne d'épisode |
| `progress` EN COURS | accent-soft | accent | 7,63 | fiche, épisode, panneau Épisodes |
| `tech` 4K · HDR · DV · ATMOS · 5.1 · VF · VOSTFR | `rgba(9,11,16,.72)`, bord `stroke-3` | text-1 | ≥ 9,29 même sur image blanche | affiche B (4K > HDR), méta de fiche (tous) |
| `rating` 12+ · 16+ | transparent, bord 1 `text-2` | text-1 | 18,02 | méta de héros et de fiche |
| `live` EN DIRECT | `#CC2B31` + point blanc 6 | blanc | 5,31 | Direct, Canal, Guide |
| `unavailable` INDISPONIBLE · `offline` HORS LIGNE · `not-downloaded` NON TÉLÉCHARGÉ | warning-soft, bord warning 1 | warning + **icône `cloud_off` 12 (TV 16)** | 7,79 | affiche A, fiche, épisode |
| `request` ⊕ DEMANDER | accent-soft | accent + icône ⊕ | 7,63 | titres similaires absents de la biblio |
| Note ★ 7,6 | **pas de pastille** : étoile or 12 + valeur `text-1` | — | — | méta de héros et de fiche |

« 1080p » et « 720p » ne s'affichent plus en pastille : seulement en texte dans la ligne « Fichier » de la fiche. Deux badges au maximum sur une affiche (A et B), plus C et D.

### 6.6 Chips et sélection unique

**Chip de filtre (multi-sélection)** `.cv-chip` / `CvChip` : hauteur `--cv-chip-h` 36 (TV 44 ; téléphone : 32 visibles, cible 44 via `::after`), padding 0 14, `r-pill`, `label`.

| État | Rendu |
|---|---|
| Repos | `surface-2` + bord `stroke-1`, texte `text-2` |
| Survol | `surface-3`, `text-1` |
| **Sélectionné** (`aria-pressed="true"`) | `accent-soft` + bord accent 55 % (3,52:1) + **coche 16 `accent` en tête** + texte `text-1` |
| Focus | anneau + 1.04 ; TV : inversion blanche + 1.06 (la coche reste visible) |
| Pressé / désactivé | .97 / .38 |
| Supprimable | « Action ✕ » : ✕ 16 dans une cible 32, `aria-label="Retirer le filtre Action"` |
| Chargement | pilules `.cv-skel` de 72 à 110 × 36 |

**Sélection unique** `.cv-seg` + `.cv-seg__item[aria-selected="true"]` / `CvSegmented` (`CvButtonStyles.segmented`) : mêmes dimensions ; l'élément actif = **fond `cta` blanc + encre `cta-ink`** (19,7:1), les autres `surface-2` `text-2`. `role="tablist"` (ou `radiogroup`), roving tabindex. Usages : Accueil | Parcourir, saisons, périodes du Bilan, onglets de Profil et d'Admin. Règle à l'œil : **blanc = où je suis, cyan = ce que je filtre**.

**Barre de chips** `.cv-chipbar` : collante sous la topbar (`top: var(--cv-topbar-h)`, `z` sticky), fond `--cv-grad-chipbar` **sans flou**, défilement horizontal sans barre avec fondu de 24 à droite. Au-delà de 8 genres, dernière chip « Tous les genres ▾ » (menu). Les filtres actifs se résument en chips supprimables. « Trouve mon film » redevient une chip normale (le fond violet sort du système).

### 6.7 Rangée `.cv-row` / `CvRow`

- **Balisage** : `<section class="cv-row" role="region" aria-labelledby="row-ID-t" data-nav-row="R">` > `.cv-row__head` (`h2.cv-row__title` `title-lg` + `.cv-row__count` `caption` `text-3` facultatif + `a.cv-row__more` « Tout voir › » `label` `text-2`) > `.cv-row__track`.
- **Piste** : `display:grid; grid-auto-flow:column; grid-auto-columns:var(--cv-poster-w)` (paysage : `--cv-landscape-w`, Top 10 : `--cv-top10-w`) ; `gap: var(--cv-card-gap)` ; `overflow-x:auto; overscroll-behavior-x:contain; scroll-snap-type:x mandatory; scroll-padding-inline:var(--cv-gutter)` ; `padding: var(--cv-track-pad-y) var(--cv-gutter)` ; barre de défilement masquée (`.cv-no-scrollbar`) ; enfants `scroll-snap-align:start`. APK : `ListView.builder` horizontal, `clipBehavior: Clip.none`, `padding` vertical `CvSpace.trackPadY(f)`, `FocusTraversalGroup`, `PageStorageKey` (mémoire de colonne), `RepaintBoundary` par carte, `Selector` sur sa tranche d'`AppState`.
- **« Tout voir »** : révélé au survol ou au focus de la rangée sur desktop (accent au survol, translateX 0 → 4 en 200 ms), toujours visible sur tactile ; sur TV il devient la dernière carte (`.cv-card--more`). Aucune icône devant le titre (on retire les `row-icon`).
- **Flèches** `.cv-row__arrow--prev|--next` (`(hover:hover) and (pointer:fine)` seulement) : bandes de la hauteur des cartes, largeur = gouttière, fond `--cv-grad-row-edge-start/end`, chevron 28 `text-1` ; visibles au survol ou au `:focus-within` de la rangée, masquées en butée (sentinelles IntersectionObserver) ; clic = défilement de `clientWidth − 2 × gouttière`, `smooth` (instantané en mouvement réduit) ; `aria-hidden="true"`, `tabindex="-1"` (le clavier déplace le focus, pas la page).
- **Entrée** : seulement les 3 premières rangées au premier affichage, `cv-rise-in` 300 ms, décalage 40 ms, plafond 200 ms.
- **Première rangée** (≥ 1024 uniquement) : remonte sur le billboard de `clamp(40px, 8vw, 120px)` (`margin-top` négatif, `z` raised).
- **États** : chargement = barre de titre 160 × 20 + `cols + 1` cartes squelettes ; vide = non rendue ; erreur = non rendue, et si **toutes** les rangées échouent, un seul `CvError` plein écran.

### 6.8 Grille de catalogue `.cv-grid`

En-tête `.cv-page-head` : titre `headline` + « 1 597 titres » `body-sm` `text-3` + [Trier ▾] + [Filtres] (panneau latéral 360 desktop, feuille compact, panneau droit TV : Année min-max, Note ≥, Qualité, Vu / Non vu / En cours, Tri A-Z, Ajout récent, Note, Année). Cartes `.cv-card.cv-card--grid` (titre + méta visibles). `content-visibility:auto; contain-intrinsic-size: var(--cv-poster-w) calc(var(--cv-poster-w) * 1.5 + 48px)`. Vide filtré : `CvEmpty` « Aucun film pour ces filtres » + [Effacer les filtres]. Le mur de bulles devient une option (jamais pour une recherche).

### 6.9 Billboard `.cv-billboard` / `CvBillboard`

Un seul composant pour l'Accueil (`buildHero`) et les catalogues (`buildBillboard`, `.billb`).

| | Compact | Medium | Expanded | TV |
|---|---|---|---|---|
| Image | **affiche** `w780` (`object-position: top`) | backdrop `w1280` | backdrop `w1280` | backdrop `w1280` décodé en 1280 |
| Hauteur `--cv-billboard-h` | min(70svh, 560) | 60vh | min(56,25vw, 80vh) | 58 % → **36 %** quand le focus descend |
| Texte | centré en bas, largeur 88 % | bas-gauche, max 60 % | bas-gauche à la gouttière, `bottom: clamp(88px, 10vw, 160px)`, max 560 | colonne gauche 42 % dans la zone sûre |
| Dégradés | bas | bas + gauche | bas + gauche + haut | gauche + bas |
| Logo TMDB (max-height) | 80 | 100 | 120 | 110 |

- **Couches** : 2 `<img>` en fondu enchaîné `--cv-dur-hero` 450 ms → vidéo facultative → dégradés → contenu → contrôles. Plein cadre, **aucune marge, aucun rayon, aucune bordure** ; passe sous la topbar.
- **Contenu** : kicker `overline` **or** (« À LA UNE · FILM », « NOUVEAUTÉ », « N° 2 CETTE SEMAINE ») → logo TMDB (`/images?include_image_language=fr,en,null`) sinon titre `display` (2 lignes) → méta en texte `body-sm` `text-2` « 2017 · ★ 7,6 · 2 h 44 » + badges `rating`, `tech` → synopsis `body` `text-2` 3 lignes (masqué en compact) → actions.
- **Actions** : [▶ Lecture | Reprendre · reste 42 min] (`--play`, `--lg` en compact) + [+ Ma liste] (bascule ronde) + [ⓘ Plus d'infos] (`--secondary`, icône seule en compact). Compact : grille `1fr 52px 52px`, écart 8.
- **Contrôles** (bas-droite, sur la ligne des boutons) : son 44 (seulement si une vidéo joue, `aria-pressed`) ; pagination = barres 24 × 3, l'active 40 × 3 remplie linéairement sur 8 s (`cv-fill`), cibles 24, `aria-label="Diapo 2 sur 6"`, `aria-current`.
- **Comportement** : 6 à 8 titres (films et séries, pondérés : récents non vus, bien notés) ; rotation toutes les **8 s**, en pause au survol, au `:focus-within`, onglet caché, recherche ou modale ouverte, glisser, visible à moins de 50 %, mouvement réduit. Bande-annonce muette après 2,5 s **sur desktop seulement** (jamais mobile ni TV), `<video>` de préférence, sinon iframe recadrée `scale(1.18)` pour masquer le titre YouTube ; retour à l'image en fondu de 450 ms. Ken Burns ≤ 1,04 sur 20 s (desktop, hors mouvement réduit et PerfMode).
- **TV dynamique** : focus initial sur Lecture ; **←/→ sur les boutons ne changent PAS de diapo** ; pas de rotation tant que le billboard a le focus. Quand le focus descend dans les rangées : le billboard se réduit à 36 % en 300 ms `ease-inout` et **suit la carte focalisée** (backdrop, logo ou titre, méta, synopsis 2 lignes ; debounce 250 ms, fondu 300 ms) : c'est la **zone d'info unique** de l'écran. ↑ depuis la 1ʳᵉ rangée le fait revenir à 58 % avec le focus sur Lecture.
- **États** : chargement = squelette (bloc `surface-1`, kicker 80 × 10, titre 60 % × 48, 2 lignes, 2 boutons 148 × 52) ; erreur ou aucun backdrop = billboard masqué, les rangées remontent sous la topbar ; 1 seul titre = pas de pagination ; titre illisible (C2) exclu du tirage.

### 6.10 Fiche (film) `.cv-detail` / `DetailScaffold`

**Conteneur**

| Format | Forme |
|---|---|
| Expanded ≥ 1024 | **modale** `#detail-overlay` : `role="dialog" aria-modal="true" aria-labelledby`, largeur `--cv-modal-w`, top 32, rayon `r-lg`, fond `bg`, `e3`, voile `--cv-veil` **sans flou**, `inert` sur `#main`. Entrée : voile en fondu 200 ms puis carte translateY(24 → 0) + fondu 300 ms `ease-standard` ; sortie 200 ms `ease-exit`. ✕ 40 (verre peint) en haut à droite. Route `#/film/:id` (`#/serie/:clé`) : lien partageable, Retour du navigateur ferme |
| Compact, medium | **page** plein écran (`inset:0`, rayon 0) ; barre fixe 56 : ← retour 44 à gauche, titre qui apparaît en fondu de t = 0,6 à 1 du défilement, fond `surface-overlay` |
| TV | page plein écran ; backdrop plein cadre ; colonne gauche 42 % ; **focus initial sur le CTA** ; ↓ fait apparaître des onglets « Épisodes · Similaires · Détails » et réduit le héros à 35 % ; les rangées défilent sans que la page saute |
| APK | route plein écran (transition du thème) ; `Hero(tag: tmdbId)` sur l'affiche depuis le catalogue (téléphone, tablette) |

**Anatomie (ordre)**

1. **Héros** `.cv-detail__hero` : backdrop (`w780` compact, `w1280` medium/expanded, `original` TV), dégradés bas + gauche + **teinte d'ambiance** (`--cv-grad-hero-ambient`, couleur dominante ≤ 12 %) ; hauteur `--cv-detail-hero-h`. **Pas d'affiche flottante** (affiche seulement s'il n'y a aucun backdrop). Bande-annonce : desktop en `<video>` muette ou iframe recadrée ; **compact : au tap seulement, en plein écran** (l'iframe ne remplace plus la fiche). Son 40 en bas à droite seulement si une vidéo joue.
2. **Bloc titre** `.cv-detail__titleblock` (posé sur le héros, max 560) : logo (max-h 96 / 120 / 140 / 120 TV) ou titre `headline` ; titre original `body-sm` `text-2` s'il diffère ; **ligne de méta unique** `body-sm` `text-2` « 2011 · 1 h 57 · [12+] · ★ 6,5 » + badges `tech` (4K, HDR, 5.1, VF, VOSTFR).
3. **Ligne d'état personnelle** `.cv-detail__status` / `PersonalStatusLine` (remplace la carte « Mon activité ») : pas vu = rien ; **en cours** = barre 4 × 240 (piste `progress-track`) + « Reste 42 min · vu à 63 % » `caption` `accent` ; **vu** = badge « VU » + « Vu le 12 mars 2026 · 2 fois » `body-sm` `text-2`, cliquable → feuille d'historique.
4. **CTA** `.cv-detail__cta` : [▶ Lecture] / [▶ Reprendre · reste 42 min] / [↻ Revoir] (C4) ; en reprise seulement, [↺ Depuis le début] secondaire. Compact : pleine largeur `--lg`.
5. **Actions** `.cv-detail__actions` / `ActionRow` : boutons icône ronds 48 (TV 56) avec légende `caption` 12 dessous : Ma liste · Vu · Bande-annonce (**masqué s'il n'y en a pas**) · Télécharger (APK : anneau de progression puis ✓) · Envoyer / Partager · ⋯ (Bande originale, Infos techniques, Signaler, Corriger la correspondance si admin). Compact : grille de 5 colonnes égales.
6. **Synopsis** `body`, 65 caractères, 4 lignes + « Plus » qui ouvre une **feuille** avec le texte complet (jamais de dépliage en place).
7. **Faits** `.cv-detail__facts` / `FactsList` : `<dl>` **sans carte ni verre** ; `dt` `caption` `text-3`, `dd` `body-sm` `text-1`, séparateur `stroke-1`. Réalisation · Scénario · Genres (chips-liens) · Studio · Pays · Sortie · **Audio** (FR 5.1 · EN 5.1 Atmos) · **Sous-titres** (FR · FR forcés · EN) · **Fichier** (2160p HDR10 · HEVC · 18,4 Go ; chemin réservé aux admins). Chaque information n'apparaît qu'une fois ; une valeur inconnue fait disparaître sa ligne.
8. **Distribution** : rangée de cercles (§6.4).
9. **Notes** : 3 tuiles max (TMDB, Rotten Tomatoes, public), logo 16 + valeur `headline`.
10. **Saga**, puis **Titres similaires** : possédés d'abord ; absents avec badge `request`.
11. **Informations techniques** (admin, repliable) : fichier, emplacement, poids, codec, résolution.

**Disposition** : expanded = héros puis grille 2fr / 1fr, écart 48 (gauche : synopsis, distribution ; droite : faits) ; medium = 60 % / 40 % ; compact = une colonne : CTA, actions, synopsis, distribution, onglets [Détails | Similaires].

**États** : chargement = squelette alimenté par ce qui est déjà connu (titre, affiche, backdrop passés par la carte : affichés **tout de suite**, `view-transition-name` web, `Hero` APK), blocs inconnus en barres, fondu 200 ms ; erreur = `CvError` « Impossible de charger cette fiche » [Réessayer] [Retour] ; **fichier illisible** (C2) = bandeau `warning-soft` avec icône « Indisponible · le disque qui contient ce fichier ne répond pas » + CTA désactivé + [Signaler] ; aucune bande-annonce = bouton absent.

### 6.11 Fiche série : À suivre, saisons, épisodes

Web hors TV : présentation « Cinéma panoramique » choisie le 16 octobre 2026, dans `series-panorama.css`, à l'intérieur d'une **fenêtre comme la fiche film** (correction demandée le même jour). À partir de 1024 px : cadre centré de 1040 dp maximum / 94 vw, mêmes marges, voile, ombre et coins que le film ; navigation d'accueil derrière, inerte. Croix, Échap, clic sur le voile et Retour rendent la page d'origine. La bannière contient logo/titre, méta, court résumé, genres, CTA blanc, Ma liste et bande-annonce disponible. La carte À suivre conserve sa reprise propre. Les épisodes occupent chacun une rangée de toute la largeur : grande vignette 16:9 de 224 dp (176 sur tablette, 116 sur téléphone), titre sans numéro répété, méta et synopsis séparés, menu à droite et progression discrète. Hauteur web 168 dp, 184 en compact. Sans image d'épisode, le décor de la série sert de repli ; une image invalide révèle le pictogramme. Aperçu de quatre épisodes, puis « Afficher les N suivants », sans défilement interne. À propos, faits, distribution et similaires suivent sous la liste, empilés sur téléphone. Les mêmes nœuds et contrôleurs conservent les états du compte, les menus, l'accès aux saisons et le retour au dernier épisode lu. Téléphone et TV gardent leur adaptation comme les films ; la barre partagée de la page acteur reste indépendante de la fenêtre série.

Bandes-annonces web film et série : `detail-trailer.css` fait disparaître complètement les informations superposées du héros après 2,4 s de lecture réelle sans interaction à la souris. Vidéo recadrée pour remplir la bannière, voile atténué ; les épisodes et le corps de la fiche restent lisibles. Le bouton son est un enfant direct de la fenêtre, en haut à côté de la croix, avec une cible de 44 dp et un intervalle de 8 dp ; sa position reste identique avec et sans les informations. `_cvFitDetailTrailer` échantillonne au plus douze petites images du début (160 px de large), pour retirer les bandes sombres intégrées : centre éclairé, deux bords symétriques et trois mesures stables exigés. Sans résultat fiable ou si canvas est inaccessible, simple cadrage cover ; le redimensionnement recalcule le cadrage et la suppression de la vidéo libère les observateurs. Aucune analyse serveur ni nouvelle copie vidéo. Souris, focus, pause, attente, fin ou erreur rendent les informations ; la navigation au clavier les maintient visibles. `canplay` seul ne déclenche pas cet effacement. Les anciens événements d'une vidéo remplacée sont ignorés. L'autoplay conserve sa restriction desktop, sans TV, mode performance ni mouvement réduit ; le plein écran explicite reste disponible ailleurs.

Sous les épisodes, la série réutilise les composants et les règles de `movie-premium.css` des films : grille synopsis / faits avec séparateur doré, bande des notes avant la distribution, citation de presse quand disponible, distribution et avis côte à côte, puis titres similaires dans les mêmes cartes. Les boutons « Toutes les informations », « Voir tout » et « Voir les avis » reprennent le fonctionnement des films. Aucun emplacement de grille n'est réservé à une section absente ; les notes ne sont plus isolées en bas à droite. Données séries, saisons, disponibilité et droits du compte conservés.

Correction du 16 octobre : le synopsis web des films et séries affiche son texte entier à hauteur naturelle, sans limite de quatre lignes ni bouton « Plus » ; la grille s'allonge au besoin. Les séries similaires reprennent des affiches verticales 2:3, image entière (`contain`), en rangée comme après « Voir tout ». Les fiches films gardent le format de leurs propres cartes similaires ; l'adaptation TV conserve son synopsis repliable.

- **CTA** (`PlaybackResolver` unique web et APK, C5) : « Reprendre S2 · É4 · reste 18 min » / « Lecture S1 · É1 » / « Épisode suivant S2 · É5 » / « Revoir ». Règle : épisode entamé le plus récemment (30 s < position < 92 %), sinon `next_up` du serveur, sinon S1 É1 de la première saison non spéciale.
- **Carte « À suivre »** `.cv-detail__upnext` / `UpNextTile` sous le CTA : vignette 128 × 72 + « S2 · É5 · Titre » `title` + durée `caption` ; toucher = lecture.
- **Méta** : « 2017 · 4 saisons · 49 épisodes · ★ 7,5 » + progression globale « 12/49 vus » avec mini-barre 80 × 4.
- **Les épisodes viennent juste sous les actions**, avant le synopsis long et la distribution.
- **Onglets de saisons** `.cv-season-tabs` (= `.cv-seg`) / `CvSeasonBar` : sélection unique blanche, hauteur 36 (TV 44), libellé « Saison 1 » + « 8/10 » `caption` ; saison entièrement vue = coche verte 14 ; saison en cours = point `accent` 6. Collants sous la barre de la fiche (APK : `SliverPersistentHeader` épinglé). « Hors-série » (saison 0) en dernier. Au-delà de 8 saisons (4 en compact) : bouton « Saison 3 ▾ » qui ouvre un menu ou une feuille. À droite : fantôme « Marquer la saison vue » (toast « Annuler »). Saison par défaut = celle de l'épisode à reprendre. Changement : fondu enchaîné 180 ms, hauteur minimale réservée.
- **Ligne d'épisode** `.cv-episode` / `EpisodeTile` (téléphone, tablette, desktop) :

```
┌────────────┐  4. Cassette 2, face B                          ⋯
│ É4    ▶    │  58 min · 12 févr. 2017 · Reste 12 min
│▔▔▔▔▔░░░ (✓)│  Hannah croit qu'elle est suivie et tend un piège.
└────────────┘  (compact : synopsis 3 lignes en pleine largeur dessous)
```

  Vignette `--cv-ep-thumb-w` (128 / 176 / 224) 16:9 `r-sm`, plaque « É4 » (`tech`) en haut à gauche, barre 4 en bas, disque VU, ▶ 40 au survol et au focus. Corps : titre `title` ; méta `body-sm` `text-3` + « Reste 12 min » `accent` ; synopsis `body-sm` `text-2` 2 lignes. ⋯ 40 (cible 44) : Marquer vu / non vu · **Marquer vus jusqu'ici** · Télécharger (APK) · Recommencer. **Hauteur fixe** (`itemExtent`, jamais `IntrinsicHeight`) : compact 160, medium 123, expanded 150.

| État | Rendu |
|---|---|
| Non vu | normal |
| **Vu** | titre `text-2`, vignette `brightness(.75)`, disque VU |
| **En cours** | fond `accent-soft` à 50 %, barre `accent` 3 à gauche, bouton fantôme accent « Reprendre » |
| **Prochain** | badge `new-ep` « À SUIVRE » sur la vignette |
| Indisponible | vignette en niveaux de gris, méta « Fichier indisponible » `warning` + icône, ▶ désactivé |
| Survol | fond `surface-3` + ▶ |
| Focus | règle « ligne » (fond `surface-3` + barre blanche 3 à gauche, sans échelle) ; la vignette seule prend 1.04 |
| Chargement / vide / erreur | 3 lignes squelettes / « Aucun épisode sur le serveur pour cette saison » + [Demander la saison] accent / `CvError` compact + Réessayer |

  Aperçu web : quatre épisodes, puis « Afficher les N suivants » (pas de défilement interne). Les autres clients conservent leur seuil de 12 épisodes. **Au retour du lecteur**, la liste défile jusqu'à l'épisode lu et lui rend le focus.
- **TV** : les épisodes forment une **rangée horizontale** de cartes paysage (`--cv-landscape-w`) ouverte **positionnée sur l'épisode à reprendre** ; sous la carte focalisée : « 4. Titre » `title` + durée `caption` + synopsis 2 lignes `body-sm` `text-2` dans un espace réservé (pas de saut). OK = lecture directe.

### 6.12 Page personne `PersonScreen` / vue acteur web

Web : présentation « Verre immersif » choisie le 16 octobre 2026, dans `actor-cinema.css`. Bannière de six images distinctes de la filmographie réelle, panneau translucide avec reflet d'images flouté, portrait rond net (`h632`) à gauche du nom, composition centrée et bornée à `--cv-content-max`. La vraie barre de navigation de l'accueil est temporairement sortie du `main` inerte et reste utilisable au-dessus du portrait ; elle retrouve sa place lors de la fermeture ou de l'ouverture d'un titre. Recherche et menus restent au-dessus, un changement de section dépile les couches, les résultats de recherche s'ouvrent devant le portrait. Biographie limitée à deux lignes sur ordinateur et trois sur mobile + « Lire plus » (feuille), naissance, lieu, profession et comptes de bibliothèque réels. Les onglets soulignés « Films · Séries · Filmographie » pilotent un seul panneau ; Films présente ensemble une rangée de six affiches et des cartes séries paysage. « Tout voir » déplie les collections sans dupliquer les cartes. Vu, progression et favoris proviennent du compte ; les titres absents ouvrent la fiche TMDB. Le retour depuis un titre conserve les nœuds, l'onglet, l'expansion, le focus et le défilement de l'acteur. Aucun compteur d'abonnés, citation ni bouton de suivi sans données correspondantes. Mobile : portrait rond à côté du nom, biographie en dessous et rangées défilantes ; écran large : tout reste centré. Mouvement réduit respecté.

Cartes séries web : scène 16:9 nette, titre et année dans un pied séparé de l'image, petite affiche à gauche et flèche d'ouverture de la fiche. Trois colonnes sur ordinateur, deux sur tablette, une sur téléphone. Si le décor manque, l'affiche entière apparaît sur une ambiance issue de cette même affiche ; image absente ou invalide = initiales. Les badges du compte et « À demander » gardent leur sens. Survol limité à un léger zoom de l'image et au déplacement de la flèche, désactivés en mouvement réduit. Les synopsis restent dans les fiches séries.

APK : portrait rond 160 (compact 120, TV 200) net, nom `headline`, « Né le 12 mars 1975 (50 ans) · Lieu » `body-sm` `text-2`, biographie 5 lignes + « Plus » (feuille). Onglets `.cv-seg` « Dans ta biblio · Filmographie · Séries » ; grilles de cartes ; titres absents avec badge `request`, qui ouvrent la fiche TMDB (jamais de demande directe). Un seul écran pour acteur, réalisateur et créateur.

### 6.13 Recherche `.cv-search`, `.cv-search-panel` / `CvSearchField`, `SearchScreen`

- **Champ** : pilule `--cv-search-h` (48 page compact, 44 topbar, 56 TV), `surface-2` + bord `stroke-1`, loupe 20 `text-3`, texte `body` (16 minimum en compact), placeholder « Films, séries, acteurs, musique… » `text-3`, effacer ✕ 32 (cible 44, `aria-label="Effacer"`), `kbd` « / » à droite au repos (desktop). Survol `surface-3`. **Focus** : bordure `accent` + halo `--cv-e-focus-field` (`.cv-focus-field`), sans échelle ; desktop : largeur 360 → 520 en 200 ms.
- **Panneau** : plein écran sous la topbar (`left: var(--cv-nav-w)`), fond **`--cv-surface-overlay` opaque (0 flou)**, entrée fondu + translateY(−8 → 0) 200 ms, contenu max 1040 centré. Chips Tout · Films · Séries · Acteurs · Musique.
  - **Vide** : 8 recherches récentes (chips supprimables) + « Tendances dans ta biblio » (grille d'affiches).
  - **Chargement** : 6 lignes squelettes (vignette 48 × 72 + 2 barres).
  - **Résultats** : « Meilleur résultat » (carte paysage large), puis grille d'affiches Films et Séries **avec badges VU et EN COURS**, cercles d'acteurs, liste musique compacte (lignes 56). Terme recherché en gras `text-1`. Recherche insensible aux accents.
  - **Aucun résultat** : icône 48 `text-3`, « Aucun résultat pour « x » » `title-lg`, « Essaie le titre original ou un acteur » `body-sm` `text-2`, [Demander « x »] accent.
  - **Erreur** : bandeau `danger-soft` + [Réessayer].
- **Clavier** : ↓ depuis le champ → premier résultat ; ↑/↓ entre les lignes ; Entrée ouvre ; Échap vide puis ferme et rend le focus au champ ; Tab sort. Pendant la recherche, le billboard est en pause.
- **TV** (APK ; web TV = clavier système) : page en 2 colonnes : à gauche **clavier à l'écran** `CvTvKeyboard` en grille **6 × 6** (A-Z puis 0-9, touches 56 dp, focus = inversion blanche), sous la grille une rangée [Espace] [⌫] [Effacer] [🎤 micro (recherche vocale)] ; au-dessus le texte saisi en `title-lg` ; à droite les résultats en grille (3 colonnes). Focus initial : touche « A ». → depuis la dernière colonne du clavier = premier résultat.

### 6.14 Menu `.cv-menu` / `CvMenu` (remplace `GlassDropdown`)

`surface-2` (verre vivant s'il flotte au-dessus du contenu défilant ; toujours opaque sur TV et dans le lecteur), `r-md`, `e2`, bord `stroke-2`, padding vertical 6, largeur 200 à 320, `max-height: 60vh`. Élément `.cv-menu__item` 44 (compact 48, TV 56) : icône 20 `text-2` + libellé `body-sm` 600 `text-1` + valeur ou raccourci à droite `text-3`. États : survol `surface-3` ; focus règle « ligne » ; coché = coche `accent` à droite + `aria-checked` (`menuitemradio`) ; désactivé .38 ; destructif = texte `danger`, séparé par un filet `stroke-1`. Clavier : ↑/↓, Home/End, lettre = saut, Échap rend le focus au déclencheur. Entrée translateY(−4 → 0) + fondu 120 ms depuis le déclencheur. En compact, un menu de plus de 5 éléments devient une feuille d'actions. Un seul menu ouvert à la fois.

### 6.15 Modale, feuille, panneau `.cv-modal`, `.cv-sheet`, `.cv-dialog` / `CvSheet`, `CvConfirm`

| Format | Forme | Matériau | Détails |
|---|---|---|---|
| Compact | feuille du bas, `r-xl` en haut, poignée 36 × 4 (blanc .30), `max-height: var(--cv-sheet-max-h)` (85svh), **toujours défilante**, padding bas = zone sûre | verre vivant `.cv-glass--sheet` | glisser vers le bas pour fermer (30 % ou 700 px/s) ; entrée translateY(100 % → 0) 300 ms `ease-sheet`, sortie 200 ms `ease-exit` |
| Medium | feuille latérale droite `--cv-sheet-side-w` 420, pleine hauteur | verre vivant | entrée translateX 300 ms |
| Expanded | dialogue centré 560 (`--cv-dialog-w`) ou 880 (large), `r-xl`, `surface-1`, bord `stroke-2`, `e3`, padding 24, titre `title-lg`, actions en bas à droite | opaque, voile `--cv-veil` **sans flou** | entrée scale .98 → 1 + fondu 300 ms, sortie 200 ms |
| TV | panneau latéral droit 420 dp pleine hauteur | `surface-2` opaque | focus piégé, Retour ferme |

- **Accessibilité** : `role="dialog"` (`alertdialog` pour une confirmation), `aria-modal`, `aria-labelledby`, `inert` sur le reste, focus piégé, **focus initial** sur l'élément sélectionné sinon le premier actionnable, **Annuler** pour une action destructive ; à la fermeture, focus rendu au déclencheur ; Échap et Retour ferment **la couche la plus haute seulement**.
- **Confirmation destructive** `.cv-dialog` / `CvConfirm` (adaptateur de `confirmGlass`, même signature) : titre, message, [Annuler] (fantôme, autofocus) [Supprimer] (danger). Les actions réversibles n'ont **pas** de confirmation : toast « Annuler ».

### 6.16 Toast `.cv-toast` / `CvToast` (remplace `toast()` et `glassSnack`)

- **Anatomie** : icône 20 selon le type (`--success` vert, `--info` accent, `--warning` orange, `--error` danger) + texte `body-sm` 600 `text-1` (2 lignes max) + action facultative « Annuler » (`label` accent). Hauteur min 48, `r-md`, verre vivant (repli `surface-2`), `e2`, largeur max 420, padding 12 16. Aucun emoji.
- **Position** : compact = bas-centre, 8 au-dessus de la barre d'onglets et du mini-lecteur ; desktop = bas-gauche à la gouttière ; TV = **haut-droite** dans la zone sûre.
- **Durée** : 3 s, 5 s avec une action ; un seul à la fois (le nouveau remplace l'ancien, fondu 150 ms). Entrée translateY(8 → 0) + fondu 200 ms.
- `role="status"` `aria-live="polite"` ; erreur : `role="alert"`. Web : `toast(msg, type, {action, onAction})` garde sa signature actuelle (paramètre facultatif ajouté). APK : `CvToast.show(context, msg, kind:, action:)` ; `glassSnack` devient un adaptateur ; fonctionne depuis une feuille (Overlay local).

### 6.17 États transverses `CvSkeleton`, `CvEmpty`, `CvError`, `CvOfflineBanner`

- **Squelette** `.cv-skel` : dégradé `surface-2 → surface-3 → surface-2`, 1,2 s linéaire, **un seul contrôleur global** côté APK (`ShaderMask` + un `AnimationController` dans un `InheritedWidget`), forme exacte du contenu (héros, rangées, lignes). Jamais de spinner plein écran après le démarrage ; un spinner n'apparaît qu'après `--cv-delay-spinner` 600 ms. Mouvement réduit : aplat `surface-2`.
- **Vide** `.cv-empty` : icône contour 48 (TV 56) `text-3`, titre `title`, 1 phrase `body-sm` `text-2`, 1 action (secondaire ou accent). Messages dédiés : « Aucun film pour ces filtres » + [Effacer les filtres] ; « Ta liste est vide » + [Explorer] ; « Aucun résultat » + [Demander ce titre].
- **Erreur** `.cv-error` : même gabarit, icône `cloud_off` `danger`, message humain (« Le disque qui contient ce fichier ne répond pas »), [Réessayer] (**focus automatique sur TV**), détail technique repliable réservé aux admins. **On ne dit jamais « vide » quand la requête a échoué.**
- **Hors ligne** `.cv-offline-banner` : bandeau collant sous la topbar, fond `warning-soft`, barre `warning` 3 à gauche, icône `cloud_off` `warning`, texte `body-sm` `text-1` « Hors ligne — seuls les téléchargements sont lisibles » + [Réessayer] fantôme.
- **Indisponible** (disque absent) : jamais en rouge ; `warning` + icône (§6.2, §6.10).

### 6.18 Formulaires, réglages, en-têtes de page

- **En-tête de page** `.cv-page-head` : titre `headline` + sous-titre `body-sm` `text-2` + zone d'actions à droite (boutons 44) ; marge basse 24 ; compact : actions sous le titre. Plus d'icône colorée devant le titre.
- **Champ** `.cv-field` : hauteur 48 (TV 56), `r-md`, `surface-2`, bord `stroke-2`, padding 0 16, texte `body` `text-1`, placeholder `text-3` ; libellé au-dessus `body-sm` 600 `text-2` (`<label for>`) ; aide `caption` `text-3` ; erreur `caption` `danger` + bord `danger` ; focus = `.cv-focus-field`.
- **Interrupteur** `.cv-switch` (`role="switch"`) : piste 52 × 32 ; OFF = piste `surface-3` + contour `stroke-3` + pouce `text-3` ; ON = piste `accent` + pouce `text-1` ; focus = anneau. La ligne entière bascule au clic.
- **Curseur** `.cv-slider` : piste 4, active `accent`, inactive `progress-track`, pouce blanc 14 (TV 18), valeur `caption` tnum.
- **Liste déroulante** `.cv-select` : comme un champ + chevron 20 `text-2` ; ouvre un `CvMenu` (desktop), une feuille (compact) ou un panneau (TV).
- **Case, radio** : 20, `r-xs` (case), sélection `accent`, cible 44.
- **Ligne de réglage** `.cv-setting` / `CvSettingTile` : hauteur min `--cv-list-row-h` ; pastille 36 `surface-2` `r-md` avec icône 20 `text-2` **monochrome** ; titre `body-sm` 600 `text-1` + description `caption` `text-3` ; contrôle à droite ; filet `stroke-1` ; focus règle « ligne ».
- **Groupe** `.cv-group` / `CvGroupCard` : `surface-1`, `r-lg`, bord `stroke-1`, en-tête `title` + description `caption` `text-3`, lignes à l'intérieur ; aucun survol en « lift ».
- **Paramètres** : desktop = navigation gauche 220 (lignes) + contenu max 720 ; medium et compact = `.cv-seg` en haut ; TV = liste à gauche + panneau à droite. Groupes : Apparence (accent §3.3, taille des affiches, « Estomper les titres vus », « Réduire les animations » = mouvement réduit + verre peint, **Mode TV** Auto/Activé/Désactivé) · Lecture · Sous-titres (aperçu en direct) · Musique · Téléchargements (APK) · Affichage (Mode performance, APK) · **Administration** (admin : Bibliothèque et scan, Stockage, Système, Santé, Réanalyse, Journaux en police mono, Données).

### 6.19 Lecteur vidéo `.cv-player` (`#player-overlay`) / `PlayerChrome`

**Règle absolue : aucun flou au-dessus d'une vidéo, en lecture comme en pause.** Surfaces : `--cv-surface-player` + bord `stroke-1`.

- **Calques** : `.cv-player__scrim--top` (`--cv-grad-player-top`, 160 px ou 22 %) et `--bottom` (`--cv-grad-player-bottom`, 240 px ou 32 %), non cliquables (`pointer-events:none` / `IgnorePointer`). Plus aucun voile central ni fond derrière la rangée de boutons. Contraste : texte `text-1` 7,74 et `text-2` 4,62 au pire sous le scrim haut.
- **Haut** (marge 16 / 24 / 48 TV + zone sûre) : [← Retour 44] (APK : ⌄ Minimiser) · titre `title` + sous-titre `body-sm` `text-2` « S1 · É4 · Cassette 2, face B » · à droite pastille d'état (`tech` « 4K », « Compatible », seulement si utile), Diffuser, PiP, ⚙ (APK).
- **Centre** (tactile, ou en pause) : ⟲10 (48, TV 64) · Lecture/Pause 64 (TV 88) icône nue avec ombre · 10⟳. Précédent/Suivant ne sont plus au centre.
- **Bas** : scrubber pleine largeur ; au-dessus à droite « −42:10 » `player-time` (clic = écoulé/total) et « Fin à 23:14 » `caption` `text-2` ; rangée d'actions : à gauche [Lecture 44] [−10] [+10] [Volume : curseur 96 déplié au survol, desktop] ; à droite [Épisodes] [Épisode suivant] [Audio et sous-titres] [Vitesse] [⋯ Qualité, Chapitres, Veille, Infos de lecture] [Plein écran]. Compact : icônes seules (cibles 44) ; desktop : libellés sur Épisodes et Épisode suivant.
- **Boutons du lecteur** : repos opacité .88 ; survol 1 + `fill-2` ; pressé .94 ; focus anneau + 1.08 (TV : inversion blanche + 1.08) ; désactivé .35 ; activé (sous-titres) = icône `text-1` + point `accent` 4 dessous.
- **Masquage** : 3 s (desktop), 4 s (tactile, TV) de lecture ; jamais en pause, menu ouvert ou focus dans la barre ; apparition 200 ms, disparition 300 ms, puis `visibility:hidden` + `ExcludeFocus`.
- **Scrubber** `.cv-scrubber` / `CvScrubber` (`CustomPainter`) : zone active 32 (TV 48) ; piste 4 → **8** au survol, au toucher ou au focus (120 ms) ; couches : piste `progress-track`, tampon `progress-buffer`, lu `accent` (sans lueur) ; pouce blanc 14 (TV 18) visible au survol, au toucher ou au focus ; chapitres = fentes de 2 ; intro et récap teintés blanc .15 ; début du générique = point 4 ; aperçu 16:9 largeur `clamp(160px, 22vw, 320px)` (TV 200 dp), bord blanc 2, `r-sm`, heure `player-time` + nom du chapitre `caption`, borné à 8 des extrémités, jamais de spinner (on garde la vignette précédente) ; mise à jour par `transform: scaleX()` (web) et `ValueNotifier` 4 Hz dans un `RepaintBoundary` (APK) ; `role="slider"` + `aria-valuetext` parlé ; D-pad ←/→ = ±10 s, appui long = accélération 10 → 30 → 60 s, seek à OK ou 600 ms après le relâchement, ↑/↓ quittent la barre.
- **Passer** `.cv-skip` / `SkipPill` : en bas à droite, 12 au-dessus de la barre si elle est visible, sinon à la gouttière ; hauteur 48 (TV 64), padding 0 24, `r-pill`, **fond `cta` blanc + encre** (19,7:1), texte `title` 700, icône `skip_next` 20 ; barre `accent` 3 en bas qui **se vide** sur la durée du segment (`cv-drain`) ; entrée translateX(16 → 0) + fondu 240 ms ; **focus automatique sur TV** (OK = passer) ; ignoré **8 s** → il s'efface et reste disponible comme bouton dans la rangée d'actions. Libellés « Passer l'intro », « Passer le récap », « Passer le générique ».
- **Épisode suivant** `.cv-upnext` / `UpNextCard` (C5) : apparaît au début du générique (segments connus) sinon 25 s avant la fin ; en bas à droite, largeur `clamp(320px, 32vw, 520px)`, `surface-player`, `r-lg`, padding 16, `e3` ; still 128 16:9 `r-sm` à gauche, overline « ÉPISODE SUIVANT » `text-2`, « S1 · É5 · Titre » `title` 2 lignes ; [▶ Épisode suivant] = bouton **Lecture blanc** dont le fond part de `cta-pressed` et se remplit de blanc sur 10 s (`cv-fill`, figé si la vidéo est en pause, pendant un seek, ou si la carte est survolée ou focalisée hors du bouton) ; [Regarder le générique] secondaire ; focus TV sur le bouton principal ; « Annuler » masque la carte pour cet épisode. Scène post-générique détectée : pas de décompte, ligne « Scène après le générique » + icône.
- **« Vous regardez »** `.cv-still-watching` : après **10 s de pause**, colonne gauche 42 % sur `--cv-grad-still-watching` (**sans flou**, texte ≥ 12:1) : overline « VOUS REGARDEZ » `text-2`, logo ou `headline`, « S1 · É4 · Titre » `title`, synopsis `body` `text-2` 3 lignes ; toute touche ou mouvement la ferme.
- **Écran de fin** `.cv-endscreen` / `EndScreen` (film ou dernier épisode, au début du générique) : la vidéo se réduit à 40 % en haut à gauche (300 ms), à droite [Revoir] (secondaire) [Retour à la fiche] (fantôme) + 3 suggestions en affiches (focus TV 1.08).
- **Panneaux** `.cv-player-panel` / `PlayerSheet` : téléphone = feuille du bas (`surface-player`) ; tablette = panneau droit 420 ; desktop = popover ancré en bas à droite, 12 au-dessus de la barre, 360 de large, `max-height: 60vh` ; TV = panneau droit 35 % pleine hauteur (ligne focalisée : fond blanc .15 + barre `accent` 4 à gauche). « Audio et sous-titres » : 2 colonnes, sélection immédiate sans fermer, badges FR · 5.1 · Forcés · Whisper. « Épisodes » : onglets de saison + lignes compactes ouvertes **centrées sur l'épisode en cours** (`itemExtent` fixe).
- **Sous-titres** : taille = hauteur vidéo × 4,5 / **5,5** / 6,5 / 8 %, graisse 600, contour noir 3 + ombre légère, fond facultatif noir .62 `r` 6 ; à 8 % du bas, remontent en 200 ms au-dessus des contrôles, de Passer et d'Épisode suivant ; PiP : 5 %.
- **États** : chargement = backdrop assombri à 50 % (image fixe pré-floutée autorisée), titre en bas à gauche, anneau `accent` 40 après 250 ms, « Préparation du flux 4K… » après 3 s ; tampon = anneau seul puis « Connexion lente — qualité ajustée » après 5 s ; **erreur** = carte 440 `surface-2` centrée : icône 40 `danger`, « Impossible de lire ce titre » `title-lg`, message `body` `text-2` (502 → « Le disque qui contient ce fichier ne répond pas. »), code `caption` `text-3` « Code 502 · disque », [Réessayer] (focus) [Mode compatible] [Retour] ; le diagnostic appelle `/api/stream/check` (C2), jamais `/api/stream`.
- **OSD** `.cv-osd` : pastille 64 centrée (seek, volume, muet), scale .9 → 1 en 120 ms, tenue 600 ms, fondu 200 ms, `aria-live="polite"`.
- **Gestes** (APK, tactile web) : tap = afficher/masquer ; double tap tiers gauche/droit = ±10 s cumulables (demi-disque blanc .20 sur le bord) ; glissement vertical gauche = luminosité, droite = volume (jauge 4 × 120) ; pincer = zoom ; Verrouiller = tout masqué sauf un cadenas, appui long 1 s pour déverrouiller.

### 6.20 Musique

- **Collections vinyles web** : choix « Bacs de disquaire sur Étagère de collection » du 15 octobre 2026. Les Daily Mix et mix par genre gardent leurs pochettes réelles, un disque à sillons partiellement sorti et des pochettes arrière dans un bac sombre, posé sur une tablette continue en noyer. Parois épaisses, intérieur en retrait, coins, rivets et ombres de contact donnent le relief sans filtre flou. La tablette et sa rangée partagent les mêmes limites : aucun bac visible ne flotte au-delà du bois. L'entrée et la sortie des objets aux bords restent progressives pendant le défilement ; les flèches indiquent les directions encore disponibles. Pas de grande boîte arrondie autour de chaque objet. Ouvrir et Lire restent deux boutons distincts ; les rangées défilent sur mobile et les galeries gardent leur grille. Survol et focus sur une cible stable soulèvent la pochette et extraient le disque avec une rotation visible, puis le remettent en place en douceur. Le mouvement réduit coupe ces gestes et le défilement animé.
- **Bibliothèque Artistes web** : modèle « Noyer & papier » choisi le 15 octobre 2026, déplacé dans Artistes à la demande de l'utilisateur. Les bacs utilisent les pochettes réelles, des intercalaires papier et les crédits structurés du catalogue : les artistes invités gardent leurs albums, sans découper les noms de collaborations. Survol ou focus révèle un éventail commun après la rangée ; clic ou toucher le garde ouvert. Sept pochettes au plus sont montées autour de la sélection, avec flèches, touches et navigation sur toute la discographie. Un survol d'album extrait sa pochette ; ouvrir une fiche ou démarrer la lecture reste une action explicite. La molette verticale garde le défilement de page, la molette horizontale parcourt les disques. Recherche, index A–Z, genres réels, bac, sélection et pagination sont restaurés au retour. « Tous les albums » et « Voir l'artiste » gardent les vues complètes. Albums retrouve sa grille classique. Les dispositions trois, deux et une colonnes restent centrées, et le mouvement réduit garde des contrôles utilisables.
- **Actions musicales web** : J'aime et Ajouter à une playlist sont disponibles dans la barre, le plein écran et chaque thème PiP. Le cœur utilise les favoris du compte et alimente sa playlist Coups de cœur, réutilisée avant toute création. Le sélecteur affiche les vraies playlists musicales et permet d'en créer une ; le PiP garde son propre panneau. Les réponses tardives restent attachées au titre et au compte d'origine. Ces actions ne démarrent pas la lecture.
- **À écouter sur l'accueil web** : quatre sélections réelles reprennent le même langage de bacs et d'étagère, avec des titres lisibles et les actions musicales existantes. Le bloc reste équilibré avec « Tes radios », la présence et le bilan ; les événements attachés à ces derniers sont conservés. Sur mobile, les collections défilent sans déborder de la page ; sur écran large, l'ensemble reste centré.
- **Aspect des pressages web** : les bacs et le thème vinyle du PiP partagent des couleurs et finitions documentées par MusicBrainz ou Discogs, après correspondance de l'artiste, de l'album et du format vinyle. Il s'agit d'une édition candidate, sans identification du pressage physique possédé. Les teintes sont une approximation des noms publiés. En attente ou sans résultat, le disque reste noir ; la pochette locale du morceau reste toujours au centre. La recherche et sa reprise sont automatiques côté serveur, avec cache persistant ; aucune couleur n'est inventée à partir de la pochette.
- **Mots d'instruments dans les paroles web** : style « Scène instrumentale » retenu pour piano, guitare, violon et batterie. Le mot reste net et blanc ; un clavier miniature, des cordes avec frettes, un archet ou un fût avec ses baguettes joue sous le mot concerné. Les objets restent bornés à l'espace disponible sans couvrir les lignes voisines. Les gestes suivent l'horloge du mot original, gardent sa taille et les lettres du moteur de paroles ; ils sont coupés par les préférences musicales et le mouvement réduit, comme les autres effets sémantiques.
- **Bandeau d'accueil** : carte « Mix du jour » (verre peint, 2fr) = kicker **or** « MIX DU JOUR · SAMEDI 26 SEPTEMBRE », `display` « Bonsoir, Clem », `body-sm` `text-2`, [▶ Lecture] + [Aléatoire] secondaire, éventail de 3 pochettes.
- **Barre de chips** collante : Accueil · Albums · Artistes · Titres · Playlists · Sur l'appareil (APK).
- **Recherche des sections web** : Films, Séries et Musique gardent un bouton Rechercher dans leur barre locale, y compris lorsque celle-ci remplace la navigation générale après défilement. Le panneau existant présélectionne la section et reçoit le focus après la sortie d'inertie de la barre générale.
- **Accès rapide** : grille 4 × 2 (desktop) / 2 × 4 (compact), tuiles 64 (pochette 64 + titre `label`), lecture révélée au survol **et** au focus.
- **Ligne de titre** `CvListRow` 64 : pochette 48 `r-sm`, titre `body` 600 (`accent` + égaliseur animé si en lecture), artiste · album `caption` `text-2`, durée `caption` tnum `text-3`, ⋮ 48.
- **Lecteur plein écran** : fond = pochette floutée **une fois** + teinte dominante ; commandes 48 / 64 / 48 ; seek au relâchement ; tablette et TV en 2 colonnes (lecteur à gauche, panneau opaque File / Artiste / Paroles à droite) ; focus TV initial sur Lecture/Pause, ←/→ sur la barre = ±10 s.

### 6.21 Direct et Guide

- **Carte de chaîne** : 16:9, logo 72 × 48 centré sur `surface-2`, nom `label`, programme en cours `caption` `text-2` « 18:54 – 21:28 · reste 42 min » + barre ; « EN DIRECT » une seule fois dans l'en-tête de groupe (point `live-text` statique) ; focus carte.
- **Guide TV (EPG)** : colonne des chaînes figée 160 (TV 200), règle horaire figée en haut, ligne **MAINTENANT** 2 `accent`, blocs de programme `surface-2` `r-sm` (en cours : `surface-3` + barre `accent` 3 à gauche), textes ≥ `caption` ; focus = anneau ; flèches = programme ou chaîne voisins ; OK = fiche ou zapper ; bouton « Maintenant » focusable dans l'en-tête (pas de FAB sur TV).

---

## 7. Langage de focus TV et clavier

### 7.1 La recette

| Élément | Focus clavier / D-pad (desktop, tablette) | Focus TV |
|---|---|---|
| **Cartes** (affiche, paysage, tuile, cercle, carte Voir tout) | **écart sombre 2 + anneau blanc 3** (`--cv-focus-ring-shadow`), halo `0 0 24px 4px accent .40`, `e2`, échelle **1.06**, `z` raised | idem, échelle **1.08** |
| **Boutons, chips, onglets** | même anneau, échelle **1.04** | contrôle déjà blanc (Lecture, Passer, segment actif) : anneau + **1.06** ; contrôle accent ou danger : anneau + 1.06 ; **tous les autres s'inversent** (fond blanc, encre `cta-ink`) + 1.06, sans anneau |
| **Lignes** (menu, réglage, épisode, résultat, élément de rail desktop) | fond `surface-3` + **barre blanche 3 à gauche** (`--cv-e-focus-row`), **aucune échelle** | inversion (fond blanc, encre `cta-ink`) ; épisode sur TV = carte |
| **Champs** | bordure `accent` + halo 4 (`--cv-e-focus-field`), sans échelle | idem |
| **Élément de rail TV** | — | pastille blanche pleine, icône et texte `cta-ink` |

- Durée 120 ms `ease-standard`. **Mouvement réduit** : l'anneau reste, l'échelle disparaît (les jetons `--cv-scale-*` passent à 1).
- **Survol ≠ focus** : le survol n'a **jamais** d'anneau (échelle et ombre seulement) : deux « curseurs » à l'écran sont INTERDITS.
- **Rien de caché n'est focusable** (`inert`, `visibility:hidden` web ; `ExcludeFocus` APK). Si l'élément focalisé disparaît, le focus passe au frère le plus proche, **jamais** au `body`.
- Le parent d'une rangée ne rogne jamais l'échelle : `--cv-track-pad-y` (web), `Clip.none` + `CvSpace.trackPadY` (APK).

### 7.2 Web

- Classes de `tokens.css` : `.cv-focus-card` (pose `position: relative` pour le `z-index` au focus : ne pas la mettre sur un élément positionné en absolu), `.cv-focus-control`, `.cv-focus-row`, `.cv-focus-field`, sur `:focus-visible` uniquement (jamais `:focus`). Un socle à spécificité nulle (`:where(...)`) donne un anneau à tout élément interactif oublié. **Toutes les règles `outline: none` sans remplacement sont supprimées** (dont `#search-overlay *`).
- Inversion TV : dans les composants, `html.tv .cv-btn--secondary:focus-visible { background: var(--cv-cta); color: var(--cv-cta-ink); box-shadow: none; }` (idem ghost, iconbtn, chip).
- **Roving tabindex** : dans chaque `[data-nav-row]`, une seule carte a `tabindex="0"` (la dernière focalisée, `data-nav-last`, par défaut la 1ʳᵉ) ; les autres `-1`. Tab passe d'une rangée à la suivante (une tabulation par rangée) ; ←/→ dans la rangée ; ↑/↓ vers la rangée voisine sur la colonne mémorisée, sinon la carte la plus proche en X ; Home/End = première/dernière carte.
- **Flèches** : navigation spatiale **seulement** si `html.tv` ou si le focus est sur un élément de `[data-nav-row]` ; **jamais** dans un champ, un curseur, un menu ouvert ou le lecteur (qui a ses raccourcis).
- **`tv-nav.js`** (chargé si `html.tv`) : navigation spatiale géométrique de tout élément focusable hors rangées (candidat le plus proche dans la direction, recouvrement préféré) ; dépliage du rail ; pile Retour ; touches Retour mappées sur `navBack()` : `Escape`, `Backspace` (hors champ), `BrowserBack`, `GoBack`, codes 461 (webOS) et 10009 (Tizen) ; touches média.
- **Restauration** : chaque élément focusable porte `data-focus-id` ; `navPush()` mémorise `document.activeElement.dataset.focusId` ; au retour, ce focus est rendu.

### 7.3 APK

- `CvFocusable` (widgets.dart) **existe et reste le point unique** ; on met à jour `CvFocusStyle` :

| Constante | Avant | v3 |
|---|---|---|
| `ringColor` | `CV.accent` | `CvColors.focusRing` (blanc) |
| `gapColor` (nouveau) | — (écart transparent) | `CvColors.focusGap` (bg, **opaque**) |
| `ringWidth` / `ringGap` | 3 / 2 | 3 / 2 (inchangés) |
| `haloColor` / `haloBlur` | accent .45 / 18 | `CvColors.focusGlow` (.40) / 24 |
| `scale` | 1.06 | `CvMotion.focusScaleCard(f)` (1.06 / TV 1.08) ; contrôles : `CvMotion.focusScaleControl(f)` |
| `duration` / `curve` | 140 ms / easeOutCubic | `CvMotion.fast` / `CvMotion.standard` |

- **Recette exacte** (Stack, déjà la structure de `_CvFocusableState.build`) : halo derrière l'élément ; **boîte d'écart** positionnée à −2 de rayon r + 2, bordure 2 `focusGap` ; **boîte d'anneau** à −5 de rayon r + 5, bordure 3 `focusRing` ; les deux en `IgnorePointer`, animées par `AnimatedContainer` (couleur transparente hors focus). Repli rapide : `CvDecorations.focus(radius:)`.
- Inversion TV : via `builder: (context, focused)` → fond `CvColors.cta` et encre `CvColors.ctaInk` si `focused && CvTokens.of(context).isTv`, avec `showRing: false`.
- `CvFocusable` remplace **tous** les `GestureDetector` et `InkWell` porteurs d'un `onTap`. Sur TV : pas d'encre (`NoSplash`) ; téléphone : ripple blanc 10 %. `DeviceProfile.load()` pose déjà `FocusHighlightStrategy.alwaysTraditional` sur TV.
- Rangées : `FocusTraversalGroup` + politique « carte la plus proche en X ou colonne mémorisée » (`PageStorage`) ; `Scrollable.ensureVisible` (§7.4).

### 7.4 Règles D-pad

1. **Dans une rangée** : ←/→ ; la carte focalisée est **tenue à la gouttière gauche** (défilement 250 ms `ease-inout`, `ensureVisible(alignment: 0)` horizontal) ; en butée, → ne fait rien (pas de bouclage) ; la dernière carte TV est « Voir les N titres ».
2. **Entre rangées** : ↑/↓ vers la colonne mémorisée de la rangée cible, sinon la carte la plus proche en X. Ancrage vertical de la rangée focalisée : **juste sous le billboard réduit** (`alignment: .38`) sur les écrans à billboard TV, **15 %** du haut ailleurs (titre de rangée visible).
3. **Bords** : ← depuis la première colonne déplie le rail ; → depuis le rail rend le focus à l'élément mémorisé du contenu ; ↓ depuis la dernière rangée va au mini-lecteur s'il existe ; ↑ depuis la première rangée revient au CTA du billboard (qui repasse à 58 %).
4. **Billboard** : ←/→ passent d'un bouton à l'autre et **ne changent jamais de diapo** ; pas de rotation tant qu'il a le focus.
5. **Grilles** : navigation 2D stricte (ligne, colonne).
6. **Feuilles, panneaux, dialogues** : focus piégé ; ←/→ n'en sortent pas.
7. **OK** (Select, Entrée, Espace, A) active ; **OK long** (> 500 ms) ou touche **Menu** (Maj+F10, ContextMenu au clavier) ouvre le menu contextuel (feuille ou panneau).
8. **Lecteur** : contrôles masqués → OK affiche les contrôles et focalise Lecture/Pause ; ←/→ = seek ±10 s avec aperçu dans une mini-barre ; ↑ affiche les contrôles ; ↓ affiche la rangée d'actions ; Passer et Épisode suivant prennent le focus à leur apparition.

### 7.5 Focus initial

| Écran | Focus initial |
|---|---|
| Accueil, catalogue avec billboard | Lecture / Reprendre du billboard (sinon 1ʳᵉ carte de Reprendre) |
| Films, Séries sans billboard | chip active, puis ↓ vers la 1ʳᵉ carte |
| Fiche film ou série | CTA (Reprendre, Lecture, Revoir) |
| Fiche série au retour du lecteur | l'épisode qui vient d'être lu (saison et rangée restaurées) |
| Recherche | champ (TV APK : touche « A » du clavier à l'écran) |
| Musique | chip active, puis ↓ vers le contenu |
| Lecteur | racine (contrôles masqués) ; Passer ou Épisode suivant dès qu'ils apparaissent |
| Feuille, menu | élément sélectionné, sinon le premier |
| Dialogue destructif | **Annuler** |
| Erreur | Réessayer |
| Paramètres TV | première entrée de la liste gauche |

### 7.6 Retour (touche Retour, Échap, bouton ← du navigateur)

On remonte d'un niveau à chaque appui :
1. menu, feuille, panneau ou dialogue ouvert → le fermer (focus rendu au déclencheur) ;
2. lecteur : contrôles visibles → les masquer ; sinon quitter (TV) ou minimiser en PiP / mini-lecteur (téléphone, si activé) avec la position sauvegardée ;
3. fiche → la fermer, **focus sur la carte d'origine** ;
4. page défilée → remonter en haut, focus sur le CTA du billboard (ou la 1ʳᵉ carte) ;
5. TV : contenu → focus sur le rail (section courante) ; rail sur une section ≠ Accueil → Accueil ;
6. Accueil : **TV** = dialogue « Quitter CinéVault ? » [Annuler] (focus) [Quitter] ; **téléphone** = sortie système (retour prédictif Android) ; **web** = rien.

Web : `navPush()` / `navBack()` et `popstate` suivent cet ordre. APK : `PopScope` dans `MainShell` (+ celui de chaque route).

### 7.7 Raccourcis clavier web (ignorés dans les champs)

`/` recherche · Échap ferme la couche la plus haute · dans le lecteur : Espace ou K lecture · J/L −10/+10 s · ←/→ −10/+10 s (Maj : 30 s) · ↑/↓ volume ±5 % · M muet · F plein écran · C sous-titres · Maj+N épisode suivant · Maj+P précédent · `<` / `>` vitesse · 0-9 position en %. Chaque touche affiche l'OSD et les contrôles.

### 7.8 Touches média (globales, lecteur ou mini-lecteur)

PlayPause, Play, Pause, FastForward (+10 s), Rewind (−10 s), TrackNext (épisode ou titre suivant), TrackPrevious.

---

## 8. Mouvement

### 8.1 Jetons

| Jeton | Valeur | Usage |
|---|---|---|
| `--cv-dur-instant` / `CvMotion.instant` | 80 ms | appui (échelle .97 ; icône .94) |
| `--cv-dur-fast` / `fast` | 120 ms | survol, focus, pouce du scrubber, menus |
| `--cv-dur-base` / `base` | 200 ms | changements d'état, toasts, contrôles du lecteur, topbar, fondus de vue, transition de page TV |
| `--cv-dur-slow` / `slow` | 300 ms | feuilles, modales, pages (téléphone, tablette), rail, billboard TV qui se réduit |
| `--cv-dur-hero` / `hero` | 450 ms | fondu enchaîné du billboard |
| `--cv-dur-shimmer` | 1,2 s linéaire | squelette (seule boucle infinie autorisée, avec le spinner) |
| `--cv-dur-billboard` | 8 s | rotation du billboard |
| `--cv-dur-upnext` | 10 s | décompte Épisode suivant |
| `--cv-ease-standard` / `standard` | `cubic-bezier(.2,0,0,1)` | entrées |
| `--cv-ease-exit` / `exit` | `cubic-bezier(.3,0,1,1)` | sorties (≈ 70 % de la durée d'entrée) |
| `--cv-ease-inout` / `inOut` | `cubic-bezier(.4,0,.2,1)` | déplacements, défilement de rangée |
| `--cv-ease-sheet` / `sheet` | `cubic-bezier(.32,.72,0,1)` | feuilles du bas |

**INTERDIT** : ressort, dépassement, `filter` ou `scale` animés sur une vue entière, animation de plus de 450 ms (hors fondus d'arrière-plan et Ken Burns), tilt, reflet qui suit le pointeur.

### 8.2 Chorégraphies

| Moment | Propriétés | Durée, courbe |
|---|---|---|
| Changement de vue (web) | opacité 0 → 1 + translateY(8 → 0) | 200 ms, standard |
| Page poussée (APK) | `CvPageTransitionsBuilder` : fondu + glissement 16 dp (TV 8 dp) | 300 ms (TV 200 ms), standard |
| Entrée des rangées | `cv-rise-in` (opacité + translateY 12), 3 premières rangées, décalage 40 ms plafonné à 200 | 300 ms |
| Billboard | fondu enchaîné de 2 images | 450 ms |
| Billboard TV qui se réduit | hauteur 58 % → 36 % (`transform` sur le contenu, `height` sur le conteneur) | 300 ms, inOut |
| Survol, focus de carte | `scale`, `box-shadow` | 120 ms, standard |
| Rail desktop / TV | largeur (conteneur superposé), libellés en fondu 120 ms avec 60 ms de retard | 300 ms |
| Topbar | fond (verre) au défilement ; masquage translateY(−100 %) | 200 ms |
| Feuille | translateY(100 % → 0) / sortie | 300 ms sheet / 200 ms exit |
| Modale, dialogue | scale .98 → 1 + fondu / sortie | 300 ms / 200 ms |
| Menu | translateY(−4 → 0) + fondu | 120 ms |
| Toast | translateY(8 → 0) + fondu ; remplacement en fondu 150 ms | 200 ms |
| Contrôles du lecteur | fondu (+ 8 dp APK) | 200 ms in, 300 ms out |
| Passer | translateX(16 → 0) + fondu ; barre `cv-drain` sur la durée du segment | 240 ms |
| Changement de saison | fondu enchaîné, hauteur minimale réservée | 180 ms |
| Écran de fin | vidéo réduite à 40 % | 300 ms, standard |

### 8.3 Mouvement réduit

Sources : `prefers-reduced-motion: reduce`, réglage « Réduire les animations » (`body.no-animations`, existant, ou `html.cv-reduce-motion`), APK `MediaQuery.disableAnimations` (le réglage de l'app injecte `MediaQuery(disableAnimations: true)` dans `MaterialApp.builder`).
- `tokens.css` ramène les durées à .01 ms (les `transitionend` continuent d'arriver) et les échelles à 1. APK : `CvMotion.of(context, d)` rend `Duration.zero`, `CvMotion.scaleOf` rend 1, et `CvPageTransitionsBuilder` ne fait plus rien.
- Pas de Ken Burns, pas de rotation du billboard, pas de bande-annonce automatique, pas de confettis, défilement instantané, squelette figé en `surface-2`.
- **Le focus garde l'anneau et perd seulement l'échelle.**
- « Réduire les animations » coupe aussi le flou (verre peint), comme aujourd'hui.

---

## 9. Performance

### 9.1 Budgets

| Format | Surfaces floutées visibles | Image | Autres |
|---|---|---|---|
| Téléphone (web, APK) | ≤ 2 (barre d'onglets + mini-lecteur, ou topbar + feuille) | 60 i/s | — |
| Tablette | ≤ 1 | 60 i/s | rail et mini-lecteur opaques |
| Desktop web | ≤ 2, aire floutée ≤ 25 % du viewport | 60 i/s | — |
| TV | **0** (PerfMode forcé) | 60 i/s en D-pad sur Mali-G31 : build < 8 ms et raster < 8 ms en défilement de l'accueil | une seule ombre de focus à l'écran |
| Lecteur (tous) | **0** au-dessus de la vidéo | — | aucun `setState` global à la cadence de la position |

### 9.2 Web

- Aucun `backdrop-filter` dans un élément qui défile (`.cv-row__track`, grilles, listes) ; on n'anime jamais le rayon du flou (on anime l'opacité du calque).
- Animations limitées à `transform` et `opacity` ; barres de progression par `transform: scaleX()` ; jamais `width`.
- `IntersectionObserver` pour la topbar, les flèches de rangée, la rotation et la bande-annonce du billboard ; `content-visibility:auto` sur les grilles longues ; images `loading="lazy" decoding="async"` avec `srcset` (1x/2x).
- Un seul `requestAnimationFrame` actif à la fois pour le lecteur ; aucun écouteur `pointermove` global.
- `tv-nav.js` n'est chargé que sur TV ; les nouvelles feuilles sont chargées dans l'ordre §10.2.1, `?v=` incrémenté à chaque livraison.

### 9.3 APK

- `BackdropFilter` uniquement via `GlassBlur` (qui respecte PerfMode), jamais dans un élément de `ListView`/`GridView`, ni sur le rail, ni dans le lecteur. **PerfMode actif par défaut si `DeviceProfile.isTv` ou `lowRam`** (surcharge manuelle conservée).
- Un seul `ClipRRect` par carte, `RepaintBoundary` par carte et par rangée, aucune `Opacity` animée par carte (pas de `saveLayer`), `memCacheWidth = decodeCap(...)` sur toutes les images, avatars compris.
- `Selector` / `ValueListenableBuilder` sur la tranche utile, jamais `context.watch<AppState>()` global dans un écran de liste ; valeurs haute fréquence (position, tampon, id en cours) dans des `ValueNotifier` dédiés à 4 Hz max.
- Hauteurs fixes (`itemExtent`, `mainAxisExtent`), jamais `IntrinsicHeight` dans une liste.
- Timers d'accueil (carrousel) en pause si l'onglet n'est pas visible, si une route recouvre l'accueil, si un descendant a le focus ou si un doigt est posé.
- Arrière-plans flous : `ImageFiltered` une seule fois sur une image décodée à 240 px dans un `RepaintBoundary`.
- Aucun I/O synchrone ni appel réseau dans `build` ; chaque requête UI a sa garde `mounted` + numéro de séquence.

### 9.4 Compteurs CI (ne doivent jamais augmenter)

| Compteur | Commande | Cible |
|---|---|---|
| `!important` hors `tokens.css` | `tools/css_lint.py` | 0 à terme (mesure de départ au lot 0 : 670 dans `style.css`) |
| Littéraux `#hex` et `rgba(` hors `tokens.css` dans les CSS neuves | `tools/css_lint.py` | 0 dans `shell.css`, `components.css`, `catalog.css`, `detail.css`, `player.css`, `sections.css` |
| `backdrop-filter` | `tools/css_lint.py` | 231 → décroissant |
| `fontSize:` littéraux (APK) | `grep -rc "fontSize:" lib/` | 845 → décroissant |
| `Color(0x` hors `cv_tokens.dart` | `grep -rc "Color(0x" lib/` | 581 → décroissant |
| `CV.` (alias) | `grep -rc "CV\." lib/` | 1 355 → décroissant |
| `BackdropFilter` / `GlassBlur(` | `grep -rc` | 61 → décroissant |

Contrôle d'APK frais (mémoire « build périmé ») : après chaque build, `grep` d'une chaîne neuve dans `libapp.so` ; un build de 30 s au lieu de ~200 s est suspect (cache Gradle).

---

## 10. Correspondance (fichiers, classes, widgets)

### 10.1 Fichiers livrés

| Livrable | Destination | Propriétaire |
|---|---|---|
| `design/tokens.css` | `static_next/css/tokens.css` (copie exacte) | W0 |
| `design/cv_tokens.dart` | `flutter_app/lib/src/design/cv_tokens.dart` (copie exacte) | A0 |
| Bloc d'alias CSS (§10.2.2) | `static_next/css/cv-legacy.css` | W0 |
| `@font-face` (§10.2.2) | `static_next/css/fonts.css` + `static_next/fonts/` | W0 |

### 10.2 Web (`static_next/`)

#### 10.2.1 Ordre de chargement (`index.html`)

1. script inline de détection TV (§4.2) ;
2. `fonts.css` (dès que les fichiers existent) + `<link rel="preload">` d'Inter ;
3. **`tokens.css`** ;
4. `style.css` (hérité, en déclin) ;
5. **`cv-legacy.css`** (alias, DOIT suivre `style.css`) ;
6. `motion.css`, `auth.css`, `bubbles.css` (hérités) ;
7. `shell.css` → `components.css` → `catalog.css` → `detail.css` (réécrit) → `sections.css` → `player.css` (nouveaux, **après** l'hérité pour gagner sans `!important`).

Chaque lien porte `?v=AAAAMMJJxx`, incrémenté à chaque modification. Les liens Google Fonts (Inter + Manrope) sont retirés quand `fonts.css` est en place ; Manrope n'est plus utilisée.

#### 10.2.2 `cv-legacy.css` et `fonts.css` (contenu exact)

```css
/* cv-legacy.css — alias des variables historiques de style.css vers les
   jetons v3. Chargé JUSTE APRÈS style.css : ses :root (l. 9, 5471, 5893,
   8518) sont ainsi écrasés sans les réécrire. Les 9 266 lignes existantes
   prennent tout de suite les nouveaux contrastes et neutres. */
:root {
  --bg: var(--cv-bg);
  --bg2: var(--cv-surface-1);
  --bg3: var(--cv-surface-2);
  --surface: var(--cv-surface-1);
  --surface2: var(--cv-surface-2);
  --border: var(--cv-stroke-1);
  --glass-border: var(--cv-stroke-2);
  --accent: var(--cv-accent);
  --accent2: var(--cv-accent-hover);
  --accent-rgb: var(--cv-accent-rgb);
  --gold: var(--cv-gold);
  --text: var(--cv-text-1);
  --text2: var(--cv-text-2);
  --text3: var(--cv-text-3);          /* 2,10:1 → 6,60:1 */
  --muted: var(--cv-text-3);          /* utilisé 13 fois, jamais défini */
  --danger: var(--cv-danger);
  --success: var(--cv-success);
  --radius: var(--cv-r-sm);
  --radius-lg: var(--cv-r-lg);
  --transition: var(--cv-dur-base) var(--cv-ease-standard);
  --shadow-card: var(--cv-e2);
  --shadow-modal: var(--cv-e3);
  --font: var(--cv-font);
  --dj1: var(--cv-dj-1);
  --dj2: var(--cv-dj-2);
  --dj3: var(--cv-accent);
  /* verre historique → valeurs sobres (le flou lui-même disparaît au lot Coque) */
  --lg-sat: 150%;
  --lg-bg: var(--cv-fill-1);
  --lg-bg-2: var(--cv-fill-2);
  --lg-brd: var(--cv-stroke-2);
  --lg-hi: var(--cv-sheen);
  --lg-sheen: linear-gradient(135deg, rgba(255, 255, 255, .07) 0%, rgba(255, 255, 255, 0) 60%);
  --lg-shadow: var(--cv-e2);
  --lg1: var(--cv-fill-1);
  --lg2: var(--cv-fill-2);
  --lg3: var(--cv-fill-3);
  --lgb: var(--cv-stroke-2);
}
/* À ajouter AU LOT COQUE seulement (le rail v3 doit exister) :
   :root { --sidebar-w: var(--cv-nav-w); } */
```

```css
/* fonts.css — Inter 4.1 embarquée (OFL). */
@font-face { font-family: "Inter"; font-style: normal; font-weight: 100 900; font-display: swap;
  src: url("/static/fonts/InterVariable.woff2") format("woff2"); }
@font-face { font-family: "Inter"; font-style: italic; font-weight: 100 900; font-display: swap;
  src: url("/static/fonts/InterVariable-Italic.woff2") format("woff2"); }
```

#### 10.2.3 Fichiers, fonctions et actions

| Fichier | Contenu v3 | Fonctions ou sélecteurs existants concernés | Propriétaire |
|---|---|---|---|
| `index.html` | détection TV, ordre des feuilles, `nav.cv-tabbar`, `data-tier` sur `.nav-item`, lien « Aller au contenu » (`.cv-skip-link`), swatches d'accent (4 + Personnalisée), suppression de `#scan-btn`, `#count-badge` de la topbar | `#sidebar`, `#topbar`, `.accent-swatch` | W0 (tête, swatches), W1 (coque) |
| `js/app.js` · réglages | `cvAccentTokens()`, migration de l'accent, `html.perf`, `data-cv-density`, réglage Mode TV | `_SETTINGS_DEF` (`accent: "#4FC3FF"`), `_applyAppSettings()` (ne pose **plus** `--accent`), `_syncAccentUI()` | W0 |
| `css/shell.css` | rail et barre latérale, topbar, barre d'onglets, feuille Plus, mini-lecteur, champ et panneau de recherche, `.view`, `.cv-page-head` | remplace les blocs coque de « LIQUID GLASS » et « PREMIUM 2027 » (`#sidebar`, `.nav-item`, `#topbar`, `padding-top: 88/90px !important`, dégradés violet et cyan du `body`) et `.nav-item` de `motion.css` | W1 |
| `js/app.js` · navigation | focus rendu (`data-focus-id`), bascule barre latérale, feuille Plus, route `#/film` | `setView()`, `window.navPush`, `window.navBack`, `popstate` | W1 |
| `js/tv-nav.js` (nouveau) | navigation spatiale, rail TV, Retour, touches média | `data-nav-row`, `data-nav-col`, `navBack()` | W1 |
| `css/components.css` | boutons, badges, cartes (affiche, paysage, Top 10, tuile, cercle, Voir tout), rangée, billboard, menu, modale, feuille, dialogue, toast, états | — | W2 |
| `js/app.js` · accueil | markup `cv-*`, `data-nav-*`, roving tabindex, actions rapides, suppression de la carte de survol riche | `loadHome()`, `buildHero()`, `buildRow()`, `makeRowCard()`, `showHoverCard()` (supprimée), `toast()` | W2 |
| `css/catalog.css` | barre de chips, grille, panneau de filtres, sous-navigation segmentée | `.genre-chip`, `.lib-sort-btn`, grilles `.card` | W3 |
| `js/app.js` · catalogue | `buildBillboard()` → même composant que l'Accueil ; grilles `cv-card--grid` | `buildBillboard()` et rendu des grilles | W3 |
| `css/detail.css` (réécrit) | fiche, ligne d'état, À suivre, saisons, épisodes, personne | `#detail-overlay`, `.detail-modal.dx`, `.dx-*`, `.pep-*`, `.season-tab`, `.ep-card`, `.dx-activity` (supprimé) | W4 |
| `js/app.js` · fiches | `.cv-detail`, route, `PlaybackResolver` web, épisodes | `openMovieDetail()`, `openSeriesDetail()`, `showSeason()`, `_skipDetailTrailerKey()` | W4 |
| `css/player.css` (extrait de `style.css`) | `.cv-player`, scrubber, Passer, Épisode suivant, Vous regardez, écran de fin, panneaux, OSD | `#player-overlay`, `.player-controls`, `.seekbar`, `#player-skip-btn`, `.player-next-ep`, `.player-ep-panel` | W5 |
| `js/player.js` | comportements du lecteur v3 | module `Player` | W5 |
| `css/sections.css` | musique, réglages, profil, demandes, idées, communauté, Canal, Direct, Guide, YouTube, clips | vues `#view-music`, `#view-settings`, `#view-profile`, `#view-requests`… | W6 |
| `js/music.js`, `js/app.js` · sections | markup des sections secondaires | rendus des vues correspondantes | W6 |
| `tools/css_lint.py`, `tools/check_tokens_parity.py` | compteurs, parité | — | W0 |

#### 10.2.4 Registre des classes web (contrat entre agents)

| Composant | Classes | Propriétaire |
|---|---|---|
| Boutons | `.cv-btn` + `--play` `--secondary` `--accent` `--ghost` `--danger`, tailles `--sm` `--lg` ; `.cv-iconbtn` + `--bare` `--lg` ; états `[aria-pressed]`, `[aria-busy]`, `[aria-disabled]`, `:disabled` | W2 |
| Cartes | `.cv-card` + `--landscape` `--top10` `--grid` `--tile` `--person` `--more` ; éléments `__link` (focusable) `__art` `__img` `__badge-a` `__badge-b` `__watched` `__progress` (var `--p`) `__actions` `__title` `__meta` `__numeral` ; états `.is-unavailable` `.is-offline` `.is-dimmed` | W2 |
| Badges, progression | `.cv-badge` + `--new` `--new-ep` `--top` `--watched` `--progress` `--tech` `--rating` `--live` `--unavailable` `--offline` `--not-downloaded` `--request` ; `.cv-watched` ; `.cv-progress` (+ `--on-image`) | W2 |
| Chips, segments | `.cv-chip` (+ `--removable`, `[aria-pressed]`), `.cv-chipbar`, `.cv-seg`, `.cv-seg__item[aria-selected]` | W3 (W2 pour `.cv-seg`) |
| Rangée, grille | `.cv-row` `__head` `__title` `__count` `__more` `__track` `__arrow--prev` `__arrow--next` ; `.cv-grid` | W2 / W3 |
| Billboard | `.cv-billboard` `__media` `__img` `__video` `__content` `__kicker` `__logo` `__title` `__meta` `__synopsis` `__actions` `__controls` `__pager` `__dot` ; `.is-reduced` `.is-following` (TV) | W2 |
| Coque | `.cv-rail` `__item` `__label` `__badge` `__section` `.is-open` ; `html.cv-rail-pinned` ; `.cv-tabbar` `__item` ; `.cv-topbar` `.is-scrolled` `.is-hidden` ; `.cv-more-sheet` ; `.cv-miniplayer` ; `.cv-search`, `.cv-search-panel`, `.cv-search-panel__row` ; `.cv-page-head` | W1 |
| Fiche | `.cv-detail` `__hero` `__titleblock` `__status` `__cta` `__actions` `__synopsis` `__facts` `__cast` `__notes` `__upnext` ; `.cv-season-tabs` ; `.cv-episodes`, `.cv-episode` + `.is-watched` `.is-progress` `.is-next` `.is-unavailable` | W4 |
| Couches | `.cv-menu` `__item` `__sep` ; `.cv-modal`, `.cv-sheet` (+ `--side`), `.cv-veil`, `.cv-dialog` ; `.cv-toast` + `--success` `--info` `--warning` `--error`, `__icon` `__text` `__action` | W2 |
| États | `.cv-skel` (tokens), `.cv-empty`, `.cv-error`, `.cv-offline-banner`, `.cv-unavailable-banner` | W2 |
| Formulaires | `.cv-field`, `.cv-switch`, `.cv-slider`, `.cv-select`, `.cv-setting`, `.cv-group` | W6 |
| Lecteur | `.cv-player` `__scrim--top` `__scrim--bottom` `__top` `__center` `__bottom` ; `.cv-scrubber` `__track` `__buffer` `__played` `__thumb` `__chapter` `__preview` ; `.cv-skip`, `.cv-upnext`, `.cv-still-watching`, `.cv-endscreen`, `.cv-player-panel`, `.cv-osd` | W5 |
| Navigation | attributs `data-nav-row`, `data-nav-col`, `data-nav-last`, `data-focus-id` | W1 (spécification), tous (usage) |

#### 10.2.5 Alias d'anciens sélecteurs (lot 1 en CSS seul, sans toucher au JS)

Chaque nouvelle feuille peut d'abord styler l'ancien sélecteur **et** la nouvelle classe (`.row-card, .cv-card { … }`), puis le JS passe à la nouvelle classe et l'ancien sélecteur est retiré.

| Ancien sélecteur | Nouveau composant |
|---|---|
| `#hero`, `#hero-content`, `#hero-btns`, `.billb` | `.cv-billboard` |
| `.hero-btn-play`, `.dx-play`, `.btn-play`, `.btn-accent` (CTA de lecture) | `.cv-btn--play` |
| `.hero-btn-info`, `.hero-side-btn` | `.cv-btn--secondary`, `.cv-iconbtn` |
| `.dx-iconbtn`, `.icon-btn`, `.player-btn`, `.pl-iconbtn` | `.cv-iconbtn`, `.cv-iconbtn--bare` |
| `.home-row`, `.home-row-title`, `.row-track`, `.row-track-wrapper`, `.row-scroll-btn`, `.trend-home-row` | `.cv-row`, `__title`, `__track`, `__arrow` |
| `.row-card`, `.card`, `.card-poster`, `.row-card-img`, `.row-card-placeholder` | `.cv-card` |
| `.row-card-wide`, `.row-card-inprogress`, `.row-card-progress(-fill)`, `.card-progress` | `.cv-card--landscape`, `.cv-progress` |
| `.top10-card` | `.cv-card--top10` |
| `.hero-badge`, `.row-card-qual-4k`, `.dx-pill`, `.dx-pill-gold`, `.dx-pill-age`, `.billb-pill`, `.rqd-badge`, `.livetv-badge` | `.cv-badge--*` |
| `.card-rating`, `.card-hover` | supprimés (note hors de l'affiche ; actions rapides) |
| `.genre-chip`, `.lib-sort-btn`, `.rq-tab`, `.recap-period-btn` | `.cv-chip`, `.cv-seg__item` |
| `.season-tabs`, `.season-tab`, `.pep-season-tab` | `.cv-season-tabs` |
| `.episodes-list`, `.pep-list`, `.pep-card`, `.ep-card` | `.cv-episodes`, `.cv-episode` |
| `#detail-overlay`, `.detail-modal.dx`, `.dx-top*`, `.dx-cast`, `.dx-info`, `.cast-card`, `.similar-card` | `.cv-detail`, `__hero`, `__cast`, `__facts`, `.cv-card--person`, `.cv-card` |
| `.overlay`, `.fs-modal`, `.recap-modal`, `.am-sheet`, `.dev-panel` | `.cv-modal`, `.cv-sheet` |
| `.toast` | `.cv-toast` |
| `.search-wrap`, `#search-overlay`, `.so-list-item` | `.cv-search`, `.cv-search-panel`, `__row` |
| `.hdr-dd-btn`, `.hdr-dd-item`, `.psm-item` | `.cv-menu`, `.cv-menu__item` |
| `.seekbar`, `.player-skip-btn`, `.player-btn-skip`, `.player-next-ep`, `.pne-progress-*`, `.player-ep-panel` | `.cv-scrubber`, `.cv-skip`, `.cv-upnext`, `.cv-player-panel` |
| `.skel` | `.cv-skel` |

### 10.3 APK (`flutter_app/`)

#### 10.3.1 Fichiers et classes

| Fichier | Contenu v3 | Existant concerné | Propriétaire |
|---|---|---|---|
| `lib/src/design/cv_tokens.dart` | jetons, `cvTheme()`, `CvButtonStyles`, `CvPageTransitionsBuilder` | — | A0 |
| `lib/src/theme.dart` | `CV` devient un **alias sans `@Deprecated`** (sinon des centaines d'infos analyzer) ; `buildTheme()` renvoie `cvTheme()` (retirer alors l'import `google_fonts` devenu inutile) ; `PerfMode` par défaut ON si TV ou `lowRam` ; `GlassBlur`, `decodeCap` conservés | `CV`, `buildTheme`, `PerfMode` | A0 |
| `lib/main.dart` | `MaterialApp.builder` (§10.3.2) ; `_Splash` sur `CvColors.bg` | `CineVaultApp`, `_Splash` | A0 |
| `pubspec.yaml`, `assets/fonts/` | polices (§10.3.2) ; `google_fonts` retiré quand les TTF sont présents | — | A0 |
| `lib/src/responsive.dart` | `DeviceProfile` + `lowRam` ; `Responsive.posterWidth` → `CvSizes.posterWidth`, `pagePadding` → `CvSpace.gutterFor`, `heroHeight` → `CvSizes.billboardHeight` | `DeviceProfile`, `Responsive` | A0 |
| `android/.../MainActivity.kt`, `res/values/colors.xml` (`cv_bg`), `res/drawable*/launch_background.xml` | `lowRam` dans la carte `profile` ; splash `#090B10` | canal `cinevault/device` | A0 |
| `lib/src/widgets.dart` | `CvFocusStyle` v3 (§7.3) et écart opaque dans `CvFocusable` | `CvFocusStyle`, `CvFocusable` | A0 |
| `lib/src/design/cv_components.dart` (nouveau) | `CvButton`, `CvIconButton`, `CvBadge`, `CvWatchedDisc`, `CvProgressBar`, `CvChip`, `CvSegmented` | — | A0 |
| `lib/src/design/cv_feedback.dart` (nouveau) | `CvToast`, `CvSheet`, `CvConfirm`, `CvMenu`, `CvSkeleton` (+ `CvSkeletonScope`), `CvEmpty`, `CvError`, `CvOfflineBanner` | — | A0 |
| `lib/src/glass.dart` | adaptateurs à **même signature** : `AccentButton` → `CvButton`, `glassSnack` → `CvToast.show`, `GlassDropdown` → `CvMenu`, `confirmGlass` → `CvConfirm` ; `Glass` → décorations `CvDecorations` | `Glass`, `glassSnack`, `confirmGlass`, `GlassDropdown`, `AccentButton` | A0 |
| `lib/src/screens/main_shell.dart` + `lib/src/design/cv_shell.dart` (nouveau) | `CvTabBar` (Profil → **Plus**), `CvRail(tablet|tv)`, `CvTopBar`, `CvMoreSheet`, `CvMiniPlayer`, pile Retour (`PopScope`) | `_FloatingGlassNav`, `_SideNav`, `_NavItem`, `_MiniPlayer`, `_VideoMiniBar`, `_dest`, `_phoneDest` | A1 |
| `lib/src/widgets.dart`, `lib/src/design/cv_row.dart` (nouveau) | `PosterCard` v2 (slots A-D, `unavailable`, `newEpisodes`, `rating` sort de l'affiche), `LandscapeCard`, `TopTenCard` (contour or), `SquareTile`, `PersonCircle`, `CvRow`, `CvRowHeader` (adaptateur de `SectionTitle`), `CvBillboard` | `PosterCard`, `TopTenCard`, `SectionTitle`, `_Row`, `_HeroCarousel`, `_HeroSlide`, `_TrendCard` | A2 |
| `home_screen.dart`, `catalog_screen.dart`, `search_screen.dart` | accueil, catalogue, recherche, `CvSearchField`, `CvTvKeyboard` | `_CatChip`, `_ResultRow` | A2 |
| `detail_screen.dart`, `series_detail_screen.dart`, `tmdb_detail_screen.dart`, `actor_screen.dart`, `creator_screen.dart`, `director_screen.dart` + `lib/src/design/detail_scaffold.dart` (nouveau) | `DetailScaffold`, `DetailHero`, `PlaybackCta` + `PlaybackResolver`, `PersonalStatusLine`, `UpNextTile`, `ActionRow`, `FactsList`, `CvSeasonBar`, `EpisodeTile`, `PersonScreen` | `MovieDetailScreen`, `SeriesDetailScreen`, `_PlexEpisodeTile` | A3 |
| `player_screen.dart` (+ fichiers extraits sous `lib/src/screens/player/`) | `PlayerController`, `PlayerChrome`, `CvScrubber`, `SkipPill`, `UpNextCard`, `StillWatchingView`, `EndScreen`, `PlayerSheet`, `SubtitleLayer` ; `ValueNotifier` 4 Hz | `PlayerScreen` | A4 |
| `music_screen.dart`, `settings_screen.dart`, `profile_screen.dart`, `requests_screen.dart`, `live_tv_screen.dart`, `tv_guide_screen.dart`, `canal_tv_screen.dart`, `downloads_screen.dart`, écrans admin | sections secondaires, `CvSettingTile`, `CvGroupCard` | — | A5 |

#### 10.3.2 Branchements exacts

```dart
// main.dart — CineVaultApp.build
return MaterialApp(
  title: 'CinéVault',
  debugShowCheckedModeBanner: false,
  navigatorKey: appNavigatorKey,
  navigatorObservers: [routeObserver],
  theme: cvTheme(),                                   // défaut téléphone
  builder: (context, child) {
    final size = MediaQuery.sizeOf(context);
    final format = CvFormat.resolve(
        width: size.width, isTv: DeviceProfile.isTvFor(size.width, size.height));
    Widget app = Theme(
      data: cvTheme(format: format),
      child: ScreensaverHost(child: child ?? const SizedBox.shrink()),
    );
    app = MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3, child: app);
    // Réglage « Réduire les animations » de l'app (s'il existe) :
    // app = MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: app);
    return app;
  },
  home: const _Root(),
);
```

```yaml
# pubspec.yaml — flutter:
  fonts:
    - family: Inter
      fonts:
        - asset: assets/fonts/Inter-Regular.ttf
          weight: 400
        - asset: assets/fonts/Inter-Medium.ttf
          weight: 500
        - asset: assets/fonts/Inter-SemiBold.ttf
          weight: 600
        - asset: assets/fonts/Inter-Bold.ttf
          weight: 700
    - family: InterDisplay
      fonts:
        - asset: assets/fonts/InterDisplay-ExtraBold.ttf
          weight: 800
        - asset: assets/fonts/InterDisplay-Black.ttf
          weight: 900
```

```dart
// theme.dart — alias de compatibilité (les ~50 écrans compilent sans changement)
class CV {
  static const bg = CvColors.bg;            // était 0xFF05070A
  static const bg2 = CvColors.surface1;     // était 0xFF0A0E14
  static const surface = CvColors.surface1; // était 0xFF10151D
  static const accent = CvColors.accent;
  static const gold = CvColors.gold;
  static const text = CvColors.text1;
  static const text2 = CvColors.text2;      // était blanc 80 % (alpha)
  static const text3 = CvColors.text3;      // était blanc 50 % (alpha)
  static const glassBorder = CvColors.stroke2;
  static List<Color> glassFill = const [Color(0x14FFFFFF), Color(0x05FFFFFF)]; // inchangé, disparaît avec Glass
}
ThemeData buildTheme() => cvTheme(); // le format réel est posé par MaterialApp.builder
```

- **PerfMode** : `await DeviceProfile.load();` **avant** `PerfMode.load()` (plus de `Future.wait` commun) ; si la préférence `perf_mode` n'existe pas, `PerfMode.on.value = DeviceProfile.isTv || DeviceProfile.lowRam`.
- **Transition de page** : fournie par le thème (`CvPageTransitionsBuilder`) ; plus de `ZoomPageTransitionsBuilder` ni de `FadeForwards` (800 ms).
- **Splash natif** : `cv_bg` = `#090B10` dans `colors.xml` et `launch_background.xml` ; `_Splash` sur `CvColors.bg`, logo 112 dp à la même position, spinner après 600 ms.

#### 10.3.3 Registre des widgets APK (contrat entre agents)

| Widget | Paramètres clés | Propriétaire |
|---|---|---|
| `CvButton.play / secondary / accent / ghost / danger` | `label`, `icon`, `onPressed`, `size: CvButtonSize`, `loading`, `autofocus`, `focusNode`, `disabledReason` | A0 |
| `CvIconButton` | `icon`, `tooltip` (obligatoire), `onPressed`, `toggled`, `round` (défaut true), `progress` | A0 |
| `CvBadge` | `kind: CvBadgeKind {newBadge, newEpisode, top, watched, progress, tech, rating, live, unavailable, offline, notDownloaded, request}`, `label`, `onImage` | A0 |
| `CvWatchedDisc`, `CvProgressBar` | `size` ; `value`, `onImage` | A0 |
| `CvChip`, `CvSegmented<T>` | `selected`, `onSelected`, `removable`, `count` ; `segments`, `selected`, `onChanged` | A0 |
| `CvToast.show` | `(context, message, {CvToastKind kind, String? action, VoidCallback? onAction})` | A0 |
| `CvSheet.show`, `CvConfirm.show`, `CvMenu` | titre, contenu ; `destructive` ; items | A0 |
| `CvSkeleton`, `CvEmpty`, `CvError`, `CvOfflineBanner` | forme ; icône, titre, message, action ; `onRetry` | A0 |
| `CvTabBar`, `CvRail`, `CvTopBar`, `CvMoreSheet`, `CvMiniPlayer` | `index`, `destinations`, `onSelect` ; `mode: tablet|tv` | A1 |
| `PosterCard` (v2), `LandscapeCard`, `TopTenCard`, `SquareTile`, `PersonCircle` | `item`, `progress`, `watched`, `isNew`, `newEpisodes`, `quality`, `unavailable`, `showTitle`, `onTap`, `onLongPress`, `autofocus` | A2 |
| `CvRow`, `CvRowHeader`, `CvBillboard` | `title`, `count`, `onSeeAll`, `itemCount`, `itemBuilder`, `landscape` ; `items`, `reduced` (TV), `followFocus` | A2 |
| `CvSearchField`, `CvTvKeyboard` | `controller`, `onSubmitted` ; `onKey`, `onVoice` | A2 |
| `DetailScaffold`, `DetailHero`, `PlaybackCta`, `PlaybackResolver`, `PersonalStatusLine`, `UpNextTile`, `ActionRow`, `FactsList`, `CvSeasonBar`, `EpisodeTile`, `PersonScreen` | `PlaybackState {target, position, duration, watched, finished, localPath}` | A3 |
| `PlayerChrome`, `CvScrubber`, `SkipPill`, `UpNextCard`, `StillWatchingView`, `EndScreen`, `PlayerSheet`, `SubtitleLayer` | `ValueListenable` de position, tampon, lecture, segments | A4 |
| `CvSettingTile`, `CvGroupCard`, `CvListRow` | `icon`, `title`, `subtitle`, `trailing`, `onTap` | A5 |

### 10.4 Correspondance jetons → cibles de recherche (pour les grep de revue)

| Web | APK | Interdit après migration |
|---|---|---|
| `var(--cv-bg)` … `var(--cv-surface-3)` | `CvColors.bg` … `surface3` | `#0a0a0a`, `#070708`, `#05070A`, `rgba(255,255,255,.0x)` comme fond |
| `var(--cv-text-1..3)` | `CvColors.text1..3` | `rgba(160,160,160,.4)`, `0x80FFFFFF`, `0xCCFFFFFF` |
| `var(--cv-accent)` | `CvColors.accent`, `colorScheme.primary` | `#64c8ff`, `#4FC3FF` écrit en dur |
| `var(--cv-gold)` | `CvColors.gold` | `#e8a020`, `#F5C518`, `0xFFE8B84B` en dur |
| `var(--cv-sp-*)`, `var(--cv-gutter)` | `CvSpace.*` | px « magiques » dans un bloc neuf |
| `font: var(--cv-type-*)`, `.cv-t-*` | `CvType.*`, `textTheme` | `fontSize:` et `font-size` hors jetons |
| `var(--cv-dur-*)`, `var(--cv-ease-*)` | `CvMotion.*` | `.3s cubic-bezier(.22,1,.36,1)` et autres ressorts |

### 10.5 Source unique et parité

- `design/tokens.json` (à créer par W0 et A0 au lot 0, dans le dépôt, hors `static/`) décrit chaque jeton (nom, valeur par format). `tools/gen_tokens.py` (~120 lignes) régénère `tokens.css` et `cv_tokens.dart` ; en attendant, ces deux fichiers font foi.
- `tools/check_tokens_parity.py` compare les couleurs des deux fichiers (`--cv-surface-1` ⇄ `CvColors.surface1`, alias `new`→`newBadge`, `new-ep`→`newEpisode`, `glass-bg`→`glassFill`) et **échoue** si un jeton n'existe que d'un côté ou si une valeur diffère. État livré : 53 couleurs identiques ; seul `--cv-ambient` (variable d'exécution) n'a pas de constante Dart (`CvGradients.heroAmbient`).

---

## 11. Arbitrages

| Sujet | Divergences (specs d'audit, propositions, juges) | Décision | Pourquoi |
|---|---|---|---|
| CTA Lecture | blanc : 5 specs, Cinématique, Épuré ; or : Hybride ; 2 juges sur 3 rejettent l'or | **Blanc** | 19,7:1 sur tout backdrop (l'or se perd sur les images chaudes, Blade Runner) ; déjà en place sur le web et dans l'APK (`AccentButton(filled)`) ; l'or garde sa valeur de marque |
| Accent | `#4FC3FF` / `#64C8FF` (spec catalogue web, défaut JS) | **`#4FC3FF`**, bug C1 corrigé | choix du propriétaire ; supprimer le double cyan |
| Or | `#F5C518` (façon IMDb, 3 specs) / `#E8B84B` / `#e8a020` | **`#E8B84B`** + reflet `#F8E880` et ombre `#C8A030` échantillonnés sur le logo | continuité : c'est `CV.gold` et le corps du « C » |
| Présence de l'or | badges seulement (Cinématique) / partout dont CTA et 4K (Hybride) | logo, kickers, Top 10 en contour dégradé, NOUVEAU, TOP n, ★ ; jamais bouton ni 4K | marque visible sans concurrencer l'action |
| Anneau de focus | cyan (spec catalogue web) / blanc (specs APK, Cinématique, Épuré, Hybride) ; écart transparent (Hybride, `outline-offset`) | **blanc + écart sombre opaque + halo cyan** | cyan sur affiche claire = 1,98:1 ; l'écart transparent disparaît sur une image |
| Contrôles focalisés sur TV | anneau seul / inversion | **inversion blanche** (sauf contrôle déjà blanc, accent ou danger : anneau) | lisible à 3 m, pattern Netflix TV |
| Navigation desktop | barre du haut Netflix (Cinématique) / barre latérale repliable (Hybride, Épuré, spec coque) | **barre latérale 72 ↔ 240** | demandé ; même composant que le rail TV ; plus proche de `#sidebar` |
| 5ᵉ onglet mobile | Plus / Ma liste / Profil / Mon espace / Moi | **Plus** | 14 sections à ranger ; Ma liste est en rangée 2 et en tête de Plus ; Profil = avatar |
| Barre d'onglets | pilule flottante (APK actuel, Épuré APK) / bord à bord | **bord à bord partout** | la pilule mange ~80 dp et heurte le mini-lecteur ; parité web / APK |
| Fiche desktop | page (Hybride, Épuré) / modale (Cinématique) | **modale + route `#/film/:id`** ; page < 1024 et TV | lien partageable et Retour natif sans réécrire `#detail-overlay` |
| Titre sous l'affiche | toujours (Hybride) / jamais en rangée (Cinématique) | grilles, recherche et rangées tactiles : oui ; rangées desktop : au survol et au focus ; TV : zone d'info | bibliothèque lisible sans le bruit d'un tableau de bord |
| Carte aperçu au survol (échelle 1,35, spec accueil web) | proposée / refusée | **non** : actions rapides dans l'affiche après 600 ms | moins coûteux, rien n'est masqué, même modèle qu'au tactile |
| Badges par affiche | 2 (Hybride) / 1 (Cinématique, Épuré) | **1 au repos** + disque + barre ; 4K au survol, au focus, sur la fiche | densité « cinéma » |
| Épisodes | liste (Hybride, Cinématique) / rangée horizontale (Épuré) | **liste** sur téléphone, tablette, desktop ; **rangée** sur TV | naturel au D-pad, compact ailleurs |
| ←/→ sur le billboard TV | changent de diapo (spec accueil APK, Cinématique) / non (Épuré) | **ne changent pas** | D-pad prévisible de Lecture à Plus d'infos |
| Position de la carte focalisée TV | 2ᵉ (specs APK et web, Épuré) / 1ʳᵉ (Hybride, Cinématique) | **1ʳᵉ, à la gouttière** | pas de saut en début de rangée ; aligné sur toutes les rangées |
| Verre | partout (actuel) / 3 matériaux avec `brightness(.6)` (Épuré) / vivant + peint (Hybride, Cinématique) | **vivant + peint**, 0 TV, **0 sur vidéo même en pause**, modales et recherche sans flou | perf Mali-G31 ; règle vérifiable sans exception |
| Lumière d'ambiance | image floutée 64 px permanente (Épuré) / teinte dominante ≤ 12 % (Hybride) | **teinte ≤ 12 %** dans le dégradé du héros ; dégradés violet et cyan du `body` supprimés | l'œuvre colore la fiche, coût GPU nul |
| Avertissement | `#F5A524`, `#F0B840`, `#F59E0B` (proches de l'or) | **`#FF9F43` + icône obligatoire** | HORS LIGNE ≠ NOUVEAU, y compris pour les daltoniens |
| Direct | `#FF4757`, `#FF4D4F`, `#e50914`, `#CC2B31` | fond **`#CC2B31`** + blanc (5,31) ; texte et point **`#FF5A5F`** | jamais de blanc sur un rouge clair |
| Accent personnalisable | 4 préréglages (Hybride) / garde de contraste libre (Cinématique) | **4 préréglages + Personnalisée gardée** (≥ 4,5:1, alerte de teinte) | synthèse des 3 juges : sûr par défaut, liberté conservée |
| Détection TV web | `(hover:none) and (pointer:coarse) and (min-width:900px)` (Hybride) / UA, `?tv=1` | **`?tv=1`, UA, réglage** ; jamais par média-requête | faux positifs sur tablette |
| Échelle TV web | `zoom` JS (Hybride) / racine 24 px (Épuré) / rem (Cinématique) | **unité `--cv-dp` = largeur / 960** | une table dp ; la racine 14 px hérité reste intacte |
| Typographie | Inter variable + Manrope par Google Fonts (actuel) | **Inter embarquée** : variable (web), statique (APK) ; graisses 400-700, 800 titres, 900 Top 10 | aucune dépendance réseau ; statique = fiable sur tous les Android |
| Échelle TV | tvOS (Épuré, body 15 dp) / ×1,35 (specs) / Hybride (body 18 dp) | **Hybride** (body 18 dp) | la plus lisible à 3 m |
| Rayons | 29 valeurs ; affiches 14-22 | **6 valeurs**, affiches 8 (TV 10) | densité bibliothèque, chrome doux du liquid glass |
| Fond | `#05070A` (APK), `#070708` et `#0a0a0a` (web) | **`#090B10`**, splash natif aligné | le cyan paraît naturel, l'or ressort |
| Largeur des cartes | fixe par format / formule cols + peek | **formule + paliers 720-2200**, paysage = 2 colonnes, exception téléphone | alignement des rangées sans saut 201 → 133 à 1024 |
| Retour sur l'accueil | toast « appuie encore » / dialogue | TV : **dialogue Quitter (Annuler)** ; téléphone : sortie système | aucune sortie accidentelle sur TV |
| Épisode suivant | bouton or (Hybride) / blanc | **blanc** avec remplissage 10 s | c'est l'action de lecture, cohérente avec le CTA |
| Passer | reste jusqu'à la fin du segment / s'efface (Épuré) | **s'efface après 8 s**, reste dans le chrome | discret sans perdre l'action |
| « Vous regardez » | avec verre épais (Épuré, un juge) / sans flou (un juge) | **après 10 s de pause, sans flou** | règle « 0 flou sur vidéo » sans exception |
| Masquage des contrôles | 3 s / 4 s | 3 s desktop ; 4 s tactile et TV | temps de lecture à distance |
| Toast | 2,4 s / 3 s / 4 s | **3 s, 5 s avec action** | assez pour lire et annuler |
| « Mon activité » | carte (actuel) | **ligne d'état personnelle** | quasi illisible (≈ 2:1) et redondante |
| Scanner + compteur | dans la topbar | **Admin** | outils d'admin hors de la coque familiale |
| Alias `CV` | `@Deprecated` (Hybride, Cinématique) | alias **sans** annotation + compteur CI | éviter des centaines d'infos analyzer chez 12 agents en parallèle |

---

## 12. Plan de livraison et répartition

**Lot 0 — Fondations** (DOIT être fusionné avant tout autre lot ; les autres agents peuvent préparer leur code en parallèle mais ne fusionnent qu'après).

| Agent | Périmètre | Contrôle de sortie |
|---|---|---|
| **W0** (web) | `tokens.css`, `cv-legacy.css`, `fonts.css` (+ fichiers Inter si récupérables), ordre de chargement, script de détection TV, `cvAccentTokens` + `_SETTINGS_DEF` + migration + swatches, `html.perf`, `data-cv-density`, `tools/css_lint.py`, `tools/check_tokens_parity.py`, `design/tokens.json` | `node --check`, aucune requête `fonts.g*` si Inter est posée, contraste Lighthouse = 0 échec, rendu visuel inchangé hors couleurs |
| **A0** (APK) | `cv_tokens.dart`, `theme.dart` (alias `CV`, `buildTheme`), `main.dart` (builder, splash), polices, `DeviceProfile.lowRam`, PerfMode par défaut, splash natif, `CvFocusStyle` v3, `cv_components.dart`, `cv_feedback.dart`, adaptateurs de `glass.dart` | `flutter analyze` sur les fichiers touchés, box TV réelle en `CvFormat.tv`, chaîne neuve trouvée dans `libapp.so` |

**Lots 1 à 6** (en parallèle après le lot 0)

| Lot | Web | APK |
|---|---|---|
| 1 · Coque | **W1** : `shell.css`, rail, barre latérale, topbar, barre d'onglets, feuille Plus, mini-lecteur, recherche, `tv-nav.js`, focus rendu, suppression des blocs LIQUID GLASS de la coque | **A1** : `CvTabBar`, `CvRail`, `CvTopBar`, `CvMoreSheet`, `CvMiniPlayer`, Retour |
| 2 · Accueil | **W2** : `components.css`, cartes, badges, rangées, billboard, menu, feuilles, toasts, états ; `loadHome`, `buildHero`, `buildRow`, `makeRowCard` | **A2** : `PosterCard` v2, `LandscapeCard`, `TopTenCard`, `CvRow`, `CvBillboard`, accueil |
| 3 · Catalogue et recherche | **W3** : `catalog.css`, chips, grilles, filtres, `buildBillboard` | **A2** (suite) : catalogue, recherche, clavier TV |
| 4 · Fiches | **W4** : `detail.css`, fiche, route, saisons, épisodes, personne | **A3** : `DetailScaffold` et consorts |
| 5 · Lecteur | **W5** : `player.css`, `player.js` | **A4** : découpage de `player_screen.dart` |
| 6 · Sections | **W6** : `sections.css`, musique, réglages (dont l'UI d'accent), profil, demandes, idées, communauté, Canal, Direct, Guide, YouTube, clips | **A5** : musique, réglages, profil, demandes, Direct, Guide, Canal, téléchargements, admin |

Fichiers partagés (`app.js`, `index.html`, `widgets.dart`, `glass.dart`) : modifications **uniquement par remplacements ciblés** (outil Edit), zone relue juste avant, jamais de réécriture complète (CONTRACTS.md).

**Vérification à chaque lot** : captures 390 × 844, 768 × 1024, 1280 × 800, 1440 × 900 et 1920 × 1080 `?tv=1` ; clavier seul (Tab, flèches, Entrée, Échap) ; `prefers-reduced-motion` ; compteurs §9.4 non augmentés ; APK : `flutter analyze`, profil DevTools en défilement de l'accueil sur box (build et raster < 8 ms, 0 `BackdropFilter` sur TV), grep `libapp.so`.

---

## 13. Critères d'acceptation

- [ ] `static_next/css/tokens.css` et `lib/src/design/cv_tokens.dart` sont des copies exactes des livrables ; `check_tokens_parity.py` passe.
- [ ] `#64c8ff` n'existe plus nulle part ; l'accent par défaut est `#4FC3FF`, les valeurs stockées sont migrées.
- [ ] À 390 px : aucun rail, barre d'onglets en bas (Accueil · Films · Séries · Musique · Plus), billboard en affiche portrait, « Plus d'infos » ne déborde plus (corrige `m_01_home`).
- [ ] Sur desktop : billboard et rangées plein cadre, sans boîte ; première carte de chaque rangée alignée sur la gouttière (corrige `d_01_home`, `d_02_movies`).
- [ ] Fiche : pas d'affiche flottante, faits sans carte, une ligne de méta, ligne d'état personnelle, bande-annonce au tap sur mobile (corrige `d_20`, `d_22`, `m_20`).
- [ ] Épisodes : états vu, en cours, prochain et indisponible visibles ; « Marquer vus jusqu'ici » ; retour du lecteur sur l'épisode lu (corrige `d_23`).
- [ ] Toute affiche montre vu, en cours et nouveau **sans survol** ; aucun texte d'information n'utilise `text-3` sur image ou sur verre.
- [ ] Le focus est visible sur une affiche blanche (écart sombre + anneau blanc) au clavier et au D-pad ; le survol n'a jamais d'anneau.
- [ ] TV : `html.tv` / `CvFormat.tv` détectés sans la largeur ; 0 flou ; rail 72 ↔ 260 ; billboard 58 → 36 % qui suit le focus ; ←/→ ne changent pas de diapo ; Retour sur l'Accueil = dialogue avec Annuler.
- [ ] Aucun `backdrop-filter` / `BackdropFilter` au-dessus d'une vidéo, dans une liste, sur le rail ou dans une modale.
- [ ] Le bouton Lecture est blanc partout (billboard, fiche, Épisode suivant) ; aucun bouton n'est en or.
- [ ] HORS LIGNE / INDISPONIBLE portent toujours l'icône `cloud_off` et la couleur `#FF9F43`, jamais le rouge.
- [ ] Mouvement réduit : plus d'échelle ni de rotation ni de Ken Burns, le focus garde son anneau.
- [ ] Compteurs §9.4 : aucun n'a augmenté depuis la mesure du lot 0.

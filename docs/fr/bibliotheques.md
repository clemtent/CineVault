# Bibliothèques : dossiers et noms de fichiers

[Documentation](../README.md) · [Installation](installation.md) · Suite : [Comptes](comptes.md) · [English](../en/libraries.md)

CinéVault ne déplace jamais tes fichiers et ne les renomme jamais. Il lit les dossiers que tu lui
donnes, dans la console : **Bibliothèques**. Un dossier peut être sur n'importe quel disque, ou un
partage réseau comme `\\NAS\Films`.

## Films

Un fichier par film, avec le titre et l'année. Un dossier par film est facultatif.

```text
Films\
  Le Mécano de la General (1926).mkv
  Metropolis (1927)\
    Metropolis (1927) 1080p.mkv
    Metropolis (1927) 4K.mkv        ← un seul film avec deux versions
```

Formats vidéo : `mkv mp4 avi mov wmv m4v flv ts m2ts iso mpg mpeg`.

## Séries

Un dossier par série, puis un dossier par saison.

```text
Séries\
  Ma série (2020)\
    Saison 1\
      Ma série S01E01.mkv
      Ma série S01E02.mkv
    Saison 2\
      Ma série S02E01.mkv
```

`S01E02` et `1x02` sont compris, et les dossiers peuvent s'appeler `Saison 1` ou `Season 1`.

## Sous-titres

Les sous-titres à l'intérieur du fichier vidéo sont lus automatiquement. Tu peux aussi mettre des
fichiers de sous-titres à côté de la vidéo (`srt vtt ass ssa sub smi`), avec la langue dans le nom :

```text
Metropolis (1927).mkv
Metropolis (1927).fr.srt
Metropolis (1927).fr.forced.srt     ← « forced » = seulement les passages en langue étrangère
Metropolis (1927).fr.sdh.srt        ← « sdh » = pour les malentendants
```

## Musique

```text
Musique\
  Nom de l'artiste\
    Nom de l'album\
      01 Première chanson.flac
      01 Première chanson.lrc       ← paroles synchronisées (facultatif)
      cover.jpg                     ← pochette (facultative)
```

Formats : `mp3 m4a flac opus ogg wav aac wma`. Les étiquettes de tes fichiers (titre, artiste,
album, pochette) passent en premier : une musique bien étiquetée donne le meilleur résultat.

Les **clips musicaux** ont leur propre dossier ; nomme-les `Artiste - Titre.mp4`.

## « Autre » et bibliothèques à toi

- **Autre** est une bibliothèque *privée* pour tes vidéos à toi. Elle n'apparaît jamais à
  l'accueil ni dans la recherche, et seuls les comptes que tu autorises peuvent l'ouvrir.
- Tu peux aussi créer tes propres bibliothèques dans la console (« Créer une bibliothèque »).

## Un film est faux ou sans affiche

1. Vérifie le nom : `Titre (Année).ext` règle la plupart des problèmes.
2. Dans le lecteur web, connecté comme administrateur : **Paramètres → Santé de la bibliothèque →
   Corriger la fiche**.
3. Vérifie dans la console que ta clé TMDB est enregistrée et acceptée.

Les nouveaux fichiers sont repérés par l'analyse automatique ; tu peux aussi en lancer une depuis
la console.

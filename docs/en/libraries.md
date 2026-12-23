# Libraries: folders and file names

[Documentation](../README.md) · [Install](install.md) · Next: [Accounts](accounts.md) · [Français](../fr/bibliotheques.md)

CinéVault never moves or renames your files. It reads the folders you give it, from the console:
**Libraries**. A folder can be on any drive, or a network share such as `\\NAS\Movies`.

## Movies

One file per movie, with the title and the year. A folder per movie is optional.

```text
Movies\
  The General (1926).mkv
  Metropolis (1927)\
    Metropolis (1927) 1080p.mkv
    Metropolis (1927) 4K.mkv        ← shown as one movie with two editions
```

Video formats: `mkv mp4 avi mov wmv m4v flv ts m2ts iso mpg mpeg`.

## TV shows

One folder per show, then one folder per season.

```text
Shows\
  My Show (2020)\
    Season 1\
      My Show S01E01.mkv
      My Show S01E02.mkv
    Season 2\
      My Show S02E01.mkv
```

`S01E02` and `1x02` are both understood, and season folders may be named `Season 1` or `Saison 1`.

## Subtitles

Subtitles inside the video file are read automatically. You can also put subtitle files next to the
video (`srt vtt ass ssa sub smi`), with the language in the name:

```text
The General (1926).mkv
The General (1926).en.srt
The General (1926).fr.forced.srt     ← "forced" = only the foreign-language lines
The General (1926).en.sdh.srt        ← "sdh" = for the hard of hearing
```

## Music

```text
Music\
  Artist name\
    Album name\
      01 First song.flac
      01 First song.lrc              ← optional synced lyrics
      cover.jpg                      ← optional album art
```

Formats: `mp3 m4a flac opus ogg wav aac wma`. The tags inside your files (title, artist, album,
cover) are used first, so well-tagged music gives the best result.

**Music videos** have their own folder; name them `Artist - Title.mp4`.

## Other and custom libraries

- **Other** is a *private* library for your own videos. It never appears in Home or search, and
  only the accounts you allow can open it.
- You can also create your own libraries in the console ("Create a library").

## A movie is wrong or missing its poster

1. Check the name: `Title (Year).ext` solves most problems.
2. In the web player, sign in as administrator: **Settings → Library health → Fix the entry**.
3. Check that your TMDB key is saved and accepted in the console.

New files are picked up by the automatic scan; you can also start a scan from the console.

# -*- coding: utf-8 -*-
r"""
Univers / sagas CURÉS (contrat C7) — génère app/data/universes.json.

POURQUOI
────────
Les ordres de visionnage étaient codés en dur à trois endroits (server.py :
_MARVEL = 34 films arrêtés à 2024, sans séries ; _STARWARS = 11 films ; l'APK :
3 univers, 46 entrées). Marvel « en manquait » : aucune série Disney+, rien
depuis Deadpool & Wolverine. Ici, UNE liste de référence lisible (titre + année
+ type film/série, saison au besoin), films ET séries reliés, en ordre de SORTIE
et — quand il a un sens — en ordre CHRONOLOGIQUE de l'histoire.

CE QUE FAIT CE SCRIPT
  - résout chaque entrée en identifiant TMDB (client du projet, cache api_cache) :
    recherche par titre, type imposé, année à ±1 an, titre exact privilégié ;
  - récupère en français titre, date, affiche, fond, synopsis (et, pour une
    entrée « saison », la date et l'affiche de CETTE saison) ;
  - ordre de sortie = tri par date (ordre déclaré en cas d'égalité) ;
  - vérifie que l'ordre chronologique référence exactement toutes les entrées ;
  - affiche les entrées NON RÉSOLUES / AMBIGUËS (à corriger ici avec id=…) ;
  - écrit app/data/universes.json (écriture atomique).

    python scripts/build_universes.py            # résout + écrit
    python scripts/build_universes.py --check    # résout + rapport, n'écrit rien
    python scripts/build_universes.py --only mcu,starwars

Reproductible : relancer après une sortie (nouveau film/série) suffit — il n'y a
qu'à ajouter la ligne dans la bonne liste ci-dessous (et dans CHRONO si besoin).
"""
from __future__ import annotations

import argparse
import datetime as _dt
import json
import os
import re
import sys
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
OUT = ROOT / "app" / "data" / "universes.json"

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass


# ══════════════════════════════════════════════════════════════════════════════
#  DSL des entrées
#  M(titre, année, label)            → film
#  T(titre, année, label, season=n)  → série (entière, ou UNE saison si season=n)
#  id=…      : identifiant TMDB imposé (homonymes, titres piégeux)
#  q=…       : texte de recherche différent du titre de référence
#  key=…     : clé de l'entrée (défaut : titre, + « Sn » pour une saison)
#  year = année de SORTIE du film / de la 1ʳᵉ diffusion de la série (±1 toléré).
# ══════════════════════════════════════════════════════════════════════════════
def M(title, year, label="", *, id=0, q="", key=""):
    return {"media_type": "movie", "title": title, "year": year, "label": label,
            "season": None, "id": id, "q": q or title, "key": key or title}


def T(title, year, label="", *, season=None, id=0, q="", key=""):
    k = key or (f"{title} S{season}" if season else title)
    return {"media_type": "tv", "title": title, "year": year, "label": label,
            "season": season, "id": id, "q": q or title, "key": k}


MTV = "Marvel Television (canon discuté)"
MAN = "Marvel Animation"

UNIVERSES: list[dict] = []


def U(uid, name, emoji, entries, chrono=None, hero=""):
    UNIVERSES.append({"id": uid, "name": name, "emoji": emoji, "entries": entries,
                      "chrono": chrono, "hero": hero})


# ── Marvel Cinematic Universe ────────────────────────────────────────────────
U("mcu", "Marvel Cinematic Universe", "🦸", [
    # Phase 1
    M("Iron Man", 2008, "Phase 1"),
    M("The Incredible Hulk", 2008, "Phase 1"),
    M("Iron Man 2", 2010, "Phase 1"),
    M("Thor", 2011, "Phase 1"),
    M("Captain America: The First Avenger", 2011, "Phase 1"),
    M("The Avengers", 2012, "Phase 1", q="Avengers"),
    # Phase 2
    M("Iron Man 3", 2013, "Phase 2"),
    M("Thor: The Dark World", 2013, "Phase 2"),
    M("Captain America: The Winter Soldier", 2014, "Phase 2"),
    M("Guardians of the Galaxy", 2014, "Phase 2"),
    M("Avengers: Age of Ultron", 2015, "Phase 2"),
    M("Ant-Man", 2015, "Phase 2"),
    # Phase 3
    M("Captain America: Civil War", 2016, "Phase 3"),
    M("Doctor Strange", 2016, "Phase 3"),
    M("Guardians of the Galaxy Vol. 2", 2017, "Phase 3"),
    M("Spider-Man: Homecoming", 2017, "Phase 3"),
    M("Thor: Ragnarok", 2017, "Phase 3"),
    M("Black Panther", 2018, "Phase 3"),
    M("Avengers: Infinity War", 2018, "Phase 3"),
    M("Ant-Man and the Wasp", 2018, "Phase 3"),
    M("Captain Marvel", 2019, "Phase 3"),
    M("Avengers: Endgame", 2019, "Phase 3"),
    M("Spider-Man: Far From Home", 2019, "Phase 3"),
    # Phase 4
    T("WandaVision", 2021, "Phase 4"),
    T("The Falcon and the Winter Soldier", 2021, "Phase 4"),
    T("Loki", 2021, "Phase 4", season=1),
    M("Black Widow", 2021, "Phase 4"),
    T("What If...?", 2021, "Phase 4", season=1, q="What If"),
    M("Shang-Chi and the Legend of the Ten Rings", 2021, "Phase 4"),
    M("Eternals", 2021, "Phase 4"),
    T("Hawkeye", 2021, "Phase 4"),
    M("Spider-Man: No Way Home", 2021, "Phase 4"),
    T("Moon Knight", 2022, "Phase 4"),
    M("Doctor Strange in the Multiverse of Madness", 2022, "Phase 4"),
    T("Ms. Marvel", 2022, "Phase 4"),
    M("Thor: Love and Thunder", 2022, "Phase 4"),
    T("I Am Groot", 2022, "Phase 4"),
    T("She-Hulk: Attorney at Law", 2022, "Phase 4"),
    M("Werewolf by Night", 2022, "Phase 4 · Spécial"),
    M("Black Panther: Wakanda Forever", 2022, "Phase 4"),
    M("The Guardians of the Galaxy Holiday Special", 2022, "Phase 4 · Spécial"),
    # Phase 5
    M("Ant-Man and the Wasp: Quantumania", 2023, "Phase 5"),
    M("Guardians of the Galaxy Vol. 3", 2023, "Phase 5"),
    T("Secret Invasion", 2023, "Phase 5"),
    T("Loki", 2021, "Phase 5", season=2),
    M("The Marvels", 2023, "Phase 5"),
    T("What If...?", 2021, "Phase 5", season=2, q="What If"),
    T("Echo", 2024, "Phase 5"),
    M("Deadpool & Wolverine", 2024, "Phase 5"),
    T("Agatha All Along", 2024, "Phase 5"),
    T("What If...?", 2021, "Phase 5", season=3, q="What If"),
    T("X-Men '97", 2024, MAN, id=138502),
    T("Your Friendly Neighborhood Spider-Man", 2025, MAN),
    M("Captain America: Brave New World", 2025, "Phase 5"),
    T("Daredevil: Born Again", 2025, "Phase 5", season=1),
    M("Thunderbolts*", 2025, "Phase 5", q="Thunderbolts"),
    T("Ironheart", 2025, "Phase 5"),
    T("Eyes of Wakanda", 2025, MAN),
    T("Marvel Zombies", 2025, MAN),
    # Phase 6
    M("The Fantastic Four: First Steps", 2025, "Phase 6"),
    T("Wonder Man", 2026, "Phase 6"),
    T("Daredevil: Born Again", 2025, "Phase 6", season=2),
    M("The Punisher: One Last Kill", 2026, "Phase 6 · Spécial", id=1439930),
    M("Spider-Man: Brand New Day", 2026, "Phase 6"),
    T("VisionQuest", 2026, "Phase 6"),
    M("Avengers: Doomsday", 2026, "Phase 6"),
    # Marvel Television (ABC / Netflix / Hulu / Freeform) — canon discuté
    T("Marvel's Agents of S.H.I.E.L.D.", 2013, MTV, q="Agents of S.H.I.E.L.D."),
    T("Marvel's Agent Carter", 2015, MTV, q="Agent Carter"),
    T("Marvel's Daredevil", 2015, MTV, q="Daredevil"),
    T("Marvel's Jessica Jones", 2015, MTV, q="Jessica Jones"),
    T("Marvel's Luke Cage", 2016, MTV, q="Luke Cage"),
    T("Marvel's Iron Fist", 2017, MTV, q="Iron Fist"),
    T("Marvel's The Defenders", 2017, MTV, q="The Defenders"),
    T("Marvel's The Punisher", 2017, MTV, q="The Punisher"),
    T("Marvel's Inhumans", 2017, MTV, q="Inhumans"),
    T("Marvel's Runaways", 2017, MTV, q="Runaways"),
    T("Marvel's Cloak & Dagger", 2018, MTV, q="Cloak & Dagger"),
    T("Helstrom", 2020, MTV),
], chrono=[
    # Frise officielle Disney+ (« Marvel Cinematic Universe in Timeline Order »),
    # prolongée jusqu'à la Phase 6 ; séries Marvel Television insérées à leur époque.
    "Captain America: The First Avenger", "Marvel's Agent Carter", "Captain Marvel",
    "Iron Man", "Iron Man 2", "The Incredible Hulk", "Thor", "The Avengers",
    "Marvel's Agents of S.H.I.E.L.D.", "Thor: The Dark World", "Iron Man 3",
    "Captain America: The Winter Soldier", "Guardians of the Galaxy",
    "Guardians of the Galaxy Vol. 2", "I Am Groot", "Marvel's Daredevil",
    "Marvel's Jessica Jones", "Avengers: Age of Ultron", "Ant-Man", "Marvel's Luke Cage",
    "Marvel's Iron Fist", "Marvel's The Defenders", "Captain America: Civil War",
    "Black Widow", "Black Panther", "Spider-Man: Homecoming", "Marvel's The Punisher",
    "Marvel's Inhumans", "Marvel's Runaways", "Marvel's Cloak & Dagger", "Doctor Strange",
    "Thor: Ragnarok", "Ant-Man and the Wasp", "Avengers: Infinity War", "Avengers: Endgame",
    "Loki S1", "What If...? S1", "WandaVision", "Shang-Chi and the Legend of the Ten Rings",
    "The Falcon and the Winter Soldier", "Spider-Man: Far From Home", "Eternals",
    "Spider-Man: No Way Home", "Doctor Strange in the Multiverse of Madness", "Hawkeye",
    "Moon Knight", "Black Panther: Wakanda Forever", "Echo", "She-Hulk: Attorney at Law",
    "Ms. Marvel", "Thor: Love and Thunder", "Werewolf by Night", "Helstrom",
    "The Guardians of the Galaxy Holiday Special", "Ant-Man and the Wasp: Quantumania",
    "Guardians of the Galaxy Vol. 3", "Secret Invasion", "The Marvels", "Loki S2",
    "What If...? S2", "What If...? S3", "X-Men '97", "Marvel Zombies", "Eyes of Wakanda",
    "Your Friendly Neighborhood Spider-Man", "Deadpool & Wolverine", "Agatha All Along",
    "Daredevil: Born Again S1", "Captain America: Brave New World", "Thunderbolts*",
    "Ironheart", "Wonder Man", "Daredevil: Born Again S2", "The Punisher: One Last Kill",
    "Spider-Man: Brand New Day",
    "VisionQuest", "The Fantastic Four: First Steps", "Avengers: Doomsday",
], hero="Avengers: Endgame")

# ── Star Wars ────────────────────────────────────────────────────────────────
U("starwars", "Star Wars", "🌌", [
    M("Star Wars", 1977, "Trilogie originale"),
    M("The Empire Strikes Back", 1980, "Trilogie originale"),
    M("Return of the Jedi", 1983, "Trilogie originale"),
    M("Star Wars: Episode I - The Phantom Menace", 1999, "Prélogie", q="The Phantom Menace"),
    M("Star Wars: Episode II - Attack of the Clones", 2002, "Prélogie", q="Attack of the Clones"),
    M("Star Wars: Episode III - Revenge of the Sith", 2005, "Prélogie", q="Revenge of the Sith"),
    M("Star Wars: The Clone Wars", 2008, "Animation", key="The Clone Wars (film)"),
    T("Star Wars: The Clone Wars", 2008, "Série animée", key="The Clone Wars"),
    T("Star Wars Rebels", 2014, "Série animée"),
    M("Star Wars: The Force Awakens", 2015, "Postlogie", q="The Force Awakens"),
    M("Rogue One: A Star Wars Story", 2016, "Anthologie", q="Rogue One"),
    M("Star Wars: The Last Jedi", 2017, "Postlogie", q="The Last Jedi"),
    M("Solo: A Star Wars Story", 2018, "Anthologie", q="Solo"),
    T("Star Wars Resistance", 2018, "Série animée"),
    M("Star Wars: The Rise of Skywalker", 2019, "Postlogie", q="The Rise of Skywalker"),
    T("The Mandalorian", 2019, "Série"),
    T("Star Wars: The Bad Batch", 2021, "Série animée", q="The Bad Batch"),
    T("The Book of Boba Fett", 2021, "Série"),
    T("Obi-Wan Kenobi", 2022, "Série"),
    T("Andor", 2022, "Série"),
    T("Star Wars: Tales of the Jedi", 2022, "Série animée", q="Tales of the Jedi"),
    T("Ahsoka", 2023, "Série"),
    T("Star Wars: Tales of the Empire", 2024, "Série animée", q="Tales of the Empire"),
    T("The Acolyte", 2024, "Série"),
    T("Star Wars: Skeleton Crew", 2024, "Série", q="Skeleton Crew"),
    T("Star Wars: Tales of the Underworld", 2025, "Série animée", q="Tales of the Underworld"),
    T("Star Wars: Maul - Shadow Lord", 2026, "Série animée", q="Maul Shadow Lord"),
    T("Star Wars: Visions", 2021, "Anthologie animée (hors canon)", id=114478),
    M("The Mandalorian and Grogu", 2026, "Film"),
], chrono=[
    "The Acolyte", "Star Wars: Episode I - The Phantom Menace", "Star Wars: Tales of the Jedi",
    "Star Wars: Episode II - Attack of the Clones", "The Clone Wars (film)", "The Clone Wars",
    "Star Wars: Episode III - Revenge of the Sith", "Star Wars: Tales of the Empire",
    "Star Wars: Maul - Shadow Lord", "Star Wars: Tales of the Underworld",
    "Star Wars: The Bad Batch", "Solo: A Star Wars Story", "Obi-Wan Kenobi", "Andor",
    "Star Wars Rebels", "Rogue One: A Star Wars Story", "Star Wars", "The Empire Strikes Back",
    "Return of the Jedi", "The Mandalorian", "The Book of Boba Fett", "Star Wars: Skeleton Crew",
    "Ahsoka", "The Mandalorian and Grogu", "Star Wars Resistance",
    "Star Wars: The Force Awakens", "Star Wars: The Last Jedi", "Star Wars: The Rise of Skywalker",
    "Star Wars: Visions",                # anthologie hors canon : pas de place dans la frise
], hero="Star Wars")

# ── DC ───────────────────────────────────────────────────────────────────────
U("dceu", "DC Extended Universe", "🦇", [
    M("Man of Steel", 2013, "DCEU"),
    M("Batman v Superman: Dawn of Justice", 2016, "DCEU"),
    M("Suicide Squad", 2016, "DCEU"),
    M("Wonder Woman", 2017, "DCEU"),
    M("Justice League", 2017, "DCEU"),
    M("Aquaman", 2018, "DCEU"),
    M("Shazam!", 2019, "DCEU"),
    M("Birds of Prey", 2020, "DCEU"),
    M("Wonder Woman 1984", 2020, "DCEU"),
    M("Zack Snyder's Justice League", 2021, "Director's cut"),
    M("The Suicide Squad", 2021, "DCEU"),
    T("Peacemaker", 2022, "DCEU", season=1),      # « · Saison 1 » ajouté par resolve()
    M("Black Adam", 2022, "DCEU"),
    M("Shazam! Fury of the Gods", 2023, "DCEU"),
    M("The Flash", 2023, "DCEU"),
    M("Blue Beetle", 2023, "DCEU"),
    M("Aquaman and the Lost Kingdom", 2023, "DCEU"),
], chrono=[
    "Wonder Woman", "Man of Steel", "Batman v Superman: Dawn of Justice", "Suicide Squad",
    "Justice League", "Zack Snyder's Justice League", "Aquaman", "Shazam!", "Birds of Prey",
    "Wonder Woman 1984", "The Suicide Squad", "Peacemaker S1", "Black Adam",
    "Shazam! Fury of the Gods", "The Flash", "Blue Beetle", "Aquaman and the Lost Kingdom",
], hero="Justice League")

U("dcu", "DC Universe (DCU)", "🦸‍♂️", [
    T("Creature Commandos", 2024, "Chapitre 1"),
    M("Superman", 2025, "Chapitre 1", q="Superman"),
    T("Peacemaker", 2022, "Chapitre 1", season=2),
    M("Supergirl", 2026, "Chapitre 1"),
    T("Lanterns", 2026, "Chapitre 1"),
    M("Clayface", 2026, "Chapitre 1"),
], hero="Superman")

U("thebatman", "The Batman (univers Matt Reeves)", "🦇", [
    M("The Batman", 2022, "Film"),
    T("The Penguin", 2024, "Série"),
], hero="The Batman")

U("arrowverse", "Arrowverse", "🏹", [
    T("Arrow", 2012, "Série"),
    T("The Flash", 2014, "Série"),
    T("Supergirl", 2015, "Série"),
    T("DC's Legends of Tomorrow", 2016, "Série", q="Legends of Tomorrow"),
    T("Black Lightning", 2018, "Série"),
    T("Batwoman", 2019, "Série"),
    T("Superman & Lois", 2021, "Série"),
], hero="Arrow")

# ── Wizarding World ──────────────────────────────────────────────────────────
U("wizarding", "Wizarding World (Harry Potter)", "⚡", [
    M("Harry Potter and the Philosopher's Stone", 2001, "Harry Potter"),
    M("Harry Potter and the Chamber of Secrets", 2002, "Harry Potter"),
    M("Harry Potter and the Prisoner of Azkaban", 2004, "Harry Potter"),
    M("Harry Potter and the Goblet of Fire", 2005, "Harry Potter"),
    M("Harry Potter and the Order of the Phoenix", 2007, "Harry Potter"),
    M("Harry Potter and the Half-Blood Prince", 2009, "Harry Potter"),
    M("Harry Potter and the Deathly Hallows: Part 1", 2010, "Harry Potter"),
    M("Harry Potter and the Deathly Hallows: Part 2", 2011, "Harry Potter"),
    M("Fantastic Beasts and Where to Find Them", 2016, "Les Animaux fantastiques"),
    M("Fantastic Beasts: The Crimes of Grindelwald", 2018, "Les Animaux fantastiques"),
    M("Fantastic Beasts: The Secrets of Dumbledore", 2022, "Les Animaux fantastiques"),
], chrono=[
    "Fantastic Beasts and Where to Find Them", "Fantastic Beasts: The Crimes of Grindelwald",
    "Fantastic Beasts: The Secrets of Dumbledore",
    "Harry Potter and the Philosopher's Stone", "Harry Potter and the Chamber of Secrets",
    "Harry Potter and the Prisoner of Azkaban", "Harry Potter and the Goblet of Fire",
    "Harry Potter and the Order of the Phoenix", "Harry Potter and the Half-Blood Prince",
    "Harry Potter and the Deathly Hallows: Part 1", "Harry Potter and the Deathly Hallows: Part 2",
], hero="Harry Potter and the Deathly Hallows: Part 2")

# ── Terre du Milieu ──────────────────────────────────────────────────────────
U("middleearth", "La Terre du Milieu", "💍", [
    M("The Lord of the Rings: The Fellowship of the Ring", 2001, "Le Seigneur des Anneaux"),
    M("The Lord of the Rings: The Two Towers", 2002, "Le Seigneur des Anneaux"),
    M("The Lord of the Rings: The Return of the King", 2003, "Le Seigneur des Anneaux"),
    M("The Hobbit: An Unexpected Journey", 2012, "Le Hobbit"),
    M("The Hobbit: The Desolation of Smaug", 2013, "Le Hobbit"),
    M("The Hobbit: The Battle of the Five Armies", 2014, "Le Hobbit"),
    T("The Lord of the Rings: The Rings of Power", 2022, "Série · Deuxième Âge"),
    M("The Lord of the Rings: The War of the Rohirrim", 2024, "Animation"),
], chrono=[
    "The Lord of the Rings: The Rings of Power", "The Lord of the Rings: The War of the Rohirrim",
    "The Hobbit: An Unexpected Journey", "The Hobbit: The Desolation of Smaug",
    "The Hobbit: The Battle of the Five Armies",
    "The Lord of the Rings: The Fellowship of the Ring", "The Lord of the Rings: The Two Towers",
    "The Lord of the Rings: The Return of the King",
], hero="The Lord of the Rings: The Return of the King")

# ── MonsterVerse ─────────────────────────────────────────────────────────────
U("monsterverse", "MonsterVerse", "🦖", [
    M("Godzilla", 2014, "Film"),
    M("Kong: Skull Island", 2017, "Film"),
    M("Godzilla: King of the Monsters", 2019, "Film"),
    M("Godzilla vs. Kong", 2021, "Film"),
    T("Skull Island", 2023, "Série animée"),
    T("Monarch: Legacy of Monsters", 2023, "Série"),
    M("Godzilla x Kong: The New Empire", 2024, "Film"),
], chrono=[
    "Kong: Skull Island", "Skull Island", "Monarch: Legacy of Monsters", "Godzilla",
    "Godzilla: King of the Monsters", "Godzilla vs. Kong", "Godzilla x Kong: The New Empire",
], hero="Godzilla vs. Kong")

# ── Conjuring ────────────────────────────────────────────────────────────────
U("conjuring", "L'univers Conjuring", "👻", [
    M("The Conjuring", 2013, "Conjuring"),
    M("Annabelle", 2014, "Annabelle"),
    M("The Conjuring 2", 2016, "Conjuring"),
    M("Annabelle: Creation", 2017, "Annabelle"),
    M("The Nun", 2018, "La Nonne"),
    M("The Curse of La Llorona", 2019, "Spin-off"),
    M("Annabelle Comes Home", 2019, "Annabelle"),
    M("The Conjuring: The Devil Made Me Do It", 2021, "Conjuring"),
    M("The Nun II", 2023, "La Nonne"),
    M("The Conjuring: Last Rites", 2025, "Conjuring"),
], chrono=[
    "The Nun", "Annabelle: Creation", "The Nun II", "Annabelle", "The Conjuring",
    "Annabelle Comes Home", "The Curse of La Llorona", "The Conjuring 2",
    "The Conjuring: The Devil Made Me Do It", "The Conjuring: Last Rites",
], hero="The Conjuring")

# ── Alien / Predator ─────────────────────────────────────────────────────────
U("alienpredator", "Alien & Predator", "👽", [
    M("Alien", 1979, "Alien"),
    M("Aliens", 1986, "Alien"),
    M("Predator", 1987, "Predator"),
    M("Predator 2", 1990, "Predator"),
    M("Alien³", 1992, "Alien", q="Alien 3"),
    M("Alien Resurrection", 1997, "Alien"),
    M("AVP: Alien vs. Predator", 2004, "Alien vs. Predator", q="Alien vs. Predator"),
    M("Aliens vs Predator: Requiem", 2007, "Alien vs. Predator", q="Aliens vs Predator Requiem"),
    M("Predators", 2010, "Predator"),
    M("Prometheus", 2012, "Alien · préquelle"),
    M("Alien: Covenant", 2017, "Alien · préquelle"),
    M("The Predator", 2018, "Predator"),
    M("Prey", 2022, "Predator"),
    M("Alien: Romulus", 2024, "Alien"),
    M("Predator: Killer of Killers", 2025, "Predator · animation"),
    T("Alien: Earth", 2025, "Série"),
    M("Predator: Badlands", 2025, "Predator"),
], chrono=[
    "Predator: Killer of Killers", "Prey", "Predator", "Predator 2", "AVP: Alien vs. Predator",
    "Aliens vs Predator: Requiem", "Predators", "The Predator", "Prometheus", "Alien: Covenant",
    "Alien: Earth", "Alien", "Alien: Romulus", "Aliens", "Alien³", "Alien Resurrection",
    "Predator: Badlands",
], hero="Alien")

# ── X-Men (Fox) ──────────────────────────────────────────────────────────────
U("xmen", "X-Men (Fox)", "🧬", [
    M("X-Men", 2000, "Trilogie originale"),
    M("X2", 2003, "Trilogie originale", q="X2 X-Men United"),
    M("X-Men: The Last Stand", 2006, "Trilogie originale"),
    M("X-Men Origins: Wolverine", 2009, "Wolverine"),
    M("X-Men: First Class", 2011, "Préquelles"),
    M("The Wolverine", 2013, "Wolverine"),
    M("X-Men: Days of Future Past", 2014, "Préquelles"),
    M("Deadpool", 2016, "Deadpool"),
    M("X-Men: Apocalypse", 2016, "Préquelles"),
    T("Legion", 2017, "Série (canon discuté)"),
    M("Logan", 2017, "Wolverine"),
    T("The Gifted", 2017, "Série (canon discuté)"),
    M("Deadpool 2", 2018, "Deadpool"),
    M("Dark Phoenix", 2019, "Préquelles"),
    M("The New Mutants", 2020, "Spin-off"),
], chrono=[
    "X-Men: First Class", "X-Men Origins: Wolverine", "X-Men: Apocalypse", "Dark Phoenix",
    "X-Men", "X2", "X-Men: The Last Stand", "The Wolverine", "X-Men: Days of Future Past",
    "Legion", "The Gifted", "Deadpool", "Deadpool 2", "The New Mutants", "Logan",
], hero="X-Men: Days of Future Past")

# ── La Planète des singes ────────────────────────────────────────────────────
U("apes", "La Planète des singes", "🐒", [
    M("Planet of the Apes", 1968, "Saga originale"),
    M("Beneath the Planet of the Apes", 1970, "Saga originale"),
    M("Escape from the Planet of the Apes", 1971, "Saga originale"),
    M("Conquest of the Planet of the Apes", 1972, "Saga originale"),
    M("Battle for the Planet of the Apes", 1973, "Saga originale"),
    M("Planet of the Apes", 2001, "Remake (Tim Burton)", key="Planet of the Apes (2001)"),
    M("Rise of the Planet of the Apes", 2011, "Reboot"),
    M("Dawn of the Planet of the Apes", 2014, "Reboot"),
    M("War for the Planet of the Apes", 2017, "Reboot"),
    M("Kingdom of the Planet of the Apes", 2024, "Reboot"),
], hero="War for the Planet of the Apes")

# ── John Wick ────────────────────────────────────────────────────────────────
U("johnwick", "John Wick", "🔫", [
    M("John Wick", 2014, "Film"),
    M("John Wick: Chapter 2", 2017, "Film"),
    M("John Wick: Chapter 3 - Parabellum", 2019, "Film"),
    T("The Continental: From the World of John Wick", 2023, "Série", q="The Continental"),
    M("John Wick: Chapter 4", 2023, "Film"),
    M("Ballerina", 2025, "Spin-off", q="From the World of John Wick: Ballerina"),
], chrono=[
    "The Continental: From the World of John Wick", "John Wick", "John Wick: Chapter 2",
    "John Wick: Chapter 3 - Parabellum", "Ballerina", "John Wick: Chapter 4",
], hero="John Wick: Chapter 4")

# ── Fast & Furious ───────────────────────────────────────────────────────────
U("fast", "Fast & Furious", "🏎️", [
    M("The Fast and the Furious", 2001, "Film"),
    M("2 Fast 2 Furious", 2003, "Film"),
    M("The Fast and the Furious: Tokyo Drift", 2006, "Film"),
    M("Fast & Furious", 2009, "Film"),
    M("Fast Five", 2011, "Film"),
    M("Fast & Furious 6", 2013, "Film"),
    M("Furious 7", 2015, "Film"),
    M("The Fate of the Furious", 2017, "Film"),
    M("Fast & Furious Presents: Hobbs & Shaw", 2019, "Spin-off", q="Hobbs & Shaw"),
    M("F9", 2021, "Film", q="F9 The Fast Saga"),
    M("Fast X", 2023, "Film"),
    T("Fast & Furious Spy Racers", 2019, "Série animée"),
], chrono=[
    "The Fast and the Furious", "2 Fast 2 Furious", "Fast & Furious", "Fast Five",
    "Fast & Furious 6", "The Fast and the Furious: Tokyo Drift", "Furious 7",
    "The Fate of the Furious", "Fast & Furious Presents: Hobbs & Shaw", "F9", "Fast X",
    "Fast & Furious Spy Racers",
], hero="Furious 7")

# ── Mission: Impossible ──────────────────────────────────────────────────────
U("mi", "Mission: Impossible", "💣", [
    M("Mission: Impossible", 1996, "Film"),
    M("Mission: Impossible II", 2000, "Film"),
    M("Mission: Impossible III", 2006, "Film"),
    M("Mission: Impossible - Ghost Protocol", 2011, "Film"),
    M("Mission: Impossible - Rogue Nation", 2015, "Film"),
    M("Mission: Impossible - Fallout", 2018, "Film"),
    M("Mission: Impossible - Dead Reckoning Part One", 2023, "Film"),
    M("Mission: Impossible - The Final Reckoning", 2025, "Film"),
], hero="Mission: Impossible - Fallout")

# ── James Bond ───────────────────────────────────────────────────────────────
_SC, _GL, _RM, _TD, _PB, _DC = ("Sean Connery", "George Lazenby", "Roger Moore",
                                "Timothy Dalton", "Pierce Brosnan", "Daniel Craig")
U("bond", "James Bond 007", "🍸", [
    M("Dr. No", 1962, _SC), M("From Russia with Love", 1963, _SC), M("Goldfinger", 1964, _SC),
    M("Thunderball", 1965, _SC), M("You Only Live Twice", 1967, _SC),
    M("Casino Royale", 1967, "Hors série EON (parodie)", key="Casino Royale (1967)"),
    M("On Her Majesty's Secret Service", 1969, _GL), M("Diamonds Are Forever", 1971, _SC),
    M("Live and Let Die", 1973, _RM), M("The Man with the Golden Gun", 1974, _RM),
    M("The Spy Who Loved Me", 1977, _RM), M("Moonraker", 1979, _RM),
    M("For Your Eyes Only", 1981, _RM), M("Octopussy", 1983, _RM),
    M("Never Say Never Again", 1983, "Hors série EON (Sean Connery)"),
    M("A View to a Kill", 1985, _RM), M("The Living Daylights", 1987, _TD),
    M("Licence to Kill", 1989, _TD), M("GoldenEye", 1995, _PB),
    M("Tomorrow Never Dies", 1997, _PB), M("The World Is Not Enough", 1999, _PB),
    M("Die Another Day", 2002, _PB), M("Casino Royale", 2006, _DC),
    M("Quantum of Solace", 2008, _DC), M("Skyfall", 2012, _DC), M("Spectre", 2015, _DC),
    M("No Time to Die", 2021, _DC),
], hero="Skyfall")

# ── Jurassic ─────────────────────────────────────────────────────────────────
U("jurassic", "Jurassic Park / World", "🦕", [
    M("Jurassic Park", 1993, "Jurassic Park"),
    M("The Lost World: Jurassic Park", 1997, "Jurassic Park"),
    M("Jurassic Park III", 2001, "Jurassic Park"),
    M("Jurassic World", 2015, "Jurassic World"),
    M("Jurassic World: Fallen Kingdom", 2018, "Jurassic World"),
    T("Jurassic World: Camp Cretaceous", 2020, "Série animée"),
    M("Jurassic World Dominion", 2022, "Jurassic World"),
    T("Jurassic World: Chaos Theory", 2024, "Série animée"),
    M("Jurassic World Rebirth", 2025, "Jurassic World"),
], chrono=[
    "Jurassic Park", "The Lost World: Jurassic Park", "Jurassic Park III", "Jurassic World",
    "Jurassic World: Camp Cretaceous", "Jurassic World: Fallen Kingdom",
    "Jurassic World: Chaos Theory", "Jurassic World Dominion", "Jurassic World Rebirth",
], hero="Jurassic Park")

# ── Terminator ───────────────────────────────────────────────────────────────
U("terminator", "Terminator", "🤖", [
    M("The Terminator", 1984, "Film"),
    M("Terminator 2: Judgment Day", 1991, "Film"),
    M("Terminator 3: Rise of the Machines", 2003, "Film"),
    T("Terminator: The Sarah Connor Chronicles", 2008, "Série"),
    M("Terminator Salvation", 2009, "Film"),
    M("Terminator Genisys", 2015, "Film"),
    M("Terminator: Dark Fate", 2019, "Film"),
    T("Terminator Zero", 2024, "Série animée"),
], hero="Terminator 2: Judgment Day")

# ── Mad Max ──────────────────────────────────────────────────────────────────
U("madmax", "Mad Max", "🔥", [
    M("Mad Max", 1979, "Film"),
    M("Mad Max 2", 1981, "Film", q="Mad Max 2 The Road Warrior"),
    M("Mad Max Beyond Thunderdome", 1985, "Film"),
    M("Mad Max: Fury Road", 2015, "Film"),
    M("Furiosa: A Mad Max Saga", 2024, "Préquelle"),
], chrono=[
    "Mad Max", "Mad Max 2", "Mad Max Beyond Thunderdome", "Furiosa: A Mad Max Saga",
    "Mad Max: Fury Road",
], hero="Mad Max: Fury Road")

# ── Dune ─────────────────────────────────────────────────────────────────────
U("dune", "Dune", "🏜️", [
    M("Dune", 1984, "Autre adaptation (David Lynch)", key="Dune (1984)"),
    M("Dune", 2021, "Denis Villeneuve", q="Dune Part One"),
    M("Dune: Part Two", 2024, "Denis Villeneuve"),
    T("Dune: Prophecy", 2024, "Série"),
    M("Dune: Part Three", 2026, "Denis Villeneuve"),
], chrono=[
    "Dune: Prophecy", "Dune (1984)", "Dune", "Dune: Part Two", "Dune: Part Three",
], hero="Dune: Part Two")

# ── Spider-Man (hors MCU) ────────────────────────────────────────────────────
U("spiderverse", "Spider-Verse", "🕷️", [
    M("Spider-Man: Into the Spider-Verse", 2018, "Animation"),
    M("Spider-Man: Across the Spider-Verse", 2023, "Animation"),
], hero="Spider-Man: Across the Spider-Verse")

U("ssu", "Sony's Spider-Man Universe", "🕸️", [
    M("Venom", 2018, "Venom"),
    M("Venom: Let There Be Carnage", 2021, "Venom"),
    M("Morbius", 2022, "Spin-off"),
    M("Madame Web", 2024, "Spin-off"),
    M("Venom: The Last Dance", 2024, "Venom"),
    M("Kraven the Hunter", 2024, "Spin-off"),
], hero="Venom")

U("spiderman_sony", "Spider-Man (Raimi & Webb)", "🕷️", [
    M("Spider-Man", 2002, "Trilogie Sam Raimi"),
    M("Spider-Man 2", 2004, "Trilogie Sam Raimi"),
    M("Spider-Man 3", 2007, "Trilogie Sam Raimi"),
    M("The Amazing Spider-Man", 2012, "Marc Webb"),
    M("The Amazing Spider-Man 2", 2014, "Marc Webb"),
], hero="Spider-Man 2")

# ── Star Trek ────────────────────────────────────────────────────────────────
U("startrek", "Star Trek", "🖖", [
    T("Star Trek", 1966, "Série originale", key="Star Trek: The Original Series"),
    T("Star Trek: The Animated Series", 1973, "Série animée"),
    M("Star Trek: The Motion Picture", 1979, "Film"),
    M("Star Trek II: The Wrath of Khan", 1982, "Film"),
    M("Star Trek III: The Search for Spock", 1984, "Film"),
    M("Star Trek IV: The Voyage Home", 1986, "Film"),
    T("Star Trek: The Next Generation", 1987, "Série"),
    M("Star Trek V: The Final Frontier", 1989, "Film"),
    M("Star Trek VI: The Undiscovered Country", 1991, "Film"),
    T("Star Trek: Deep Space Nine", 1993, "Série"),
    M("Star Trek: Generations", 1994, "Film"),
    T("Star Trek: Voyager", 1995, "Série"),
    M("Star Trek: First Contact", 1996, "Film"),
    M("Star Trek: Insurrection", 1998, "Film"),
    T("Star Trek: Enterprise", 2001, "Série"),
    M("Star Trek: Nemesis", 2002, "Film"),
    M("Star Trek", 2009, "Chronologie Kelvin", key="Star Trek (2009)"),
    M("Star Trek Into Darkness", 2013, "Chronologie Kelvin"),
    M("Star Trek Beyond", 2016, "Chronologie Kelvin"),
    T("Star Trek: Discovery", 2017, "Série"),
    T("Star Trek: Picard", 2020, "Série"),
    T("Star Trek: Lower Decks", 2020, "Série animée"),
    T("Star Trek: Prodigy", 2021, "Série animée"),
    T("Star Trek: Strange New Worlds", 2022, "Série"),
    M("Star Trek: Section 31", 2025, "Film"),
    T("Star Trek: Starfleet Academy", 2026, "Série"),
], chrono=[
    "Star Trek: Enterprise", "Star Trek: Discovery", "Star Trek: Strange New Worlds",
    "Star Trek: The Original Series", "Star Trek: The Animated Series",
    "Star Trek (2009)", "Star Trek Into Darkness", "Star Trek Beyond",
    "Star Trek: The Motion Picture", "Star Trek II: The Wrath of Khan",
    "Star Trek III: The Search for Spock", "Star Trek IV: The Voyage Home",
    "Star Trek V: The Final Frontier", "Star Trek VI: The Undiscovered Country",
    "Star Trek: The Next Generation", "Star Trek: Generations", "Star Trek: Deep Space Nine",
    "Star Trek: First Contact", "Star Trek: Voyager", "Star Trek: Insurrection",
    "Star Trek: Lower Decks", "Star Trek: Nemesis", "Star Trek: Section 31",
    "Star Trek: Prodigy", "Star Trek: Picard", "Star Trek: Starfleet Academy",
], hero="Star Trek II: The Wrath of Khan")

# ── Séries et leurs univers ──────────────────────────────────────────────────
U("breakingbad", "Breaking Bad (univers)", "🧪", [
    T("Breaking Bad", 2008, "Série"),
    T("Better Call Saul", 2015, "Série"),
    M("El Camino: A Breaking Bad Movie", 2019, "Film"),
], chrono=["Better Call Saul", "Breaking Bad", "El Camino: A Breaking Bad Movie"],
   hero="Breaking Bad")

U("got", "Game of Thrones (univers)", "🐉", [
    T("Game of Thrones", 2011, "Série"),
    T("House of the Dragon", 2022, "Série"),
    T("A Knight of the Seven Kingdoms", 2026, "Série"),
], chrono=["House of the Dragon", "A Knight of the Seven Kingdoms", "Game of Thrones"],
   hero="Game of Thrones")

U("twd", "The Walking Dead (univers)", "🧟", [
    T("The Walking Dead", 2010, "Série"),
    T("Fear the Walking Dead", 2015, "Série"),
    T("The Walking Dead: World Beyond", 2020, "Série"),
    T("Tales of the Walking Dead", 2022, "Série"),
    T("The Walking Dead: Dead City", 2023, "Série"),
    T("The Walking Dead: Daryl Dixon", 2023, "Série"),
    T("The Walking Dead: The Ones Who Live", 2024, "Série"),
], hero="The Walking Dead")

U("dexter", "Dexter (univers)", "🔪", [
    T("Dexter", 2006, "Série"),
    T("Dexter: New Blood", 2021, "Série"),
    T("Dexter: Original Sin", 2024, "Série"),
    T("Dexter: Resurrection", 2025, "Série"),
], chrono=["Dexter: Original Sin", "Dexter", "Dexter: New Blood", "Dexter: Resurrection"],
   hero="Dexter")

U("yellowstone", "Yellowstone (univers)", "🤠", [
    T("Yellowstone", 2018, "Série"),
    T("1883", 2021, "Série"),
    T("1923", 2022, "Série"),
    T("Marshals: A Yellowstone Story", 2026, "Série", id=290856),
    T("The Madison", 2026, "Série", id=225891),
], chrono=["1883", "1923", "Yellowstone", "Marshals: A Yellowstone Story", "The Madison"],
   hero="Yellowstone")

U("buffy", "Buffy & Angel", "🧛", [
    M("Buffy the Vampire Slayer", 1992, "Film", key="Buffy the Vampire Slayer (film)"),
    T("Buffy the Vampire Slayer", 1997, "Série"),
    T("Angel", 1999, "Série"),
], hero="Buffy the Vampire Slayer")

U("stargate", "Stargate", "🌀", [
    M("Stargate", 1994, "Film"),
    T("Stargate SG-1", 1997, "Série"),
    T("Stargate Atlantis", 2004, "Série"),
    M("Stargate: The Ark of Truth", 2008, "Film"),
    M("Stargate: Continuum", 2008, "Film"),
    T("Stargate Universe", 2009, "Série"),
], hero="Stargate")

U("twinpeaks", "Twin Peaks", "🌲", [
    T("Twin Peaks", 1990, "Série"),
    M("Twin Peaks: Fire Walk with Me", 1992, "Film"),
], chrono=["Twin Peaks: Fire Walk with Me", "Twin Peaks"], hero="Twin Peaks")

U("downton", "Downton Abbey", "🏰", [
    T("Downton Abbey", 2010, "Série"),
    M("Downton Abbey", 2019, "Film", key="Downton Abbey (film)"),
    M("Downton Abbey: A New Era", 2022, "Film"),
    M("Downton Abbey: The Grand Finale", 2025, "Film"),
], hero="Downton Abbey")

U("satc", "Sex and the City", "👠", [
    T("Sex and the City", 1998, "Série"),
    M("Sex and the City", 2008, "Film", key="Sex and the City (film)"),
    M("Sex and the City 2", 2010, "Film"),
    T("The Carrie Diaries", 2013, "Série · préquelle"),
    T("And Just Like That...", 2021, "Série", q="And Just Like That"),
], chrono=["The Carrie Diaries", "Sex and the City", "Sex and the City (film)",
           "Sex and the City 2", "And Just Like That..."], hero="Sex and the City")

U("simpsons", "Les Simpson", "🍩", [
    T("The Simpsons", 1989, "Série"),
    M("The Simpsons Movie", 2007, "Film"),
], hero="The Simpsons")

U("kaamelott", "Kaamelott", "🗡️", [
    T("Kaamelott", 2005, "Série"),
    M("Kaamelott : Premier Volet", 2021, "Film", q="Kaamelott Premier Volet"),
    M("Kaamelott : Deuxième Volet (Partie 1)", 2025, "Film", q="Kaamelott Deuxième Volet"),
], hero="Kaamelott")

U("evildead", "Evil Dead", "🪓", [
    M("The Evil Dead", 1981, "Trilogie originale", id=764),   # date TMDB = 1983 (sortie US)
    M("Evil Dead II", 1987, "Trilogie originale"),
    M("Army of Darkness", 1992, "Trilogie originale"),
    M("Evil Dead", 2013, "Suite / remake", key="Evil Dead (2013)"),
    T("Ash vs Evil Dead", 2015, "Série"),
    M("Evil Dead Rise", 2023, "Film"),
], hero="Evil Dead II")

U("chucky", "Chucky (Child's Play)", "🔪", [
    M("Child's Play", 1988, "Film"),
    M("Child's Play 2", 1990, "Film"),
    M("Child's Play 3", 1991, "Film"),
    M("Bride of Chucky", 1998, "Film"),
    M("Seed of Chucky", 2004, "Film"),
    M("Curse of Chucky", 2013, "Film"),
    M("Cult of Chucky", 2017, "Film"),
    T("Chucky", 2021, "Série"),
], hero="Child's Play")

U("bladerunner", "Blade Runner", "🌃", [
    M("Blade Runner", 1982, "Film"),
    M("Blade Runner 2049", 2017, "Film"),
    T("Blade Runner: Black Lotus", 2021, "Série animée"),
], chrono=["Blade Runner", "Blade Runner: Black Lotus", "Blade Runner 2049"],
   hero="Blade Runner 2049")

U("tron", "Tron", "💠", [
    M("Tron", 1982, "Film"),
    M("Tron: Legacy", 2010, "Film"),
    T("Tron: Uprising", 2012, "Série animée"),
    M("Tron: Ares", 2025, "Film"),
], chrono=["Tron", "Tron: Uprising", "Tron: Legacy", "Tron: Ares"], hero="Tron: Legacy")

U("httyd", "Dragons (How to Train Your Dragon)", "🐲", [
    M("How to Train Your Dragon", 2010, "Animation"),
    T("Dragons: Riders of Berk", 2012, "Série animée", q="DreamWorks Dragons"),
    M("How to Train Your Dragon 2", 2014, "Animation"),
    T("Dragons: Race to the Edge", 2015, "Série animée"),
    M("How to Train Your Dragon: The Hidden World", 2019, "Animation"),
    M("How to Train Your Dragon", 2025, "Live action", key="How to Train Your Dragon (2025)"),
], chrono=["How to Train Your Dragon", "Dragons: Riders of Berk", "Dragons: Race to the Edge",
           "How to Train Your Dragon 2", "How to Train Your Dragon: The Hidden World",
           "How to Train Your Dragon (2025)"], hero="How to Train Your Dragon 2")

# ── Grandes sagas de films ───────────────────────────────────────────────────
U("rocky", "Rocky & Creed", "🥊", [
    M("Rocky", 1976, "Rocky"), M("Rocky II", 1979, "Rocky"), M("Rocky III", 1982, "Rocky"),
    M("Rocky IV", 1985, "Rocky"), M("Rocky V", 1990, "Rocky"), M("Rocky Balboa", 2006, "Rocky"),
    M("Creed", 2015, "Creed"), M("Creed II", 2018, "Creed"), M("Creed III", 2023, "Creed"),
], hero="Rocky")

U("indy", "Indiana Jones", "🤠", [
    M("Raiders of the Lost Ark", 1981, "Film"),
    M("Indiana Jones and the Temple of Doom", 1984, "Film"),
    M("Indiana Jones and the Last Crusade", 1989, "Film"),
    T("The Young Indiana Jones Chronicles", 1992, "Série"),
    M("Indiana Jones and the Kingdom of the Crystal Skull", 2008, "Film"),
    M("Indiana Jones and the Dial of Destiny", 2023, "Film"),
], chrono=["The Young Indiana Jones Chronicles", "Indiana Jones and the Temple of Doom",
           "Raiders of the Lost Ark", "Indiana Jones and the Last Crusade",
           "Indiana Jones and the Kingdom of the Crystal Skull",
           "Indiana Jones and the Dial of Destiny"], hero="Raiders of the Lost Ark")

U("pirates", "Pirates des Caraïbes", "🏴‍☠️", [
    M("Pirates of the Caribbean: The Curse of the Black Pearl", 2003, "Film"),
    M("Pirates of the Caribbean: Dead Man's Chest", 2006, "Film"),
    M("Pirates of the Caribbean: At World's End", 2007, "Film"),
    M("Pirates of the Caribbean: On Stranger Tides", 2011, "Film"),
    M("Pirates of the Caribbean: Dead Men Tell No Tales", 2017, "Film"),
], hero="Pirates of the Caribbean: The Curse of the Black Pearl")

U("transformers", "Transformers", "🚗", [
    M("Transformers", 2007, "Film"),
    M("Transformers: Revenge of the Fallen", 2009, "Film"),
    M("Transformers: Dark of the Moon", 2011, "Film"),
    M("Transformers: Age of Extinction", 2014, "Film"),
    M("Transformers: The Last Knight", 2017, "Film"),
    M("Bumblebee", 2018, "Film"),
    M("Transformers: Rise of the Beasts", 2023, "Film"),
    M("Transformers One", 2024, "Animation"),
], chrono=["Transformers One", "Bumblebee", "Transformers: Rise of the Beasts", "Transformers",
           "Transformers: Revenge of the Fallen", "Transformers: Dark of the Moon",
           "Transformers: Age of Extinction", "Transformers: The Last Knight"],
   hero="Transformers")

U("toystory", "Toy Story", "🤠", [
    M("Toy Story", 1995, "Film"), M("Toy Story 2", 1999, "Film"), M("Toy Story 3", 2010, "Film"),
    M("Toy Story 4", 2019, "Film"), M("Lightyear", 2022, "Spin-off"),
    M("Toy Story 5", 2026, "Film"),
], hero="Toy Story 3")

U("shrek", "Shrek & Le Chat Potté", "🧅", [
    M("Shrek", 2001, "Shrek"), M("Shrek 2", 2004, "Shrek"), M("Shrek the Third", 2007, "Shrek"),
    M("Shrek Forever After", 2010, "Shrek"), M("Puss in Boots", 2011, "Le Chat Potté"),
    M("Puss in Boots: The Last Wish", 2022, "Le Chat Potté"),
], hero="Shrek 2")

U("despicable", "Moi, moche et méchant & Les Minions", "🍌", [
    M("Despicable Me", 2010, "Moi, moche et méchant"),
    M("Despicable Me 2", 2013, "Moi, moche et méchant"),
    M("Minions", 2015, "Les Minions"),
    M("Despicable Me 3", 2017, "Moi, moche et méchant"),
    M("Minions: The Rise of Gru", 2022, "Les Minions"),
    M("Despicable Me 4", 2024, "Moi, moche et méchant"),
    M("Minions & Monsters", 2026, "Les Minions", id=1315772),
], chrono=["Minions", "Minions & Monsters", "Minions: The Rise of Gru", "Despicable Me",
           "Despicable Me 2",
           "Despicable Me 3", "Despicable Me 4"], hero="Despicable Me")

U("iceage", "L'Âge de glace", "🦣", [
    M("Ice Age", 2002, "Film"), M("Ice Age: The Meltdown", 2006, "Film"),
    M("Ice Age: Dawn of the Dinosaurs", 2009, "Film"), M("Ice Age: Continental Drift", 2012, "Film"),
    M("Ice Age: Collision Course", 2016, "Film"),
    M("The Ice Age Adventures of Buck Wild", 2022, "Spin-off"),
], hero="Ice Age")

U("hungergames", "Hunger Games", "🏹", [
    M("The Hunger Games", 2012, "Film"),
    M("The Hunger Games: Catching Fire", 2013, "Film"),
    M("The Hunger Games: Mockingjay - Part 1", 2014, "Film"),
    M("The Hunger Games: Mockingjay - Part 2", 2015, "Film"),
    M("The Hunger Games: The Ballad of Songbirds & Snakes", 2023, "Préquelle"),
    M("The Hunger Games: Sunrise on the Reaping", 2026, "Préquelle"),
], chrono=["The Hunger Games: The Ballad of Songbirds & Snakes",
           "The Hunger Games: Sunrise on the Reaping", "The Hunger Games",
           "The Hunger Games: Catching Fire", "The Hunger Games: Mockingjay - Part 1",
           "The Hunger Games: Mockingjay - Part 2"], hero="The Hunger Games: Catching Fire")

U("matrix", "Matrix", "💊", [
    M("The Matrix", 1999, "Film"),
    M("The Matrix Reloaded", 2003, "Film"),
    M("The Animatrix", 2003, "Animation"),
    M("The Matrix Revolutions", 2003, "Film"),
    M("The Matrix Resurrections", 2021, "Film"),
], chrono=["The Animatrix", "The Matrix", "The Matrix Reloaded", "The Matrix Revolutions",
           "The Matrix Resurrections"], hero="The Matrix")

U("bttf", "Retour vers le futur", "⏰", [
    M("Back to the Future", 1985, "Film"),
    M("Back to the Future Part II", 1989, "Film"),
    M("Back to the Future Part III", 1990, "Film"),
    T("Back to the Future", 1991, "Série animée", key="Back to the Future (série animée)",
      q="Back to the Future The Animated Series"),
], hero="Back to the Future")


# ══════════════════════════════════════════════════════════════════════════════
#  Résolution TMDB
# ══════════════════════════════════════════════════════════════════════════════
def _norm(s: str) -> str:
    s = unicodedata.normalize("NFKD", (s or "").lower())
    s = "".join(c for c in s if not unicodedata.combining(c))
    s = s.replace("&", " and ").replace("³", "3")
    s = re.sub(r"^marvel'?s\s+", "", s)
    s = re.sub(r"[^a-z0-9]+", " ", s)
    return re.sub(r"\s+", " ", s).strip()


_INVISIBLE = re.compile("[​-‏‪-‮⁦-⁩﻿]")


def _clean(s: str) -> str:
    """Texte TMDB sans caractères de contrôle bidi / largeur nulle."""
    return _INVISIBLE.sub("", s or "").strip()


def _year(d: str) -> int:
    d = (d or "")[:4]
    return int(d) if d.isdigit() else 0


def _pick(results: list, e: dict) -> tuple[dict | None, list]:
    """Meilleur candidat (année ±1, titre exact privilégié) + candidats proches."""
    movie = e["media_type"] == "movie"
    want = {_norm(e["title"]), _norm(e["q"])}
    scored = []
    for it in results or []:
        d = it.get("release_date" if movie else "first_air_date") or ""
        y = _year(d)
        dy = abs(y - e["year"]) if y else 9
        if dy > 1:
            continue
        names = {_norm(it.get("title" if movie else "name") or ""),
                 _norm(it.get("original_title" if movie else "original_name") or "")}
        exact = bool(want & names)
        pop = float(it.get("popularity") or 0)
        votes = int(it.get("vote_count") or 0)
        s = (100 if exact else 0) - dy * 15 + min(pop, 60) / 3 + min(votes, 5000) / 250
        scored.append((s, exact, it))
    scored.sort(key=lambda x: -x[0])
    if not scored:
        return None, []
    return scored[0][2], scored


def resolve(tmdb, e: dict) -> tuple[dict | None, str]:
    """(entrée résolue, avertissement) — None si introuvable."""
    movie = e["media_type"] == "movie"
    kind = "movie" if movie else "tv"
    warn = ""
    tid = int(e.get("id") or 0)
    if not tid:
        best, scored = None, []
        for params in ({"query": e["q"]},
                       {"query": e["q"], ("year" if movie else "first_air_date_year"): e["year"]},
                       {"query": e["title"]}):
            data = tmdb._get(f"search/{kind}", params) or {}
            best, scored = _pick(data.get("results") or [], e)
            if best:
                break
        if not best:
            return None, "introuvable"
        tid = int(best["id"])
        exacts = [x for x in scored if x[1]]
        if not scored[0][1]:
            warn = "titre non exact"
        elif len(exacts) > 1 and exacts[1][0] > exacts[0][0] - 12:
            warn = "ambigu (%s)" % ", ".join(str(x[2]["id"]) for x in exacts[:3])
    det = tmdb._get(f"{kind}/{tid}") or {}
    if not det.get("id"):
        return None, f"détails TMDB indisponibles ({tid})"
    if movie:
        title = det.get("title") or e["title"]
        otitle = det.get("original_title") or ""
        date = det.get("release_date") or ""
    else:
        title = det.get("name") or e["title"]
        otitle = det.get("original_name") or ""
        date = det.get("first_air_date") or ""
    # TMDB glisse parfois des marques de direction invisibles (U+200E…) en tête de titre.
    title, otitle = _clean(title), _clean(otitle)
    poster, backdrop, overview = (det.get("poster_path") or "", det.get("backdrop_path") or "",
                                  _clean(det.get("overview") or ""))
    label = e["label"]
    season = e.get("season")
    if season:
        seas = next((s for s in (det.get("seasons") or []) if s.get("season_number") == season), None)
        if not seas:
            return None, f"saison {season} absente sur TMDB ({tid})"
        date = seas.get("air_date") or ""
        poster = seas.get("poster_path") or poster
        overview = _clean(seas.get("overview") or "") or overview
        label = f"{label} · Saison {season}" if label else f"Saison {season}"
    if not overview and not movie:
        pass
    if not overview:                     # synopsis FR vide → anglais
        en = tmdb._get(f"{kind}/{tid}", {"language": "en-US"}) or {}
        overview = _clean(en.get("overview") or "")
    out = {
        "key": e["key"], "tmdb_id": tid, "media_type": e["media_type"],
        "season": season, "title": title, "original_title": otitle,
        "year": _year(date) or e["year"], "date": date,
        "poster_path": poster, "backdrop_path": backdrop, "overview": overview,
        "label": label,
    }
    if movie and (det.get("belongs_to_collection") or {}).get("id"):
        out["collection_id"] = int(det["belongs_to_collection"]["id"])
    if season:
        out["title"] = f"{title} — Saison {season}"
        out["show_title"] = title
    return out, warn


def build(only: set | None) -> tuple[list, list]:
    from app.core.cache import MovieCache
    from app.api.tmdb import TMDBClient
    tmdb = TMDBClient(MovieCache())
    today = _dt.date.today().isoformat()
    result, problems = [], []
    for u in UNIVERSES:
        if only and u["id"] not in only:
            continue
        keys = [e["key"] for e in u["entries"]]
        dup = {k for k in keys if keys.count(k) > 1}
        if dup:
            problems.append((u["id"], "clés en double", sorted(dup)))
        entries = []
        for i, e in enumerate(u["entries"]):
            r, warn = resolve(tmdb, e)
            if r is None:
                problems.append((u["id"], e["key"], warn))
                print(f"  [KO] {u['id']:<14} {e['key']} ({e['year']}, {e['media_type']}) : {warn}")
                continue
            if warn:
                problems.append((u["id"], e["key"], f"{warn} -> {r['tmdb_id']} {r['title']} {r['date']}"))
                print(f"  [??] {u['id']:<14} {e['key']} -> {r['tmdb_id']} {r['title']} ({r['date']}) : {warn}")
            r["_i"] = i
            entries.append(r)
        # Ordre de SORTIE : date (vide/à venir sans date → fin), ordre déclaré à égalité.
        entries.sort(key=lambda r: (r["date"] or "9999-99-99", r["_i"]))
        for r in entries:
            r.pop("_i", None)
        chrono = None
        if u["chrono"]:
            have = {r["key"] for r in entries}
            miss = [k for k in u["chrono"] if k not in have]
            extra = [k for k in have if k not in u["chrono"]]
            if miss:
                problems.append((u["id"], "chrono : clés inconnues/non résolues", miss))
            if extra:
                problems.append((u["id"], "chrono : entrées absentes de l'ordre", extra))
            chrono = [k for k in u["chrono"] if k in have] + [r["key"] for r in entries
                                                              if r["key"] not in u["chrono"]]
        hero = next((r for r in entries if r["key"] == u.get("hero")), None)
        released = [r for r in entries if r["date"] and r["date"] <= today]
        hero = hero or next((r for r in reversed(released) if r["backdrop_path"]), None) \
            or (entries[0] if entries else None)
        result.append({
            "id": u["id"], "name": u["name"], "emoji": u["emoji"],
            "poster_path": (hero or {}).get("poster_path", ""),
            "backdrop_path": (hero or {}).get("backdrop_path", ""),
            "entries": entries,
            "chronological": chrono,
        })
        n_up = sum(1 for r in entries if not r["date"] or r["date"] > today)
        print(f"[OK] {u['id']:<14} {len(entries):>3} entrées ({n_up} à venir)"
              + (" + chrono" if chrono else ""))
    return result, problems


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[1])
    ap.add_argument("--check", action="store_true", help="résout et rapporte, n'écrit rien")
    ap.add_argument("--only", default="", help="ids d'univers séparés par des virgules")
    a = ap.parse_args()
    only = {x.strip() for x in a.only.split(",") if x.strip()} or None
    unis, problems = build(only)
    print()
    print(f"{len(unis)} univers, {sum(len(u['entries']) for u in unis)} entrées.")
    if problems:
        print(f"{len(problems)} point(s) à vérifier :")
        for p in problems:
            print("   -", " | ".join(str(x) for x in p))
    if a.check:
        return
    if only and OUT.exists():            # mise à jour partielle : on garde les autres
        try:
            prev = json.loads(OUT.read_text(encoding="utf-8")).get("universes") or []
        except Exception:
            prev = []
        got = {u["id"] for u in unis}
        order = [u["id"] for u in UNIVERSES]
        merged = {u["id"]: u for u in prev if u.get("id") not in got}
        merged.update({u["id"]: u for u in unis})
        unis = sorted(merged.values(), key=lambda u: order.index(u["id"]) if u["id"] in order else 999)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    payload = {"version": 1,
               "generated_at": _dt.datetime.now().isoformat(timespec="seconds"),
               "source": "scripts/build_universes.py",
               "universes": unis}
    tmp = OUT.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(payload, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(tmp, OUT)
    print(f"Écrit : {OUT} ({OUT.stat().st_size // 1024} Ko)")


if __name__ == "__main__":
    main()

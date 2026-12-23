# Contributing to CinéVault

**English** · [Français plus bas](#contribuer-à-cinévault)

Thank you for taking the time. Every bug report, idea and pull request helps.

## Report a bug or suggest an idea

Open an [issue](../../issues/new/choose) and pick the matching form. The more precise the steps,
the faster it gets fixed. Never paste passwords, API keys, addresses of your home network or
screenshots showing personal data.

## Propose code

1. Fork the repository and create a branch for one change.
2. Follow [Build from source](README.md#build-from-source).
3. Run the tests that cover what you touched:
   - server: `python -m unittest tools/test_<name>.py`
   - console and Android app: `flutter test` in `server_console/` or `flutter_app/`
   - Windows player: `node --test test/*.test.js` in `desktop_app/`
4. Open a pull request that says what changes for the person using it.

## Ground rules

- No keys, passwords or tokens in the code. Personal keys go in `app/core/personal_keys.py`,
  which git ignores.
- No movies, shows, music, studio posters or personal data in the repository.
- The interface is written in French and that text is the translation key: add the English
  sentence to the dictionaries when you add a French one.
- Contributions are published under the [GPL-3.0-or-later](LICENSE).

---

# Contribuer à CinéVault

Merci de prendre le temps. Chaque bogue signalé, chaque idée et chaque pull request aide.

## Signaler un bogue ou proposer une idée

Ouvre une [issue](../../issues/new/choose) et choisis le bon formulaire. Plus les étapes sont
précises, plus la correction est rapide. Ne colle jamais de mot de passe, de clé, d'adresse de ton
réseau ni de capture montrant des données personnelles.

## Proposer du code

1. Fais une copie (*fork*) du dépôt et crée une branche pour un seul changement.
2. Suis la section [Bâtir à partir du code](README.fr.md#bâtir-à-partir-du-code).
3. Lance les tests de ce que tu as touché :
   - serveur : `python -m unittest tools/test_<nom>.py`
   - console et appli Android : `flutter test` dans `server_console/` ou `flutter_app/`
   - lecteur Windows : `node --test test/*.test.js` dans `desktop_app/`
4. Ouvre une pull request qui dit ce que ça change pour la personne qui l'utilise.

## Règles

- Aucune clé, aucun mot de passe dans le code. Les clés personnelles vont dans
  `app/core/personal_keys.py`, que git ignore.
- Aucun film, série, musique, affiche de studio ni donnée personnelle dans le dépôt.
- L'interface est écrite en français et ce texte sert de clé de traduction : ajoute la phrase
  anglaise aux dictionnaires quand tu ajoutes une phrase française.
- Les contributions sont publiées sous la [GPL-3.0 ou ultérieure](LICENSE).

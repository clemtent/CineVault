# Backup, updates and privacy

[Documentation](../README.md) · [Remote access](remote-access.md) · Next: [Troubleshooting](troubleshooting.md) · [Français](../fr/sauvegarde-vie-privee.md)

## Where your data is

In the installation folder, `%LOCALAPPDATA%\Programs\CineVault Serveur`:

| Folder | Content |
|---|---|
| `server\cache` | accounts, watch history, library information, folders, settings, posters |
| `server\logs` | technical logs |

Your movies and music stay where they are.

## Back up

1. Stop the server from the console.
2. Copy the `server\cache` folder to another drive.
3. Start the server again.

To restore, install CinéVault, stop the server, and put the folder back. The TMDB key is protected
by your Windows account: on another PC, paste it again.

## Update

| What | How |
|---|---|
| Server | run the new `CineVault-Serveur-Setup` over the old one |
| Windows player, Lite | run the new installer, or replace the portable file |
| Android / Android TV | install the new APK over the old one |

Back up before a big update.

## Privacy

- On your **home network** the server is trusting: media can be opened by devices on the same
  Wi-Fi without signing in. Do not install it on a network you do not control.
- There is **no CinéVault cloud** and no CinéVault account: accounts exist only on your server.
- CinéVault has no analytics and sends nothing to its authors.
- A fresh download contains **no library, no account and no history**.

To do its job, your server does contact some outside services:

| Service | Why | What it learns |
|---|---|---|
| TMDB | posters, details, trailers | the titles it looks up |
| Music information services (Deezer, TheAudioDB and, with your own keys, Genius, Last.fm, Spotify) | covers, artists, lyrics | artist and song names |
| YouTube | trailers, clips, downloads | the videos you ask for |
| Live TV, TV guide and radio sources | channels and programmes | your IP address, like any viewer |
| ThemerrDB, AMLL lyrics database (GitHub) | theme music of a title, word-by-word lyrics | the title looked up |
| api.ipify.org, ifconfig.me, icanhazip.com | to know your public address | your IP address |

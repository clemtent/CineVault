# Install the server

[Documentation](../README.md) · Next: [Libraries](libraries.md) · [Français](../fr/installation.md)

The server is the one PC that holds your files. Everything else (TV, phone, other computers)
connects to it. You need **Windows 10 or 11 (64-bit)**.

## 1. Download and run the installer

1. Get `CineVault-Serveur-Setup-….exe` from the
   [latest release](https://github.com/clemtent/CineVault/releases/latest).
2. Run it. No administrator rights are needed: it installs for your Windows user, in
   `%LOCALAPPDATA%\Programs\CineVault Serveur`.
3. Windows may show "Windows protected your PC", because the file has no commercial certificate:
   **More info → Run anyway**. You can check the file against `SHA256SUMS.txt` first:

```powershell
Get-FileHash .\CineVault-Serveur-Setup-1.12.0.exe -Algorithm SHA256
```

The installer is in French; the console follows your Windows language (English or French). The
installer offers two options: a desktop shortcut, and starting the server with
Windows. Python and FFmpeg are included, you install nothing else.

## 2. The first-run assistant

Open **CinéVault Serveur** (the console, "La Régie"). On a new installation there is no account and
no library: you create everything yourself, in four steps.

| Step | What you do |
|---|---|
| **Your administrator account** | A user name and a password (at least 6 characters). This account manages the server |
| **Your folders** | Point to where your movies, TV shows and music are. You can skip and add them later |
| **Posters and details** | Paste your free TMDB key (see below). You can skip and add it later |
| **Startup** | Start with Windows, and how often to scan for new files |

Then the server scans your folders and downloads the posters. A large library takes a while the
first time.

## 3. The free TMDB key

Posters, synopses and cast come from [TMDB](https://www.themoviedb.org). Each installation uses its
own key, free for personal use:

1. Create an account at https://www.themoviedb.org/signup and confirm your e-mail.
2. Open https://www.themoviedb.org/settings/api and request a key (personal, non-commercial use).
3. Copy the **API Key** or the **API Read Access Token**.
4. Paste it in the assistant, or later in the console's library settings, then test and save.

The key is encrypted with your Windows account. Without a key your files still play, but there are
no posters and no descriptions.

## 4. Let the other devices in

When Windows asks about network access, allow it on **private networks**.

To find the address of the server PC: **Windows Settings → Network → Properties → IPv4 address**.
It looks like `192.168.1.50`. The CinéVault address is that number followed by `:5174`.

Test it from another computer or a phone on the same Wi-Fi: `http://192.168.1.50:5174`.

> Tip: give the server PC a fixed address in your router (often called "DHCP reservation"), so the
> address does not change.

## Update

Download the new installer and run it over the old one. Your accounts, watch history and libraries
are kept. See [Backup and updates](backup-privacy.md).

## Uninstall

Windows Settings → Apps → CinéVault Serveur. Your data (`server\cache` in the installation folder)
is **not** deleted. Delete that folder yourself if you want to remove everything. Your movies and
music are never touched.

# Troubleshooting

[Documentation](../README.md) · [Backup and privacy](backup-privacy.md) · [Français](../fr/depannage.md)

**Windows says "Windows protected your PC".** The files have no commercial certificate:
**More info → Run anyway**. Check them against `SHA256SUMS.txt` if in doubt.

**The phone or TV cannot find the server.**
- Is the server PC on, and the console showing the server as online?
- Same network (not the "guest" Wi-Fi)?
- Address written with the port: `192.168.1.50:5174`.
- Windows firewall: allow CinéVault on **private** networks, and set your home network to
  "Private" in Windows.

**No posters, no synopses.** Add your TMDB key in the console and test it, then run a scan.

**A movie has the wrong poster or title.** Name it `Title (Year).ext`, then **Settings → Library
health** in the web player (administrator).

**A file does not appear.** Is its folder in **Libraries**? Is the drive connected? Is the format
supported (see [Libraries](libraries.md))? Start a scan.

**A video stutters or will not play.** In the player, lower the quality or choose the compatibility
mode. Converting 4K needs a recent processor or graphics card.

**No sound or wrong language.** Choose the audio track in the player settings.

**You cannot create an account from the login screen.** By default this only works from the home
network (a Tailscale connection counts as remote). Ask for an invitation link, or change the
setting: see [Accounts](accounts.md#who-can-create-an-account).

**"Create the administrator account first".** Open the console on the server PC and finish the
first-run assistant.

**Port 5174 is already used.** Another CinéVault or another program is running: close it, or
restart the PC.

Still stuck? Open an [issue](https://github.com/clemtent/CineVault/issues) with what you did, what
you saw and your CinéVault version. Never paste passwords, keys or your public address.

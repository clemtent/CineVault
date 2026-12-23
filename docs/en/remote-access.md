# Watch away from home

[Documentation](../README.md) · [Live TV and music](live-tv-music.md) · Next: [Backup and privacy](backup-privacy.md) · [Français](../fr/acces-distant.md)

At home nothing is needed. From outside, choose one of these ways.

## Recommended: a private network (Tailscale)

[Tailscale](https://tailscale.com) is free for personal use and opens **nothing** on your router.

1. Install Tailscale on the server PC and sign in.
2. Install it on your phone or laptop with the same account.
3. In CinéVault, use the Tailscale address of the server, for example `100.x.y.z:5174`.

Only your own devices can reach the server.

## Opening a port (read the warning first)

The console's **Remote access** page tests whether your server can be reached from outside, can ask
your router to open the port (UPnP), and shows your public address. You can also forward TCP port
`5174` to the server PC yourself in the router.

> ⚠️ Know what this means:
> - **Anyone who finds the address can create an account** and watch your movies, shows and music
>   (see [Accounts](accounts.md)).
> - The connection is plain **HTTP**: passwords are not encrypted on the way.
>
> If you do it anyway, put an **HTTPS reverse proxy** (Caddy, Nginx, a tunnel service…) in front of
> the server, restrict who can reach it, and use a strong password that you use nowhere else.

To stop: remove the port rule in your router.

## Slow connection

Your home **upload** speed is the limit. Lower the quality in the player (720p or 480p); the server
converts the video on the fly, which uses its processor.

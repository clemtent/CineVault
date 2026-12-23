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
> - Your login page is visible to the whole Internet. By default nobody can create an account there
>   from outside: keep that setting (see [Accounts](accounts.md#who-can-create-an-account)).
> - The connection is plain **HTTP**: passwords are not encrypted on the way.
>
> If you do it anyway, restrict who can reach the server and use a strong password that you use
> nowhere else.

> 🚫 **Do not put a reverse proxy installed at home (Caddy, Nginx…) in front of the server.** It would
> think everyone is at home: videos would open without signing in and, with the default setting,
> anyone could create an account. For HTTPS, use Tailscale or a Cloudflare tunnel, which the server
> recognises as remote.

To stop: remove the port rule in your router.

## Slow connection

Your home **upload** speed is the limit. Lower the quality in the player (720p or 480p); the server
converts the video on the fly, which uses its processor.

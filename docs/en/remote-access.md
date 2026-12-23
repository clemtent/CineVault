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

To stop: remove the port rule in your router.

### HTTPS with a reverse proxy

You can put Caddy, Nginx, Apache or Traefik in front of the server. CinéVault recognises a proxy by
the headers it adds and then treats its visitors as remote: signing in is required for videos and,
by default, no account can be created.

- **Caddy, Apache and Traefik** add these headers by themselves.
- **Nginx adds none**: put this line with your `proxy_pass`, or the server will think the whole
  Internet is at home.

  ```nginx
  proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
  ```

**Check before sharing the address:** from your phone on mobile data, open it and choose
"Create an account". The page must say that it is reserved for the home network.

## Slow connection

Your home **upload** speed is the limit. Lower the quality in the player (720p or 480p); the server
converts the video on the fly, which uses its processor.

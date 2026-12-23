# Accounts and household

[Documentation](../README.md) · [Libraries](libraries.md) · Next: [Apps](apps.md) · [Français](../fr/comptes.md)

A new installation has **no account at all**. The first one, created in the console, is the
administrator. Everyone then has their own account, watch history, resume points, favourites and
settings.

## Add people

- **In the console → Accounts**: create the account yourself and choose its libraries.
- **With an invitation link** (console → Household and invitations): pick an expiry and the allowed
  libraries, then send the link. Set the public address of your server first, or the link only
  works at home.
- **From the login screen**: "Create an account". By default this only works from your home network.

## Who can create an account

In the console: **Settings → Household and access → Who can create an account**.

| Choice | What the login screen allows |
|---|---|
| **Home network only** (default) | A device at home can create an account. From outside, an invitation is needed. |
| **By invitation only** | Nobody signs up on their own, even at home. |
| **Open to everyone** | Anyone who can reach the server can create an account. |

Invitation links and the accounts you create in the console work with all three choices.
A new account can see your movies, shows, music and YouTube videos (not the private "Other"
library).

"Home" means a local network address, as the server sees it:

- a connection through **Tailscale** (`100.x.y.z`) or a **Cloudflare tunnel** counts as **remote**;
- anything coming through a **reverse proxy** (Caddy, Nginx…) also counts as **remote**, even from
  home: see [Remote access](remote-access.md#https-with-a-reverse-proxy).

## Who sees what

In **Accounts**, choose an account, then **Edit access**. Public libraries (movies, shows, music,
music videos, YouTube) are allowed by default and can be removed per account. Private libraries are
denied by default. Administrators always see everything.

## Passwords

An account created from the login screen may have a password as short as 4 characters: ask your
family to choose longer ones.

There is no "forgot my password" yet.

- A household member: the administrator deletes the account and creates a new one. That account's
  history is lost.
- The only administrator: restore a [backup](backup-privacy.md). As a last resort, stop the server
  and delete `server\cache\users.db`: the console will ask you to create the first administrator
  again, and **all accounts and watch history are erased**.

## Requests and watching together

Members can request a movie or a show they do not find; the administrator sees the requests.
Video rooms and music "Jams" let several people watch or listen at the same moment, with a code.

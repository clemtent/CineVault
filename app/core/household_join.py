"""Public landing page and bounded redemption for a private invitation link."""

import json
import secrets
import sqlite3

from flask import Response, jsonify, request

from app.core.household_invitations import AcceptanceRate, InvitationError, accept_invitation


_PAGE = '''<!doctype html>
<html lang="fr">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="robots" content="noindex,nofollow">
  <meta name="referrer" content="no-referrer">
  <title>Rejoindre le foyer · CinéVault</title>
  <style nonce="__NONCE__">
    :root { color-scheme:dark; color:#f2f3f5; background:#111214; font-family:system-ui,"Segoe UI",sans-serif;
      --muted:#bec1c7; --line:#3d4048; --gold:#ffc583; --panel:#1d1f23; }
    * { box-sizing:border-box; }
    body { margin:0; min-height:100vh; display:grid; place-items:center; padding:24px;
      background:radial-gradient(ellipse at 50% 0,#262421,transparent 65%); }
    main { width:min(100%,500px); padding:clamp(22px,5vw,38px); border:1px solid var(--line);
      border-radius:20px; background:var(--panel); box-shadow:0 18px 54px #0006; }
    header { display:flex; align-items:center; gap:12px; font-weight:750; font-size:20px; }
    header img { width:35px; height:35px; object-fit:contain; }
    h1 { font-size:clamp(25px,6vw,34px); line-height:1.12; margin:20px 0 9px; letter-spacing:-.035em; }
    p { line-height:1.5; color:var(--muted); margin:0 0 18px; }
    form { display:grid; gap:14px; }
    fieldset { display:flex; flex-wrap:wrap; gap:7px; border:0; padding:0; margin:0 0 2px; }
    fieldset label { display:flex; align-items:center; gap:6px; padding:8px 10px; border-radius:9px;
      border:1px solid var(--line); background:#24262a; color:#e4e5e8; font-size:13px; cursor:pointer; }
    fieldset label:has(:checked) { background:#393128; color:var(--gold); border-color:#68503b; }
    fieldset input { accent-color:var(--gold); }
    .field { display:grid; gap:6px; font-size:14px; font-weight:600; }
    .field input { width:100%; min-height:43px; border:1px solid var(--line); border-radius:9px;
      padding:9px 11px; background:#151619; color:inherit; font:inherit; }
    :focus-visible { outline:2px solid var(--gold); outline-offset:2px; }
    button,a.action { width:100%; min-height:43px; display:grid; place-items:center; border:0; border-radius:10px;
      background:var(--gold); color:#261709; font:inherit; font-weight:750; cursor:pointer; text-decoration:none; }
    button:disabled { opacity:.65; cursor:wait; }
    #status { margin:0; color:#ffacb6; }
    #status:empty { display:none; }
    [hidden] { display:none!important; }
  </style>
</head>
<body>
  <main>
    <header><img src="/static/cinevault-mark.png" alt="" width="35" height="35"> CinéVault</header>
    <h1>Rejoindre le foyer</h1>
    <p>Utilise un compte existant ou crée ton compte sur ce serveur.</p>
    <form id="join" hidden>
      <fieldset aria-label="Mode de connexion">
        <label><input type="radio" name="mode" value="create" checked> Créer un compte</label>
        <label><input type="radio" name="mode" value="existing"> J’ai déjà un compte</label>
      </fieldset>
      <label class="field">Identifiant<input name="username" autocomplete="username" required maxlength="128"></label>
      <label class="field" id="name-field">Nom affiché<input name="display_name" autocomplete="nickname" required maxlength="80"></label>
      <label class="field">Mot de passe<input name="password" type="password" autocomplete="new-password" required minlength="8" maxlength="128"></label>
      <button type="submit">Accepter l’invitation</button>
    </form>
    <p id="status" role="status" aria-live="polite"></p>
    <a id="continue" href="/" class="action" hidden>Ouvrir CinéVault</a>
    <noscript><p>Active JavaScript pour ouvrir le formulaire d’invitation.</p></noscript>
  </main>
  <script nonce="__NONCE__">
    const token = window.location.hash.slice(1);
    const form = document.getElementById('join');
    const status = document.getElementById('status');
    const next = document.getElementById('continue');
    const nameField = document.getElementById('name-field');
    const nameInput = form.elements.namedItem('display_name');
    const password = form.elements.namedItem('password');
    const button = form.querySelector('button');
    if (/^[A-Za-z0-9_-]{43}$/.test(token)) form.hidden = false;
    else status.textContent = 'Ce lien d’invitation est incomplet.';
    form.addEventListener('change', () => {
      const creating = new FormData(form).get('mode') === 'create';
      nameField.hidden = !creating;
      nameInput.required = creating;
      password.minLength = creating ? 8 : 1;
      password.autocomplete = creating ? 'new-password' : 'current-password';
    });
    form.addEventListener('submit', async (event) => {
      event.preventDefault();
      if (button.disabled) return;
      const payload = Object.fromEntries(new FormData(form));
      button.disabled = true;
      status.textContent = '';
      try {
        const response = await fetch('/api/household/invitations/accept', {
          method: 'POST', credentials: 'omit', headers: {'Content-Type': 'application/json'},
          body: JSON.stringify({...payload, token}),
        });
        const data = await response.json().catch(() => ({}));
        if (!response.ok || !data.ok) {
          status.textContent = data.error || 'L’invitation n’a pas pu être acceptée.';
          return;
        }
        history.replaceState(null, '', location.pathname);
        form.reset();
        form.hidden = true;
        document.querySelector('h1').textContent = 'Bienvenue dans le foyer';
        document.querySelector('main > p').textContent = 'Connecte-toi dans CinéVault pour accéder aux bibliothèques.';
        next.hidden = false;
        next.focus();
      } catch (_) {
        status.textContent = 'Le serveur est inaccessible. Réessaie dans un instant.';
      } finally {
        button.disabled = false;
      }
    });
  </script>
</body>
</html>'''


def register_join_routes(app, get_user_db, client_ip, clear_access_cache):
    rate = AcceptanceRate()

    @app.get('/rejoindre')
    def household_join_page():
        nonce = secrets.token_urlsafe(24)
        response = Response(_PAGE.replace('__NONCE__', nonce), content_type='text/html; charset=utf-8')
        response.headers.update({
            'Cache-Control': 'no-store',
            'Referrer-Policy': 'no-referrer',
            'X-Content-Type-Options': 'nosniff',
            'Content-Security-Policy': (
                f"default-src 'none'; img-src 'self'; style-src 'nonce-{nonce}'; script-src 'nonce-{nonce}'; "
                "connect-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'"
            ),
        })
        return response

    @app.post('/api/household/invitations/accept')
    def household_join_accept():
        try:
            if request.mimetype != 'application/json':
                raise InvitationError(400, 'Le formulaire d’invitation est invalide.')
            if request.content_length is not None and request.content_length > 8192:
                raise InvitationError(413, 'Le formulaire dépasse la taille permise.')
            raw = request.stream.read(8193)
            if len(raw) > 8192:
                raise InvitationError(413, 'Le formulaire dépasse la taille permise.')
            payload = json.loads(raw)
            token = payload.get('token') if isinstance(payload, dict) else None
            if not rate.allow(client_ip(), token):
                raise InvitationError(429, 'Trop de tentatives. Réessaie dans quelques minutes.')
            accept_invitation(get_user_db(), payload)
        except InvitationError as exc:
            return jsonify(ok=False, error=str(exc)), exc.status, {'Cache-Control': 'no-store'}
        except (ValueError, UnicodeError):
            return jsonify(ok=False, error='Le formulaire d’invitation est invalide.'), 400, {'Cache-Control': 'no-store'}
        except sqlite3.Error:
            return jsonify(ok=False, error='Le service des comptes est momentanément indisponible.'), 503, {'Cache-Control': 'no-store'}
        clear_access_cache()
        return jsonify(ok=True), 200, {'Cache-Control': 'no-store'}

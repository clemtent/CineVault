"""Qui peut créer un compte par ``POST /api/auth/register``.

Trois choix, rangés dans ``app_meta`` (users.db) et changés depuis Régie :

  • ``home``   : seulement depuis le réseau de la maison (choix par défaut) ;
  • ``invite`` : personne par ce formulaire, il faut un lien d'invitation ;
  • ``open``   : quiconque atteint le serveur.

Les liens d'invitation (``household_invitations``) et les comptes créés dans
Régie ne passent pas par ce réglage.
"""
from urllib.parse import urlsplit


HOME, INVITE, OPEN = 'home', 'invite', 'open'
POLICIES = (HOME, INVITE, OPEN)
_KEY = 'signup_policy'

_HOME_ONLY = ('signup_home_only',
              'La création de comptes est réservée au réseau de la maison. '
              'Demande une invitation au propriétaire du serveur.')
_INVITE_ONLY = ('signup_invite_only',
                'La création de comptes se fait seulement sur invitation. '
                'Demande un lien d’invitation au propriétaire du serveur.')
_FOREIGN_ORIGIN = ('signup_foreign_origin',
                   'Crée ton compte à partir de la page de ton serveur CinéVault, '
                   'avec son adresse sur le réseau de la maison.')


def get_policy(db) -> str:
    """Réglage en vigueur. Absent ou illisible comme valeur : réseau de la maison."""
    row = db._conn().execute('SELECT value FROM app_meta WHERE key=?', (_KEY,)).fetchone()
    return row['value'] if row and row['value'] in POLICIES else HOME


def set_policy(db, policy: str) -> None:
    if policy not in POLICIES:
        raise ValueError('Choix inconnu.')
    db.set_meta(_KEY, policy)


def _other_site(origin, host) -> bool:
    """La page qui envoie la demande vient-elle d'un autre site que ce serveur ?

    Sans cette vérification, une page Web quelconque ouverte sur un appareil de la
    maison pourrait créer un compte à sa place, puis s'en servir à distance. Les
    navigateurs joignent toujours ``Origin`` à un POST ; les applis n'en ont pas.
    """
    if not origin:
        return False
    try:
        return urlsplit(origin).netloc.lower() != (host or '').lower()
    except ValueError:
        return True


def refusal(db, *, remote: bool, origin=None, host='') -> tuple[str, str] | None:
    """``None`` si la création est permise, sinon ``(code, message)``."""
    policy = get_policy(db)
    if policy == OPEN:
        return None
    if policy == INVITE:
        return _INVITE_ONLY
    if remote:
        return _HOME_ONLY
    return _FOREIGN_ORIGIN if _other_site(origin, host) else None

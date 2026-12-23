"""Contexte TLS partagé : supprime ~600 ms de CPU PAR connexion HTTPS.

Mesuré sur ce serveur (i7-7700, Python 3.12, requests 2.34) :
  - `requests.get("https://…")`  : ~600 ms de CPU, car chaque nouvelle connexion recrée un
    SSLContext et re-parse tout le magasin de certificats (certifi, ~140 certificats) ;
  - même requête avec un contexte déjà chargé : ~9 ms de CPU.
Le serveur fait des centaines de requêtes HTTPS en tâche de fond (annuaire TV, TMDB, radios,
musique, YouTube…) : c'était la première cause de CPU à 60-90 % sans aucun client actif.

`install()` n'affaiblit rien : la vérification des certificats et des noms d'hôte reste exigée.
Le contexte partagé ne sert QUE pour `verify=True` sans certificat client ; `verify=False`,
un bundle personnalisé (REQUESTS_CA_BUNDLE) ou un certificat client gardent le chemin d'origine.
"""
import ssl
import threading

_lock = threading.Lock()
_requests_ctx = None      # certifi : ce que requests utilisait déjà
_system_ctx = None        # magasin Windows : ce que urllib.request utilisait déjà
_installed = False


def requests_context() -> ssl.SSLContext:
    global _requests_ctx
    if _requests_ctx is None:
        with _lock:
            if _requests_ctx is None:
                import certifi
                _requests_ctx = ssl.create_default_context(cafile=certifi.where())
    return _requests_ctx


def system_context() -> ssl.SSLContext:
    """Magasin Windows + certifi. Ce PC n'a pas toutes les autorités racines à jour : Spotify,
    par exemple, échouait en « unable to get local issuer certificate » côté urllib alors que
    `requests` (certifi) passait. L'union des deux ne retire aucune vérification."""
    global _system_ctx
    if _system_ctx is None:
        with _lock:
            if _system_ctx is None:
                ctx = ssl.create_default_context()
                try:
                    import certifi
                    ctx.load_verify_locations(cafile=certifi.where())
                except Exception:
                    pass
                _system_ctx = ctx
    return _system_ctx


def install() -> bool:
    """Idempotent. Renvoie True si les correctifs sont posés."""
    global _installed
    if _installed:
        return True
    try:
        from requests.adapters import HTTPAdapter
    except Exception:
        return False
    original_attrs = HTTPAdapter.build_connection_pool_key_attributes
    original_verify = HTTPAdapter.cert_verify

    def build_connection_pool_key_attributes(self, request, verify, cert=None):
        host_params, pool_kwargs = original_attrs(self, request, verify, cert)
        if verify is True and not cert and host_params.get("scheme") == "https":
            pool_kwargs["ssl_context"] = requests_context()
        return host_params, pool_kwargs

    def cert_verify(self, conn, url, verify, cert):
        if verify is True and not cert and str(url).lower().startswith("https"):
            # Le contexte partagé a déjà ses certificats : ne PAS les recharger (c'est le coût).
            conn.cert_reqs = "CERT_REQUIRED"
            conn.ca_certs = None
            conn.ca_cert_dir = None
            return
        return original_verify(self, conn, url, verify, cert)

    HTTPAdapter.build_connection_pool_key_attributes = build_connection_pool_key_attributes
    HTTPAdapter.cert_verify = cert_verify
    # urllib.request.urlopen(https://…) : même coût (magasin système recréé à chaque appel).
    ssl._create_default_https_context = system_context
    _installed = True
    return True

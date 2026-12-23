"""Messages de téléchargement lisibles, sans codes de terminal ni conseils tronqués."""
import re
import unicodedata

_ANSI = re.compile(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*(?:\x07|\x1b\\))")


def clean(value):
    text = _ANSI.sub("", str(value or ""))
    return re.sub(r"[\x00-\x08\x0b-\x1f\x7f]", "", text).strip()


def describe(value):
    text = clean(value)
    key = "".join(c for c in unicodedata.normalize("NFKD", text.lower()) if not unicodedata.combining(c))
    if any(s in key for s in ("not a bot", "pas un robot", "confirm you're", "confirm you’re", "sign in", "connectez-vous", "login required", "youtube_auth", "verification de connexion")):
        return {"code":"youtube_auth", "retryable":False,
                "message":"YouTube demande une vérification de connexion. Dans YouTube › Session YouTube, importe une session valide, puis réessaie ce téléchargement."}
    if any(s in key for s in ("429", "too many requests", "rate limit", "try again later", "reessayez plus tard", "limite momentanement")):
        return {"code":"rate_limited", "retryable":True,
                "message":"YouTube limite momentanément les demandes. Le téléchargement pourra être retenté après une pause."}
    text = re.sub(r"^ERROR:\s*(?:\[youtube\]\s*[A-Za-z0-9_-]{11}:\s*)?", "", text, flags=re.I)
    return {"code":"not_found" if any(s in key for s in ("aucun", "introuvable", "not found", "video unavailable", "video has been removed")) else "download_failed",
            "retryable":True, "message":text[:500] or "Le téléchargement a échoué. Réessaie dans un instant."}

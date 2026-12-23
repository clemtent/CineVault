"""Diagnostic d'une sonde échouée ; aucune réparation ni modification du média."""
import re


def describe(message):
    text=re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]","",str(message or "")).casefold()
    if "ebml header parsing failed" in text or "moov atom not found" in text:
        return {"code":"invalid_container","retry_seconds":600,
                "message":"Le fichier ne contient pas un en-tête vidéo exploitable. Il peut être incomplet, altéré ou ne pas correspondre à son extension. Vérifie sa copie d’origine."}
    if "invalid argument" in text or "input/output error" in text or "permission denied" in text or "access is denied" in text:
        return {"code":"storage_unavailable","retry_seconds":30,
                "message":"Les données du fichier ne sont pas accessibles sur le disque ou le partage. La lecture sera retentée après son retour."}
    if "délai" in text or "timeout" in text or "timed out" in text:
        return {"code":"probe_timeout","retry_seconds":30,"message":"Le disque ou le partage répond trop lentement pour analyser ce fichier. Une nouvelle tentative reste possible."}
    return {"code":"probe_unavailable","retry_seconds":30,"message":"L’analyse vidéo a échoué temporairement. Le fichier sera vérifié à nouveau."}

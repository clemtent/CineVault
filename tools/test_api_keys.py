"""Clés des services (variable d'environnement, sinon clés perso) et contrôle de la version
publique (aucune clé perso). Sans réseau."""
import base64
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))
from app.core import api_keys  # noqa: E402
import build_server_standalone as build  # noqa: E402

V3 = "0123456789abcdef0123456789abcdef"
_PAYLOAD = base64.urlsafe_b64encode(json.dumps({"aud": V3}).encode()).decode().rstrip("=")
V4 = "eyJhbGciOiJIUzI1NiJ9." + _PAYLOAD + ".c2lnbmF0dXJl"


def _without_env():
    env = {k: v for k, v in os.environ.items()
           if k not in ("CV_TMDB_KEY", "CV_RAPIDAPI_KEY", "SPOTIFY_CLIENT_ID", "CV_NAS_PASS")}
    return patch.dict(os.environ, env, clear=True)


class ApiKeysTest(unittest.TestCase):
    def test_environment_wins_over_personal_keys(self):
        with _without_env(), patch.object(api_keys, "personal", return_value="perso"):
            os.environ["CV_TMDB_KEY"] = V3
            self.assertEqual(api_keys.tmdb_credentials(), (V3, ""))
            os.environ["CV_RAPIDAPI_KEY"] = "cle-env"
            self.assertEqual(api_keys.key("RAPIDAPI_KEY", "CV_RAPIDAPI_KEY"), "cle-env")

    def test_v4_token_carries_the_v3_key(self):
        self.assertEqual(api_keys.tmdb_credentials(V4), (V3, V4))

    def test_unreadable_value_falls_back_to_personal_keys(self):
        with patch.object(api_keys, "personal", side_effect=lambda name: name), \
                patch("builtins.print"):
            self.assertEqual(api_keys.tmdb_credentials("pas-une-cle"), ("TMDB_API_KEY", "TMDB_BEARER"))

    def test_public_edition_has_no_key_at_all(self):
        # Version publique : app/core/personal_keys.py absent du paquet.
        with _without_env(), patch.dict(sys.modules, {"app.core.personal_keys": None}):
            self.assertEqual(api_keys.personal("TMDB_API_KEY"), "")
            self.assertEqual(api_keys.tmdb_credentials(), ("", ""))
            self.assertEqual(api_keys.key("RAPIDAPI_KEY", "CV_RAPIDAPI_KEY"), "")
            self.assertEqual(api_keys.key("SPOTIFY_CLIENT_ID", "SPOTIFY_CLIENT_ID"), "")

    def test_nas_password_from_env_or_personal_keys(self):
        with _without_env(), patch.object(api_keys, "personal", side_effect=lambda name: "perso-" + name):
            self.assertEqual(api_keys.nas_password(), "perso-NAS_PASS")
            os.environ["CV_NAS_PASS"] = "env-nas"
            self.assertEqual(api_keys.nas_password(), "env-nas")

    def test_no_nas_password_means_no_net_use(self):
        # Rien de configuré : un seul avertissement, et les scanners ne lancent aucun net use.
        from app.core import scanner, series_scanner
        share = r"\\serveur-absent\partage"
        with _without_env(), patch.dict(sys.modules, {"app.core.personal_keys": None}), \
                patch.object(api_keys, "_nas_warned", False), patch("builtins.print") as log, \
                patch("pathlib.Path.exists", return_value=False):
            self.assertEqual(api_keys.nas_password(), "")
            self.assertEqual(api_keys.nas_password(), "")
            self.assertEqual(sum("Aucun mot de passe" in str(c) for c in log.call_args_list), 1)
            for module in (scanner, series_scanner):
                with patch.object(module, "subprocess") as proc, patch.dict(module._last_fail, clear=True):
                    self.assertFalse(module._connect_share(share))
                    proc.run.assert_not_called()

    def test_net_use_timeout_never_logs_the_password(self):
        # subprocess.TimeoutExpired recopie la commande (mot de passe compris) dans son message.
        import subprocess as real
        from app.core import scanner, series_scanner
        share = r"\\serveur-lent\partage"
        for module in (scanner, series_scanner):
            def slow(cmd, **_kw):
                raise real.TimeoutExpired(cmd, 20)
            with patch.object(module, "nas_password", return_value="mdp-test-9876"), \
                    patch.object(module.subprocess, "run", side_effect=slow), \
                    patch("pathlib.Path.exists", return_value=False), \
                    patch.dict(module._last_fail, clear=True), patch("builtins.print") as log:
                self.assertFalse(module._connect_share(share))
            logged = " ".join(str(c) for c in log.call_args_list)
            self.assertIn("timed out", logged)
            self.assertNotIn("mdp-test-9876", logged)

    def test_no_personal_key_left_in_distributed_code(self):
        secrets = build.personal_secrets()
        if not secrets:
            self.skipTest("pas de clés perso sur ce PC")
        for name in ("server.py", "music.py", "app/api/tmdb.py", "app/core/api_keys.py",
                     "app/core/scanner.py", "app/core/series_scanner.py", "remote_server.py",
                     "generate_whisper_subs.py"):
            text = (ROOT / name).read_text(encoding="utf-8")
            for secret in secrets:
                # msg sans le secret : seul le fichier est nommé.
                self.assertFalse(secret in text, f"une clé perso est écrite dans {name}")


class PublicBuildTest(unittest.TestCase):
    def test_public_build_skips_personal_files(self):
        self.assertTrue(build._skip("core/personal_keys.py", build.PUBLIC_SKIP_IN["app"]))
        self.assertTrue(build._skip("installer/CineVault-Serveur.iss", build.PUBLIC_SKIP_IN["tools"]))
        self.assertTrue(build._skip("export_public_repo.py", build.PUBLIC_SKIP_IN["tools"]))
        self.assertTrue(build._skip("public_repo/README.md", build.PUBLIC_SKIP_IN["tools"]))
        self.assertIn("ddns_updater.py", build.PUBLIC_ROOT_DENY)

    def test_notices_cover_required_components(self):
        for needle in ("GNU GPL", "x264", "x265", "yt-dlp", "iptv-org",
                       "This product uses the TMDB API but is not endorsed or certified by TMDB."):
            self.assertIn(needle, build.NOTICES)


if __name__ == "__main__":
    unittest.main()

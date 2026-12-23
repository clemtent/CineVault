"""Public feed for immutable, locally signed application releases."""

import base64
import binascii
import json
import re
from pathlib import Path

from flask import abort, send_file


_VERSION = re.compile(r"(?:0|[1-9][0-9]{0,3})(?:\.(?:0|[1-9][0-9]{0,3})){2}")
_FILES = {
    "windows": "CineVault-Windows-Installation-{version}.exe",
    "android": "CineVault-Android-{version}-{build}.apk",
}
_MAX_RELEASE = 512 * 1024 * 1024
SERVER_RELEASE = "2026.12.02.2"


def release_overview(dist):
    dist = Path(dist)
    channels = {
        "windows": (dist / "windows", r"CineVault-Windows-Installation-(\d+\.\d+\.\d+)\.exe"),
        "android": (dist / "candidates", r"CineVault-(\d+\.\d+\.\d+)\.apk"),
        "console": (dist / "serveur", r"CineVault-Serveur-(\d+\.\d+\.\d+)\.zip"),
    }

    def sort_version(value):
        return tuple(int(part) for part in value.split("."))

    out = {"server": SERVER_RELEASE}
    for channel, (folder, pattern) in channels.items():
        try:
            files = sorted({match.group(1) for entry in folder.iterdir()
                            if (match := re.fullmatch(pattern, entry.name)) and entry.is_file()},
                           key=sort_version, reverse=True)
        except OSError:
            files = []
        deployed = None
        if channel in _FILES:
            try:
                directory = dist / "releases" / channel
                with (directory / "manifest.json").open("rb") as handle:
                    signed = json.loads(handle.read(8192))
                entry = json.loads(base64.b64decode(signed["payload"], validate=True))
                candidate = entry["version"]
                filename = _FILES[channel].format(version=candidate, build=entry["build"])
                if (_VERSION.fullmatch(candidate) and entry["channel"] == channel and entry["filename"] == filename
                        and (directory / filename).stat().st_size == entry["bytes"]):
                    deployed = candidate
            except (OSError, ValueError, KeyError, TypeError, binascii.Error, RecursionError):
                pass
        reference = deployed or next(iter(files), None)
        previous = next((version for version in files
                         if not reference or sort_version(version) < sort_version(reference)), None)
        out[channel] = {"published": deployed, "latest_package": next(iter(files), None), "previous": previous}
    return out


def register_release_updates(app, root):
    root = Path(root)

    def published(channel):
        if channel not in _FILES:
            abort(404)
        directory = root / channel
        try:
            with (directory / "manifest.json").open("rb") as stream:
                envelope = stream.read(8193)
            if len(envelope) > 8192:
                abort(404)
            signed = json.loads(envelope)
            signature = base64.b64decode(signed["signature"], validate=True)
            entry = json.loads(base64.b64decode(signed["payload"], validate=True))
            version, size, build = entry["version"], entry["bytes"], entry["build"]
            if (entry["schema"] != 1 or entry["channel"] != channel or len(signature) != 384
                    or not isinstance(version, str) or not _VERSION.fullmatch(version)
                    or entry["filename"] != _FILES[channel].format(version=version, build=build)
                    or not re.fullmatch(r"[0-9a-f]{64}", entry["sha256"])
                    or type(size) is not int or not 0 < size <= _MAX_RELEASE
                    or type(build) is not int or not (build == 0 if channel == "windows" else 0 < build <= 2100000000)):
                abort(404)
            # The clients verify the release signature. Only the published filename is public.
            artifact = directory / entry["filename"]
            if artifact.is_symlink() or artifact.resolve().parent != directory.absolute() or not artifact.is_file() or artifact.stat().st_size != size:
                abort(404)
        except (OSError, ValueError, TypeError, KeyError, binascii.Error, RecursionError):
            abort(404)
        return envelope, artifact

    @app.get("/api/releases/<channel>")
    def release_manifest(channel):
        envelope, _ = published(channel)
        return app.response_class(envelope, content_type="application/json", headers={"Cache-Control": "no-store"})

    @app.get("/api/releases/<channel>/files/<filename>")
    def release_installer(channel, filename):
        _, artifact = published(channel)
        if filename != artifact.name:
            abort(404)
        mime = "application/vnd.android.package-archive" if channel == "android" else "application/octet-stream"
        return send_file(artifact, mimetype=mime, as_attachment=True, conditional=True, max_age=86400)

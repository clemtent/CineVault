"""Outils de fond : aucun terminal Windows, sorties et priorités conservées.

Façade locale de subprocess, sans modifier le module standard ni les autres apps.
Les enfants (FFmpeg, ffprobe, scripts, tunnel) suivent la même règle.
"""
from __future__ import annotations

import os
import subprocess as _subprocess


def _options(options):
    options = dict(options)
    if os.name == "nt":
        flags = options.get("creationflags", 0)
        # Ces deux options annulent CREATE_NO_WINDOW sous Windows.
        flags &= ~(_subprocess.CREATE_NEW_CONSOLE | _subprocess.DETACHED_PROCESS)
        options["creationflags"] = flags | _subprocess.CREATE_NO_WINDOW
        info = options.get("startupinfo")
        if info is None:
            info = _subprocess.STARTUPINFO()
        else:
            import copy
            info = copy.copy(info)
        info.dwFlags |= _subprocess.STARTF_USESHOWWINDOW
        info.wShowWindow = _subprocess.SW_HIDE
        options["startupinfo"] = info
    return options


class Popen(_subprocess.Popen):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **_options(kwargs))


def run(*args, **kwargs):
    return _subprocess.run(*args, **_options(kwargs))


def call(*args, **kwargs):
    return _subprocess.call(*args, **_options(kwargs))


def check_call(*args, **kwargs):
    return _subprocess.check_call(*args, **_options(kwargs))


def check_output(*args, **kwargs):
    return _subprocess.check_output(*args, **_options(kwargs))


def __getattr__(name):
    return getattr(_subprocess, name)

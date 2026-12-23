"""Vérification des outils silencieux, sans serveur ni médias réels."""
from pathlib import Path
import os
import subprocess
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.core import hidden_subprocess as hidden


class HiddenProcessesTests(unittest.TestCase):
    @unittest.skipUnless(os.name == "nt", "Options spécifiques Windows")
    def test_windows_no_console_and_priority_preserved(self):
        priority = subprocess.BELOW_NORMAL_PRIORITY_CLASS
        original = subprocess.STARTUPINFO()
        options = hidden._options({"creationflags": priority | subprocess.CREATE_NEW_CONSOLE,
                                   "startupinfo": original})
        self.assertTrue(options["creationflags"] & subprocess.CREATE_NO_WINDOW)
        self.assertTrue(options["creationflags"] & priority)
        self.assertFalse(options["creationflags"] & subprocess.CREATE_NEW_CONSOLE)
        self.assertEqual(options["startupinfo"].wShowWindow, subprocess.SW_HIDE)
        self.assertEqual(original.dwFlags, 0)

    def test_real_output_and_exit_status(self):
        result = hidden.run([sys.executable, "-c", "print('outil discret')"],
                            capture_output=True, text=True, check=True, timeout=5)
        self.assertEqual(result.stdout.strip(), "outil discret")
        with hidden.Popen([sys.executable, "-c", "print('enfant discret')"],
                          stdout=subprocess.PIPE, text=True) as child:
            self.assertEqual(child.communicate(timeout=5)[0].strip(), "enfant discret")
            self.assertEqual(child.returncode, 0)

    def test_run_forwards_console_options(self):
        with patch.object(hidden._subprocess, "run") as run:
            hidden.run(["ffmpeg", "-version"], capture_output=True, timeout=5)
        options = run.call_args.kwargs
        self.assertEqual(options["timeout"], 5)
        if os.name == "nt":
            self.assertTrue(options["creationflags"] & subprocess.CREATE_NO_WINDOW)


if __name__ == "__main__":
    unittest.main()

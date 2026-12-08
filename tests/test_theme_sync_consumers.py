#!/usr/bin/env python3
"""How waywallen-theme-sync tells running programs about new colours."""
import importlib.machinery
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
loader = importlib.machinery.SourceFileLoader('theme_sync', str(ROOT / 'configs/local-bin/waywallen-theme-sync'))
sync = importlib.util.module_from_spec(importlib.util.spec_from_loader('theme_sync', loader))
loader.exec_module(sync)

THEME = Path('/home/u/.local/share/fcitx5/themes/Matugen/theme.conf')


class Fcitx5ReloadTest(unittest.TestCase):
    def reload(self, changed, running=('fcitx5',), have_systemd_run=True):
        started, waited = [], []

        def fake_running(name):
            return iter([(4242, 0)]) if name in running else iter([])

        class FakePopen:
            def __init__(self, command, **kwargs):
                started.append((command, kwargs))

        def fake_run(command, **kwargs):
            waited.append(command)

        def fake_which(name):
            return '/usr/bin/' + name if (name != 'systemd-run' or have_systemd_run) else None

        with patch.object(sync, 'running', fake_running), \
                patch.object(sync.subprocess, 'Popen', FakePopen), \
                patch.object(sync.subprocess, 'run', fake_run), \
                patch.object(sync.shutil, 'which', fake_which):
            sync.reload_consumers(changed)
        return started, waited

    def test_new_theme_restarts_fcitx5_outside_the_service(self):
        # fcitx5-remote -r does not load a theme directory that appeared after
        # fcitx5 started, and right after login fcitx5 may not answer yet.
        started, waited = self.reload([THEME])
        self.assertEqual(len(started), 1)
        command, kwargs = started[0]
        self.assertEqual(command[-2:], ['fcitx5', '-rd'])
        # Its own scope, so stopping the theme service cannot kill the IME.
        self.assertEqual(command[:3], ['systemd-run', '--user', '--scope'])
        self.assertTrue(kwargs.get('start_new_session'))
        self.assertNotIn(['fcitx5-remote', '-r'], waited)

    def test_without_systemd_run_it_still_restarts(self):
        started, _ = self.reload([THEME], have_systemd_run=False)
        self.assertEqual(started[0][0], ['fcitx5', '-rd'])

    def test_fcitx5_not_running_or_theme_unchanged_does_nothing(self):
        self.assertEqual(self.reload([THEME], running=()), ([], []))
        self.assertEqual(self.reload([Path('/home/u/.config/kitty/matugen.conf')]), ([], []))


if __name__ == '__main__':
    unittest.main()

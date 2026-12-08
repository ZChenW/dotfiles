#!/usr/bin/env python3
"""Doctor's view of the commands niri binds and Waybar modules start."""
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('desktop_commands', ROOT / 'scripts/desktop_commands.py')
dc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dc)


class DesktopCommandsTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.config = Path(tmp.name) / 'config'
        (self.config / 'niri').mkdir(parents=True)
        (self.config / 'waybar/scripts').mkdir(parents=True)
        env = patch.dict(os.environ, HOME=tmp.name, XDG_CONFIG_HOME=str(self.config))
        env.start()
        self.addCleanup(env.stop)

    def test_niri_spawns(self):
        (self.config / 'niri/config.kdl').write_text('''
binds {
    Mod+T { spawn "kitty-mode" "launch"; }
    // Mod+X { spawn "commented-out"; }
    Mod+V { spawn-sh "command -v voxtype >/dev/null 2>&1 && exec voxtype record toggle"; }
    Mod+P { spawn-sh "pkill fuzzel || exec fuzzel"; }
}
spawn-at-startup "/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1"
spawn-sh-at-startup "exec waywallen --no-ui"
''')
        found = dc.niri_commands(self.config / 'niri')
        self.assertIn(('name', 'kitty-mode'), [(k, c) for k, c, _ in found])
        self.assertIn(('name', 'pkill'), [(k, c) for k, c, _ in found])
        self.assertIn(('name', 'waywallen'), [(k, c) for k, c, _ in found])
        self.assertIn(('path', '/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1'),
                      [(k, c) for k, c, _ in found])
        names = [c for _, c, _ in found]
        self.assertNotIn('commented-out', names)
        self.assertNotIn('voxtype', names)       # guarded by command -v

    def test_waybar_actions(self):
        script = self.config / 'waybar/scripts/cava.sh'
        script.write_text('#!/bin/sh\n')
        script.chmod(0o755)
        (self.config / 'waybar/modules.jsonc').write_text('''{
  // a comment
  "custom/cava": { "exec": "\\"${XDG_CONFIG_HOME:-$HOME/.config}/waybar/scripts/cava.sh\\"" },
  "custom/gone": { "on-click": "\\"${XDG_CONFIG_HOME:-$HOME/.config}/waybar/scripts/gone.sh\\" x" },
  "pulseaudio": { "on-click": "pavucontrol", "on-scroll-up": "wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+" },
}''')
        found = {(k, c) for k, c, _ in dc.waybar_commands(self.config / 'waybar')}
        self.assertIn(('name', 'pavucontrol'), found)
        self.assertIn(('name', 'wpctl'), found)
        self.assertIn(('path', str(script)), found)
        self.assertIn(('path', str(self.config / 'waybar/scripts/gone.sh')), found)

    def test_missing_paths_are_reported(self):
        rows = dc.report([('path', str(self.config / 'nope'), 'waybar'), ('name', 'kitty', 'niri')])
        self.assertEqual(rows, [('missing', str(self.config / 'nope'), 'waybar'), ('name', 'kitty', 'niri')])


if __name__ == '__main__':
    unittest.main()

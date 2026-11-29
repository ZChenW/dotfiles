#!/usr/bin/env python3
"""Display backend: previews undo cleanly, saves stay tidy, and every display combination stays usable."""
import fcntl
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import socket
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'configs/config/waybar/scripts/display-backend'))
import display_guard as guard
import display_preview as preview
import niri_config as config
import niri_outputs as outputs

loader = importlib.machinery.SourceFileLoader('theme_sync', str(ROOT / 'configs/local-bin/waywallen-theme-sync'))
sync = importlib.util.module_from_spec(importlib.util.spec_from_loader('theme_sync', loader))
loader.exec_module(sync)

MODE = '2560x1440@60.000'


def output(model, enabled):
    return dict(make='Test', model=model, serial=None, current_mode=0 if enabled else None,
                modes=[dict(width=2560, height=1440, refresh_rate=60000)],
                logical=dict(x=0, y=0, scale=1.0, transform='Normal') if enabled else None)


class PreviewTest(unittest.TestCase):
    def guardian(self, live, stuck=(), **state):
        """A guardian over simulated outputs; `stuck` names outputs that ignore On."""
        self.live, self.sent = live, []
        guardian = preview.Preview.__new__(preview.Preview)
        vars(guardian).update(original={name: dict(data) for name, data in live.items()},
                              combination=preview.connection_key(live), changed=True,
                              main=None, path=Path('outputs.kdl'), original_graph=None, **state)
        guardian.check = lambda: self.live
        guardian.wait = lambda *_: None

        def ipc(request):
            if request == 'Outputs':
                return self.live
            name, action = request['Output']['output'], request['Output']['action']
            self.sent.append((name, action if isinstance(action, str) else next(iter(action))))
            if action == 'Off' or (action == 'On' and name not in stuck):
                self.live[name]['current_mode'] = 0 if action == 'On' else None
        for target, replacement in ((preview, dict(ipc=ipc)), (preview.config, dict(Graph=lambda _: None)),
                                    (preview.outputs, dict(inspect=lambda *_: []))):
            mock = patch.multiple(target, **replacement)
            mock.start()
            self.addCleanup(mock.stop)
        return guardian

    def test_revert_switches_a_newly_enabled_output_off_again(self):
        # Only the laptop was patched; the untouched external monitor is the usable alternative.
        guardian = self.guardian({'DP-7': output('External', True), 'eDP-2': output('Laptop', True)},
                                 before={'eDP-2': dict(enabled=False)})
        self.assertEqual(guardian.restore(), [])
        self.assertEqual(self.sent, [('eDP-2', 'Off')])

    def test_revert_never_switches_off_the_last_usable_output(self):
        guardian = self.guardian({'DP-7': output('External', True), 'eDP-2': output('Laptop', False)},
                                 stuck=('eDP-2',),
                                 before={'DP-7': dict(enabled=False), 'eDP-2': dict(enabled=True, mode=MODE)})
        guardian.restore()
        self.assertNotIn(('DP-7', 'Off'), self.sent)
        self.assertIsNotNone(self.live['DP-7']['current_mode'])

    def test_positions_are_applied_after_outputs_are_switched_off(self):
        # The laptop takes over the origin from the monitor that is being switched off.
        laptop = dict(enabled=True, mode=MODE, scale=1, transform='normal', position=dict(x=0, y=0), vrr='off')
        guardian = self.guardian({'DP-7': output('External', True), 'eDP-2': output('Laptop', True)},
                                 desired={'DP-7': dict(enabled=False, mode=MODE), 'eDP-2': laptop})
        guardian.apply()
        self.assertEqual([entry for entry in self.sent if entry[1] in ('Off', 'Position')],
                         [('DP-7', 'Off'), ('eDP-2', 'Position')])

    def test_untouched_outputs_are_checked_where_the_saved_layout_puts_them(self):
        # 2026-10-30: alone, the laptop sat at 0,0 by the guard's override, so turning the monitor
        # on at its saved 0,0 was refused as overlapping, though Keep puts the laptop back at 2560,179.
        laptop = dict(mode=MODE, scale=1, transform='normal', position=dict(x=2560, y=179))
        monitor = dict(enabled=True, mode=MODE, scale=1, transform='normal', position=dict(x=0, y=0), vrr='off')
        guardian = self.guardian({'DP-7': output('External', False), 'eDP-2': output('Laptop', True)})
        guardian.plan([dict(identifier='DP-7', settings=monitor)], [dict(identifier='eDP-2', settings=laptop)])
        self.assertEqual(guardian.desired, {'DP-7': monitor, 'eDP-2': laptop})
        self.assertEqual(guardian.before['eDP-2']['position'], dict(x=0, y=0))
        # An untouched output already at its saved settings is left alone.
        guardian.plan([], [dict(identifier='eDP-2', settings=dict(laptop, position=dict(x=0, y=0)))])
        self.assertEqual(guardian.desired, {})


def lit(x, y, width=2560, height=1440):
    return dict(current_mode=0, logical=dict(x=x, y=y, width=width, height=height))


class GuardTest(unittest.TestCase):
    def test_a_saved_off_laptop_panel_is_lit_when_it_is_alone(self):
        # The black screen of 2026-10-14: docked layout saved eDP-2 off, then booted undocked.
        self.assertEqual(guard.plan({'eDP-2': dict(current_mode=None, logical=None)}), [['eDP-2', 'on']])
        self.assertEqual(guard.plan({'DP-7': dict(current_mode=None, logical=None),
                                     'eDP-1': dict(current_mode=None, logical=None)}), [['eDP-1', 'on']])
        self.assertEqual(guard.plan({}), [])

    def test_a_lone_display_away_from_the_origin_is_moved_onto_it(self):
        self.assertEqual(guard.plan({'eDP-2': lit(2560, 179, 1706, 1066)}), [['eDP-2', 'position', 'set', '0', '0']])
        self.assertEqual(guard.plan({'DP-7': lit(-8655, -181)}), [['DP-7', 'position', 'set', '0', '0']])

    def test_a_layout_covering_the_origin_is_left_alone(self):
        self.assertEqual(guard.plan({'DP-7': lit(0, 0), 'eDP-2': lit(2560, 179, 1706, 1066)}), [])
        self.assertEqual(guard.plan({'eDP-1': lit(-1828, 0, 1828, 1142), 'DP-7': lit(0, 0)}), [])

    def test_a_shifted_pair_keeps_its_arrangement(self):
        self.assertEqual(guard.plan({'DP-7': lit(-8655, -181), 'eDP-2': lit(-6095, -2, 1706, 1066)}),
                         [['DP-7', 'position', 'set', '0', '0'], ['eDP-2', 'position', 'set', '2560', '179']])

    def test_the_guard_stands_aside_during_a_preview(self):
        with patch.object(guard.display_preview, 'active', lambda: True), \
                patch.object(guard, 'outputs', lambda: self.fail('read outputs during a preview')):
            self.assertIsNone(guard.settle())

    def test_the_saved_layout_returns_with_the_monitor(self):
        # 2026-11-28: lit by the guard while the monitor was away, the laptop panel stayed lit at
        # 0,0 when the monitor came back, which niri then placed at 1707,0.
        live = {'DP-7': screen(1707, 0), 'eDP-2': screen(0, 0, 1707, 1067, scale=1.5)}
        saved = {'DP-7': dict(mode=MODE, scale=1, position=dict(x=0, y=0)),
                 'eDP-2': dict(enabled=False, mode=MODE, scale=1.5, position=dict(x=2560, y=179))}
        self.assertEqual(guard.restoration(live, saved),
                         [('eDP-2', 'Off'), ('DP-7', {'Position': {'position': {'Specific': dict(x=0, y=0)}}})])
        # A saved-off screen that is already off, and a monitor where it was saved: nothing to do.
        live = {'DP-7': screen(0, 0), 'eDP-2': dict(screen(0, 0), current_mode=None, logical=None)}
        self.assertEqual(guard.restoration(live, saved), [])

    def test_restoring_switches_on_and_configures_before_placing(self):
        live = {'DP-7': dict(screen(0, 0), current_mode=None, logical=None), 'eDP-2': screen(0, 0, 1707, 1067, scale=1.5)}
        saved = {'DP-7': dict(mode=MODE, scale=1, position=dict(x=0, y=0)), 'eDP-2': dict(enabled=False)}
        names = [(name, action if isinstance(action, str) else next(iter(action)))
                 for name, action in guard.restoration(live, saved)]
        self.assertEqual(names, [('DP-7', 'On'), ('DP-7', 'Mode'), ('DP-7', 'Scale'), ('eDP-2', 'Off'), ('DP-7', 'Position')])

    def test_restoring_never_switches_off_the_only_screens_here(self):
        # Undocked with the panel saved off: plan() lights it, restoration must not undo that.
        self.assertEqual(guard.restoration({'eDP-2': screen(0, 0, 1707, 1067, scale=1.5)},
                                           {'eDP-2': dict(enabled=False)}), [])

    def test_restoring_runs_only_when_the_connected_displays_change(self):
        live = {'DP-7': screen(0, 0)}
        sent = []
        with patch.object(guard.display_preview, 'active', lambda: False), \
                patch.object(guard, 'outputs', lambda: live), \
                patch.object(guard, 'saved_settings', lambda _: {'DP-7': dict(scale=2)}), \
                patch.object(guard.display_preview, 'ipc', sent.append), \
                patch.object(guard.time, 'sleep', lambda _: None):
            connected = guard.settle(None)
            self.assertEqual(sent, [])  # first look, niri has just applied the file
            self.assertEqual(guard.settle(connected), connected)
            self.assertEqual(sent, [])  # e.g. a config reload by the theme colours
            guard.settle([('eDP-2', 'Test Laptop Unknown')])
            self.assertEqual(sent, [{'Output': {'output': 'DP-7', 'action': {'Scale': {'scale': {'Specific': 2}}}}}])

    def settled(self, live, saved, seen):
        """The (output, action) pairs settle() sends for these outputs and saved settings."""
        sent = []
        with patch.object(guard.display_preview, 'active', lambda: False), \
                patch.object(guard, 'outputs', lambda: live), \
                patch.object(guard, 'saved_settings', lambda _: saved), \
                patch.object(guard.display_preview, 'ipc', sent.append), \
                patch.object(guard.subprocess, 'run', lambda *a, **k: None), \
                patch.object(guard.time, 'sleep', lambda _: None):
            guard.settle(seen)
        return [(r['Output']['output'], r['Output']['action'] if isinstance(r['Output']['action'], str)
                 else next(iter(r['Output']['action']))) for r in sent]

    def test_a_monitor_plugged_in_is_lit_even_where_the_file_keeps_it_off(self):
        # 2026-11-29: outputs.kdl kept DP-8 off for the S2725DS; the AW3425DW plugged into DP-8
        # stayed dark. Whatever the file says, a display that has just been plugged in is meant to be used.
        panel = ('eDP-2', 'Test Laptop Unknown')
        live = {'DP-8': dict(screen(0, 0), model='Other', current_mode=None, logical=None),
                'eDP-2': screen(2560, 179, 1707, 1067, scale=1.5)}
        saved = {'DP-8': dict(enabled=False, mode=MODE, scale=1, position=dict(x=0, y=0)),
                 'eDP-2': dict(mode=MODE, scale=1.5, position=dict(x=2560, y=179))}
        self.assertEqual(self.settled(live, saved, [panel]),
                         [('DP-8', 'On'), ('DP-8', 'Mode'), ('DP-8', 'Scale'), ('DP-8', 'Position')])
        # Another monitor on the same connector counts as plugged in.
        self.assertEqual(self.settled(live, saved, [('DP-8', 'Test Screen Unknown'), panel])[0], ('DP-8', 'On'))
        # So does every monitor already there when niri starts; nothing else is touched then.
        self.assertEqual(self.settled(live, saved, None),
                         [('DP-8', 'On'), ('DP-8', 'Mode'), ('DP-8', 'Scale'), ('DP-8', 'Position')])
        # Switched off in the display settings while it stays plugged in, it stays off.
        self.assertEqual(self.settled(live, saved, guard.display_preview.connection_key(live)), [])

    def test_a_docked_layout_keeps_the_laptop_panel_off(self):
        live = {'DP-8': screen(0, 0), 'eDP-2': dict(screen(0, 0), current_mode=None, logical=None)}
        saved = {'DP-8': dict(mode=MODE, scale=1, position=dict(x=0, y=0)), 'eDP-2': dict(enabled=False)}
        self.assertEqual(self.settled(live, saved, None), [])
        self.assertEqual(self.settled(live, saved, [('DP-8', 'Test Screen Unknown')]), [])

    def test_ipc_waits_for_niri_busy_switching_the_laptop_panel(self):
        # 2026-11-28: turning eDP-2 off held niri's reply 3.4 s; a 2 s timeout reverted the preview.
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        path = os.path.join(directory.name, 'niri.sock')
        server = socket.socket(socket.AF_UNIX)
        server.bind(path)
        server.listen(1)
        self.addCleanup(server.close)

        def reply():
            peer, _ = server.accept()
            with peer:
                peer.recv(4096)
                time.sleep(3.5)
                peer.sendall(b'{"Ok":{"Handled":null}}\n')
        threading.Thread(target=reply, daemon=True).start()
        with patch.dict(os.environ, NIRI_SOCKET=path):
            self.assertEqual(preview.ipc({'Output': {'output': 'eDP-2', 'action': 'Off'}}), {'Handled': None})


def screen(x, y, width=2560, height=1440, scale=1.0):
    return dict(make='Test', model='Screen', serial=None, current_mode=0, vrr_enabled=False,
                modes=[dict(width=2560, height=1440, refresh_rate=60000)],
                logical=dict(x=x, y=y, width=width, height=height, scale=scale, transform='Normal'))


class SaveTest(unittest.TestCase):
    def test_repeated_saves_do_not_pile_up_blank_lines(self):
        with tempfile.TemporaryDirectory() as directory:
            main = Path(directory) / 'config.kdl'
            main.write_text('include "outputs.kdl"\n')
            (Path(directory) / 'outputs.kdl').write_text(
                'output "DP-7" {\n    // kept\n    mode "2560x1440@60.000";\n    position x=5 y=5;\n}\n')
            key = config.path_key(Path(directory) / 'outputs.kdl')
            request = dict(outputs=[dict(identifier='DP-7', settings=dict(mode=MODE, position=dict(x=0, y=0)))])
            graph, saved = config.Graph(main), []
            for _ in range(3):
                saved.append(outputs.edit(graph, key, request, config))
                graph = config.Graph(main, replacements={key: saved[-1]})
            self.assertEqual(saved[0], saved[2])
            self.assertEqual(saved[0], 'output "DP-7" {\n    // kept\n    mode "2560x1440@60.000";\n'
                                       '    position x=0 y=0;\n}\n')

    def test_a_display_saved_by_name_takes_over_its_connector_block(self):
        # 2026-11-29: `output "DP-8"` saved off for the S2725DS applied to the AW3425DW on DP-8 too.
        # Renamed in place, the block keeps its rank and nothing else on DP-8 inherits it.
        with tempfile.TemporaryDirectory() as directory:
            main = Path(directory) / 'config.kdl'
            main.write_text('include "outputs.kdl"\n')
            (Path(directory) / 'outputs.kdl').write_text(
                'output "DP-8" {\n    off;\n    mode "2560x1440@99.946";\n    position x=0 y=0;\n}\n'
                'output "eDP-2" {\n    scale 1.5;\n}\n')
            key = config.path_key(Path(directory) / 'outputs.kdl')
            name = 'Dell Inc. AW3425DW CBYX3B4'
            request = dict(outputs=[dict(identifier=name, settings=dict(mode='3440x1440@239.984', position=dict(x=0, y=0)),
                                         identity=dict(name='DP-8', make='Dell Inc.', model='AW3425DW', serial='CBYX3B4'))])
            text = outputs.edit(config.Graph(main), key, request, config)
            self.assertEqual(text, 'output "Dell Inc. AW3425DW CBYX3B4" {\n    mode "3440x1440@239.984";\n'
                                   '    position x=0 y=0;\n}\noutput "eDP-2" {\n    scale 1.5;\n}\n')
            rows = outputs.inspect(config.Graph(main, replacements={key: text}), key)
            self.assertEqual([(r['identifier'], r['settings'].get('enabled', True)) for r in rows],
                             [(name, True), ('eDP-2', True)])


class RecolourTest(unittest.TestCase):
    def test_recolouring_waits_only_while_a_preview_holds_its_lock(self):
        with tempfile.TemporaryDirectory() as runtime, patch.dict(os.environ, XDG_RUNTIME_DIR=runtime):
            self.assertFalse(sync.display_preview_active())
            lock = Path(runtime) / f'clavis-display-preview-{os.getuid()}.lock'
            lock.touch(0o600)
            (Path(runtime) / 'clavis-display-test').mkdir()
            (Path(runtime) / 'clavis-display-test/control').touch()
            # A socket left behind by a killed guardian does not block colours for ever.
            self.assertFalse(sync.display_preview_active())
            held = os.open(lock, os.O_RDWR)
            fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.assertTrue(sync.display_preview_active())
            os.close(held)
            self.assertFalse(sync.display_preview_active())


if __name__ == '__main__':
    unittest.main()

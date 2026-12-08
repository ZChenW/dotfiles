#!/usr/bin/env python3
"""Exercise real GTK controls/async jobs with a simulated preview guardian."""
import copy
import importlib.util
import json
import os
from pathlib import Path
import time
import subprocess
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('displays_gtk', ROOT / 'configs/config/waybar/scripts/display-settings.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
FIXTURES = ROOT / 'tests/fixtures/waybar-displays'


@unittest.skipUnless(os.environ.get('DISPLAY') or os.environ.get('WAYLAND_DISPLAY'),
                     'requires an isolated graphical display')
class DisplaysGtkTest(unittest.TestCase):
    def setUp(self):
        import warnings
        warnings.filterwarnings('ignore', category=DeprecationWarning)
        self.live = json.loads((FIXTURES / 'outputs.json').read_text())
        self.saved = dict(main='/tmp/test-niri.kdl', revision='fixture',
                          fragments=dict(outputs=dict(state='ready')),
                          outputs=json.loads((FIXTURES / 'saved.json').read_text()))
        self.state = dict(phase='confirming', remaining=9)
        self.calls = []
        self.actions = []
        self.windows, self.workspaces = [], []
        self.backend_delay = 0
        self.app = module.create_application()
        from gi.repository import Gio
        self.app.set_flags(Gio.ApplicationFlags.NON_UNIQUE)
        self.app.set_application_id(module.APP_ID + '.Test' + str(time.monotonic_ns()))
        self.app.register(None)
        for name, replacement in (
                ('backend_directory', lambda: Path('/tmp')),
                ('backend', self.backend),
                ('run_json', self.niri),
                # Never move the real pointer or windows of the session running the tests.
                ('niri_action', self.actions.append)):
            mock = patch.object(module, name, replacement)
            mock.start()
            self.addCleanup(mock.stop)
        self.app.do_activate()
        self.mapped_before_load = self.app.window.get_visible()  # loading needs the main loop
        self.wait(lambda: bool(self.app.rows) and not self.app.busy)

    def niri(self, argv):
        return copy.deepcopy(dict(windows=self.windows, workspaces=self.workspaces).get(argv[-1], self.live))

    def backend(self, path, script, request):
        self.calls.append(copy.deepcopy(request))
        if script == 'niri_config.py':
            return copy.deepcopy(self.saved)
        operation = request['operation']
        if operation == 'start':
            self.state = dict(phase='confirming', remaining=9)
            return dict(token='clavis-display-test')
        if operation == 'status':
            time.sleep(self.backend_delay)
            return copy.deepcopy(self.state)
        if operation == 'keep':
            self.state = dict(phase='kept')
        elif operation == 'revert':
            self.state = dict(phase='reverted', error='Changes reverted')
        return dict(schemaVersion=1)

    def wait(self, predicate):
        from gi.repository import GLib
        end = time.monotonic() + 5
        while time.monotonic() < end:
            while GLib.MainContext.default().pending():
                GLib.MainContext.default().iteration(False)
            if predicate():
                return
            time.sleep(0.01)
        self.fail('GTK state transition timed out')

    def tearDown(self):
        if self.app.window:
            self.app.close()
            self.wait(lambda: self.app.window is None)
        self.app.executor.shutdown(wait=True)

    def start_preview(self):
        self.app.rows[0]['settings']['scale'] = 1.25
        self.app.render_state()
        self.assertTrue(self.app.apply.get_sensitive())
        self.app.apply_clicked(None)
        self.wait(lambda: self.app.phase == 'confirming' and not self.app.busy)
        self.assertIn('9', self.app.apply.get_label())

    def test_keep_and_revert_reload(self):
        self.start_preview()
        self.app.apply_clicked(None)
        self.wait(lambda: self.app.phase == 'idle' and not self.app.busy)
        self.assertEqual(self.app.message.get_text(), '已保存')
        self.start_preview()
        self.app.reset_clicked(None)
        self.wait(lambda: self.app.phase == 'idle' and not self.app.busy)
        self.assertEqual(self.app.message.get_text(), '已还原')

    def test_timeout_and_restore_errors_are_visible(self):
        self.start_preview()
        self.state = dict(phase='reverted', error='Display preview timed out')
        self.wait(lambda: self.app.phase == 'idle' and not self.app.busy)
        self.assertIn('自动还原', self.app.message.get_text())
        self.state = dict(phase='confirming', remaining=9)
        self.start_preview()
        self.state = dict(phase='reverted', error='Restore failed', restoreErrors=['output missing'])
        self.wait(lambda: self.app.phase == 'idle' and not self.app.busy)
        self.assertIn('output missing', self.app.message.get_text())

    def test_escape_while_polling_is_not_lost(self):
        from gi.repository import Gdk
        self.start_preview()
        self.backend_delay = 0.2
        self.app.poll()
        self.assertTrue(self.app.busy)
        self.assertTrue(self.app.reset.get_sensitive())
        self.app.keypress(None, SimpleNamespace(keyval=Gdk.KEY_Escape))
        self.wait(lambda: self.app.phase == 'idle' and not self.app.busy)
        self.assertTrue(any(c['operation'] == 'revert' for c in self.calls))

    def test_background_watch_preserves_interaction_and_dirty_draft(self):
        self.app.rows[0]['settings']['scale'] = 1.25
        self.app.render_state()
        self.app.watch()
        self.assertTrue(self.app.cards.get_sensitive())
        self.assertTrue(self.app.apply.get_sensitive())
        self.wait(lambda: not self.app.busy)
        self.live.pop('eDP-1')
        self.app.watch()
        self.wait(lambda: not self.app.busy)
        self.assertTrue(self.app.stale)
        self.assertEqual(self.app.rows[0]['settings']['scale'], 1.25)
        self.assertFalse(self.app.apply.get_sensitive())
        self.app.reset_clicked(None)
        self.wait(lambda: not self.app.busy)
        self.assertFalse(self.app.stale)
        self.assertEqual(len(self.app.rows), 1)

    def test_dragging_an_output_to_the_other_side_makes_an_applicable_change(self):
        external, laptop = self.app.rows
        laptop['settings']['enabled'] = True
        self.app.render_state()
        self.wait(lambda: self.app.canvas.get_allocated_width() > 1)
        canvas = self.app.canvas
        scale, shift_x, shift_y = canvas.view()
        x, y, width, height = module.output_rect(laptop['settings'])
        grab = SimpleNamespace(button=1, x=(x + width / 2) * scale + shift_x, y=(y + height / 2) * scale + shift_y)
        self.assertTrue(canvas.press(canvas, grab))
        # Drop it roughly over the external monitor's left half: it must not stay overlapping.
        left = module.output_rect(external['settings'])[0]
        drop = SimpleNamespace(button=1, x=(left - width / 4) * scale + shift_x, y=grab.y)
        canvas.motion(canvas, drop)
        canvas.release(canvas, drop)
        self.assertEqual(laptop['settings']['position']['x'], left - width)
        self.assertEqual(external['settings']['position'], external['baseline']['position'])
        self.assertTrue(self.app.apply.get_sensitive())
        self.wait(lambda: True)

    def test_wheel_scrolls_the_cards_until_a_control_is_focused(self):
        from gi.repository import Gdk, Gtk
        # Short enough that the fixture's two cards overflow and the wheel can scroll them.
        self.app.scroller.set_max_content_height(120)
        self.app.scroller.set_min_content_height(120)
        page = self.app.scroller.get_vadjustment()
        self.wait(lambda: page.get_upper() - page.get_page_size() > 50)

        def control(text):
            name, found = f"{self.app.rows[0]['name']} {text}", []

            def walk(widget):
                if widget.get_accessible().get_name() == name:
                    found.append(widget)
                elif isinstance(widget, Gtk.Container):
                    widget.foreach(walk)
            walk(self.app.cards)
            return found[0]

        def wheel(widget):
            event = Gdk.Event.new(Gdk.EventType.SCROLL)
            event.scroll.direction = Gdk.ScrollDirection.DOWN
            event.scroll.window = self.app.window.get_window()
            event.set_device(Gdk.Display.get_default().get_default_seat().get_pointer())
            Gtk.propagate_event(widget, event)
            self.wait(lambda: True)

        scale, rotation = control('缩放'), control('旋转')
        settings = self.app.rows[0]['settings']
        before = dict(scale=settings['scale'], transform=settings['transform'])
        self.app.apply.grab_focus()  # Away from every card control.
        for control in (scale, rotation):
            top = page.get_value()
            wheel(control)
            self.assertGreater(page.get_value(), top)
        self.assertEqual(settings['scale'], before['scale'])
        self.assertEqual(settings['transform'], before['transform'])
        self.assertFalse(self.app.apply.get_sensitive())
        # Clicked (focused), the control itself takes the wheel and the cards stay put.
        for control, key in ((scale, 'scale'), (rotation, 'transform')):
            control.grab_focus()
            top = page.get_value()
            wheel(control)
            self.assertNotEqual(settings[key], before[key])
            self.assertEqual(page.get_value(), top)

    def test_window_maps_with_its_cards(self):
        # niri centres a floating window by its first size; it must not map empty and grow.
        self.assertFalse(self.mapped_before_load)
        self.assertTrue(self.app.window.get_visible())
        self.assertEqual(len(self.app.cards.get_children()), 2)

    def test_panel_and_pointer_follow_a_preview_onto_the_laptop(self):
        self.windows = [dict(id=7, pid=os.getpid(), workspace_id=1)]
        self.workspaces = [dict(id=1, output='DP-7')]
        self.start_preview()
        self.assertEqual(self.actions, [])
        # The preview turns the monitor off; niri moves the workspace to the laptop at 1.5x.
        self.live['DP-7'].update(current_mode=None, logical=None)
        self.live['eDP-1'].update(current_mode=0, logical=dict(x=0, y=0, width=1707, height=1067,
                                                               scale=1.5, transform='Normal'))
        self.workspaces[0]['output'] = 'eDP-1'
        self.wait(lambda: bool(self.actions))
        self.assertEqual(self.actions, [['focus-window', '--id', '7'], ['center-window', '--id', '7'],
                                        ['focus-monitor', 'eDP-1']])
        # Once there, it is left where the user puts it.
        polls = len(self.calls)
        self.wait(lambda: len(self.calls) > polls + 1 and not self.app.busy)
        self.assertEqual(len(self.actions), 3)

    def test_apply_survives_recolouring_but_not_an_outputs_edit(self):
        # Focus crossing screens rewrites theme-colors.kdl, so the revision read at load goes stale.
        self.saved['revision'] = 'recoloured'
        self.start_preview()
        self.assertEqual([c['revision'] for c in self.calls if c['operation'] == 'start'], ['recoloured'])
        self.app.reset_clicked(None)
        self.wait(lambda: self.app.phase == 'idle' and not self.app.busy)
        self.saved['outputs'][0]['settings']['scale'] = 2
        self.app.rows[0]['settings']['scale'] = 1.25
        self.app.render_state()
        self.app.apply_clicked(None)
        self.wait(lambda: not self.app.busy)
        self.assertEqual(self.app.phase, 'idle')
        self.assertIn('重置', self.app.message.get_text())
        self.assertEqual(sum(c['operation'] == 'start' for c in self.calls), 1)

    def test_all_off_disabled_and_singleton_closes_with_revert(self):
        for row in self.app.rows:
            row['settings']['enabled'] = False
        self.app.render_state()
        self.assertFalse(self.app.apply.get_sensitive())
        self.assertIn('至少', self.app.message.get_text())
        self.app.rows[0]['settings']['enabled'] = True
        self.start_preview()
        self.app.do_activate()
        self.wait(lambda: self.app.window is None)
        self.assertTrue(any(c['operation'] == 'revert' for c in self.calls))


if __name__ == '__main__':
    if not (os.environ.get('DISPLAY') or os.environ.get('WAYLAND_DISPLAY')):
        print('SKIP: GTK display workflows require an isolated graphical display')
        sys.exit(0)
    if len(sys.argv) == 1:
        # GApplication's registration lifecycle is process-scoped, like the app.
        cases = unittest.defaultTestLoader.getTestCaseNames(DisplaysGtkTest)
        for case in cases:
            result = subprocess.run([sys.executable, __file__, '-q', f'DisplaysGtkTest.{case}'],
                                    capture_output=True, text=True)
            if result.returncode:
                print(result.stdout + result.stderr)
                sys.exit(result.returncode)
        print(f'PASS: {len(cases)} GTK display workflow tests')
    else:
        unittest.main()

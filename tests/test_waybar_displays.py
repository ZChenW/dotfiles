#!/usr/bin/env python3
"""Display drafts must preserve saved policy and never patch untouched outputs."""
import copy
import importlib.util
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('displays', ROOT / 'configs/config/waybar/scripts/display-settings.py')
displays = importlib.util.module_from_spec(spec)
spec.loader.exec_module(displays)
FIXTURES = ROOT / 'tests/fixtures/waybar-displays'


class DisplaysTest(unittest.TestCase):
    def setUp(self):
        self.live = json.loads((FIXTURES / 'outputs.json').read_text())
        self.saved = json.loads((FIXTURES / 'saved.json').read_text())
        self.rows = displays.build_rows(self.live, self.saved)

    def test_connector_and_identity_matching(self):
        self.saved[0]['identifier'] = displays.identity(self.live['DP-7']).upper()
        rows = displays.build_rows(self.live, self.saved)
        self.assertEqual(rows[0]['identifier'], self.saved[0]['identifier'])
        self.assertEqual(rows[1]['identifier'], 'eDP-1')
        self.assertTrue(all(r['editable'] for r in rows))

    def test_identifier_without_saved_configuration(self):
        rows = displays.build_rows(self.live, [])
        self.assertEqual(rows[0]['identifier'], displays.identity(self.live['DP-7']))
        self.assertEqual(rows[1]['identifier'], 'eDP-1')
        self.live['DP-9'] = copy.deepcopy(self.live['DP-7'])
        self.assertEqual(displays.build_rows(self.live, [])[0]['identifier'], 'DP-7')

    def test_duplicate_or_unmanaged_rows_are_read_only(self):
        self.saved.append(dict(self.saved[0], identifier=displays.identity(self.live['DP-7'])))
        self.assertFalse(displays.build_rows(self.live, self.saved)[0]['editable'])
        self.saved = self.saved[:2]
        self.saved[0]['managed'] = False
        self.assertFalse(displays.build_rows(self.live, self.saved)[0]['editable'])

    def test_disabled_defaults_and_transforms(self):
        row = displays.build_rows(self.live, [])[1]
        self.assertFalse(row['settings']['enabled'])
        self.assertEqual(row['settings']['mode'], '2560x1600@240.000')
        self.assertEqual(row['settings']['position'], dict(x=0, y=0))
        output = copy.deepcopy(self.live['DP-7'])
        output['logical']['transform'] = 'Flipped90'
        self.assertEqual(displays.defaults(output, {})['transform'], 'flipped-90')

    def test_preserve_unknown_policy_in_patch(self):
        policy = dict(hotCorners=False, focusAtStartup=True, gaps=12,
                      **{'preset-column-widths': [{'proportion': 0.5}],
                         'always-center-single-column': True})
        self.saved[0]['settings'].update(policy)
        rows = displays.build_rows(self.live, self.saved)
        rows[0]['settings']['scale'] = 1.25
        patch = displays.patches(rows)[0]
        for key, value in policy.items():
            self.assertEqual(patch['settings'][key], value)
        patch['settings']['preset-column-widths'].append({'proportion': 0.8})
        self.assertEqual(rows[0]['settings']['preset-column-widths'], [{'proportion': 0.5}])

    def test_only_changed_editable_rows_are_patched(self):
        self.assertEqual(displays.patches(self.rows), [])
        self.rows[0]['settings']['scale'] = 1.5
        self.assertEqual(len(displays.patches(self.rows)), 1)
        self.assertEqual(displays.patches(self.rows)[0]['identity']['name'], 'DP-7')
        self.rows[0]['editable'] = False
        self.assertEqual(displays.patches(self.rows), [])

    def test_mode_format_grouping_deduplication_and_sort(self):
        modes = self.live['DP-7']['modes']
        self.assertEqual(displays.mode_string(modes[1]), '2560x1440@99.946')
        groups = displays.mode_groups(modes)
        self.assertEqual(next(iter(groups)), (2560, 1440))
        self.assertEqual(groups[(2560, 1440)], [99946, 59951])
        self.assertEqual(groups[(1920, 1080)], [60000, 59939, 50000])

    def test_logical_size_and_arrangement(self):
        settings = dict(mode='2560x1600@240.000', scale=1.4, transform='90')
        self.assertEqual(displays.logical_size(settings), (1143, 1829))
        self.rows[1]['settings']['enabled'] = True
        self.rows[1]['settings']['transform'] = '90'
        displays.arrange(self.rows)
        self.assertEqual(self.rows[0]['settings']['position'], dict(x=0, y=0))
        self.assertEqual(self.rows[1]['settings']['position'], dict(x=2560, y=0))
        self.assertEqual(self.rows[0]['baseline']['position']['x'], -4388)

    def test_drag_snaps_to_nearby_edges_only(self):
        other = [(0, 0, 2560, 1440)]
        self.assertEqual(displays.snap_position((2575.4, 12.2, 1829, 1143), other, 20), (2560, 0))
        self.assertEqual(displays.snap_position((2700, 12, 1829, 1143), other, 20), (2700, 0))
        self.assertEqual(displays.snap_position((2700, 310, 1829, 1143), other, 20), (2700, 297))

    def test_panel_screen_is_found_by_process(self):
        windows = [dict(id=3, pid=10, workspace_id=1), dict(id=7, pid=42, workspace_id=2)]
        workspaces = [dict(id=1, output='eDP-1'), dict(id=2, output='DP-7')]
        self.assertEqual(displays.panel_screen(windows, workspaces, self.live, 42), (7, ('DP-7', 2560, 1440)))
        # Not mapped yet, or on a screen niri has already turned off.
        self.assertIsNone(displays.panel_screen(windows, workspaces, self.live, 99))
        self.assertIsNone(displays.panel_screen(windows, workspaces, self.live, 10))

    def test_recenter_only_once_the_panels_screen_is_gone(self):
        # 2026-11-09: switched from the monitor to the laptop at 1.5x, niri kept the panel's
        # top edge proportionally and left 保留更改/重置 below the screen.
        monitor, laptop = ('DP-7', 2560, 1440), ('eDP-1', 1707, 1067)
        live = {'DP-7': dict(logical=dict(width=2560, height=1440)), 'eDP-1': dict(logical=None)}
        self.assertEqual(displays.recenter(monitor, (7, monitor), live), [])
        self.assertEqual(displays.recenter(None, (7, monitor), live), [])
        live = {'DP-7': dict(logical=None), 'eDP-1': dict(logical=dict(width=1707, height=1067))}
        self.assertEqual(displays.recenter(monitor, (7, laptop), live),
                         [['focus-window', '--id', '7'], ['center-window', '--id', '7'], ['focus-monitor', 'eDP-1']])
        self.assertEqual(displays.recenter(monitor, None, live), [])
        # A new scale shrinks the same screen under the panel.
        self.assertEqual(len(displays.recenter(('eDP-1', 2560, 1600), (7, laptop), live)), 3)

    def test_drop_settles_on_nearest_free_edge(self):
        other = [(0, 0, 2560, 1440)]
        # Overlapping near the right edge lands flush on the right, keeping its height.
        self.assertEqual(displays.settle_position((2000, 100, 1829, 1143), other), (2560, 100))
        # Dropped above with a gap lands on top, keeping its horizontal offset.
        self.assertEqual(displays.settle_position((300, -2000, 1829, 1143), other), (300, -1143))
        # Already adjacent: untouched.
        self.assertEqual(displays.settle_position((-1829, 200, 1829, 1143), other), (-1829, 200))
        # A third output never lands on top of the second.
        pair = other + [(2560, 0, 1829, 1143)]
        placed = displays.settle_position((2600, 50, 1920, 1080), pair)
        self.assertFalse(any(displays.overlaps((*placed, 1920, 1080), o) for o in pair))
        self.assertTrue(any(displays.touches((*placed, 1920, 1080), o) for o in pair))

    def test_enabling_an_overlapping_output_moves_it_beside_the_other(self):
        self.rows[1]['settings']['position'] = dict(x=-4000, y=0)
        self.rows[1]['settings']['enabled'] = True
        displays.settle_row(self.rows[1], self.rows)
        first, second = (displays.output_rect(r['settings']) for r in self.rows)
        self.assertFalse(displays.overlaps(first, second))
        self.assertTrue(displays.touches(first, second))
        self.assertEqual(self.rows[0]['settings']['position'], dict(x=-4388, y=0))

    def test_frontend_validation(self):
        for row in self.rows:
            row['settings']['enabled'] = False
        self.assertIn('至少', displays.validation(self.rows))
        self.rows[0]['settings']['enabled'] = True
        self.rows[0]['settings']['mode'] = ''
        self.assertIn('显示模式', displays.validation(self.rows))

    def test_errors_even_with_nonzero_exit_and_terminal_status(self):
        with self.assertRaisesRegex(RuntimeError, 'Configuration changed'):
            displays.decode_response(1, '{"error":"Configuration changed"}', '')
        state = displays.decode_response(0, '{"phase":"reverted","error":"Changes reverted"}', '')
        self.assertEqual(displays.status_message(state), '已还原')
        self.assertIn('超时', displays.status_message(dict(error='Display preview timed out')))
        self.assertIn('restore failed', displays.status_message(dict(
            phase='reverted', error='Changes reverted', restoreErrors=['restore failed'])))

    def test_cards_keep_their_order_whatever_order_niri_sends(self):
        # 2026-11-28: niri's outputs are a hash map, so DP-8 and eDP-2 swapped places after applies.
        reversed_live = dict(reversed(list(self.live.items())))
        self.assertEqual([r['name'] for r in displays.build_rows(reversed_live, self.saved)], ['DP-7', 'eDP-1'])
        self.assertEqual([r['name'] for r in self.rows], ['DP-7', 'eDP-1'])

    def test_the_switch_shows_a_lit_screen_the_file_has_off(self):
        # 2026-11-28: the guard lit the laptop panel while the monitor was away and niri kept it
        # lit after the monitor returned; the panel showed it off, so it could not be turned off.
        self.live['eDP-1'].update(current_mode=0, logical=dict(x=0, y=0, width=1829, height=1143,
                                                               scale=1.4, transform='Normal'))
        rows = displays.build_rows(self.live, self.saved)
        self.assertTrue(rows[1]['settings']['enabled'])
        self.assertFalse(rows[1]['saved']['enabled'])
        self.assertEqual(displays.patches(rows), [])  # nothing to apply until the user changes something
        rows[1]['settings']['enabled'] = False
        self.assertEqual([(p['identifier'], p['settings']['enabled']) for p in displays.patches(rows)],
                         [('eDP-1', False)])
        # Changing only the monitor still saves the panel as lit, as shown, instead of the
        # preview switching it off behind the user's back.
        rows = displays.build_rows(self.live, self.saved)
        rows[0]['settings']['scale'] = 1.25
        self.assertEqual([(p['identifier'], p['settings']['enabled']) for p in displays.patches(rows)],
                         [(displays.identity(self.live['DP-7']), True), ('eDP-1', True)])

    def test_a_monitor_is_saved_under_its_own_name_not_its_connector(self):
        # 2026-11-29: a block saved as DP-8 for one monitor applied to the next monitor on DP-8.
        # Its next save moves the connector's block to make, model and serial.
        rows = displays.build_rows(self.live, self.saved)
        self.assertEqual(rows[0]['identifier'], displays.identity(self.live['DP-7']))
        self.assertEqual(rows[0]['saved']['position'], dict(x=-4388, y=0))  # still read from the DP-7 block
        self.assertTrue(rows[0]['editable'])
        self.assertEqual(rows[1]['identifier'], 'eDP-1')  # the built-in panel keeps its connector
        # Two identical monitors are told apart by their connectors only.
        self.live['DP-9'] = copy.deepcopy(self.live['DP-7'])
        self.assertEqual(displays.build_rows(self.live, self.saved)[0]['identifier'], 'DP-7')

    def test_a_display_without_a_block_is_saved_on(self):
        rows = displays.build_rows(self.live, [])
        self.assertTrue(rows[0]['saved']['enabled'])
        self.assertFalse(rows[1]['settings']['enabled'])  # eDP-1 is off now, by a runtime override

    def test_apply_uses_a_fresh_revision_while_the_outputs_are_unchanged(self):
        # theme-colors.kdl changes with focus, which changed the revision under the open panel.
        loaded = dict(main='/c/config.kdl', revision='old', outputs=self.saved)
        fresh = dict(copy.deepcopy(loaded), revision='recoloured')
        self.assertEqual(displays.current_revision(loaded, fresh), 'recoloured')
        fresh['outputs'][0]['settings']['scale'] = 2
        with self.assertRaisesRegex(RuntimeError, '重置'):
            displays.current_revision(loaded, fresh)
        with self.assertRaisesRegex(RuntimeError, 'broken'):
            displays.current_revision(loaded, dict(loaded, error='broken'))

    def test_revert_reasons_are_explained(self):
        message = displays.status_message(dict(phase='reverted', error='timed out'))
        self.assertIn('niri 没有及时响应', message)
        self.assertIn('已还原', message)

    def test_saved_settings_are_not_mutated(self):
        baseline = copy.deepcopy(self.saved)
        self.rows[0]['settings']['position']['x'] = 0
        self.assertEqual(self.saved, baseline)


if __name__ == '__main__':
    unittest.main()

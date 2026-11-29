#!/usr/bin/env python3
"""Keeps whichever displays are connected usable, without touching the saved layout.

outputs.kdl holds one layout for every combination of displays, so a choice that
is right while docked can be wrong on the road:

- the laptop panel saved as off leaves a laptop-only start with nothing lit;
- positions relative to an external monitor leave a lone panel away from 0,0,
  where Chromium draws window-modal dialogs ("Leave site?") out of view and only
  the darkened window remains;
- a monitor saved as off, or another monitor on that connector, stays dark when
  plugged in (see switched_on), so a monitor just plugged in is always lit.

Whenever niri starts, loads its config, or a display is plugged or unplugged, this
switches the laptop panel on if nothing is lit and slides the lit displays so the
origin falls inside one of them. Both are runtime (IPC) overrides: the saved
layout stays as the display settings wrote it.

niri keeps runtime overrides until the outputs in the config file change, across
hotplug too, so when the set of connected displays changes this first puts them
back to their saved settings (see restoration) and the saved layout wins again.
Started by niri (spawn-at-startup); exits with niri's event stream.
"""
import json
import selectors
import subprocess
import time

import display_preview

INTERNAL = ('eDP', 'LVDS', 'DSI')
SETTLE = 1.0  # niri finishes configuring a hotplugged connector before we look
TIMEOUT = 10  # niri can block for seconds while the NVIDIA GPU switches a panel


def plan(outputs):
    """Returns the `niri msg output` argument lists that make these outputs usable."""
    if not outputs:
        return []
    lit = {name: data['logical'] for name, data in outputs.items()
           if data.get('current_mode') is not None and data.get('logical')}
    if not lit:
        # Nothing to see: prefer the panel that is physically there.
        name = min(outputs, key=lambda n: (not n.startswith(INTERNAL), n))
        return [[name, 'on']]
    if any(r['x'] <= 0 < r['x'] + r['width'] and r['y'] <= 0 < r['y'] + r['height'] for r in lit.values()):
        return []
    # The leftmost display's corner becomes the origin; the arrangement is kept.
    corner = min(lit.values(), key=lambda r: (r['x'], r['y']))
    return [[name, 'position', 'set', str(r['x'] - corner['x']), str(r['y'] - corner['y'])]
            for name, r in sorted(lit.items())]


def restoration(live, saved):
    """The (output, IPC action) pairs that put connected outputs back to their saved settings.

    2026-11-28: the monitor dropped out, so this guard lit the laptop panel saved as off and
    slid it to the origin. niri kept both overrides when the monitor came back three hours
    later: the panel stayed lit on the left, pushing the monitor aside, and the display
    settings showed it as off. Same order as a preview: light and configure, switch off,
    then place, so nothing is placed over a screen that is still on.
    """
    on = {name: s for name, s in saved.items() if s.get('enabled', True)}
    if not on:
        return []  # nothing here is saved on: plan() lights the panel instead
    now = {name: display_preview.live_settings(data) for name, data in live.items()}
    requests = []
    for name, settings in sorted(on.items()):
        if display_preview.verified(settings, live[name], position=False):
            continue
        if not now[name]['enabled']:
            requests.append((name, 'On'))
        requests += [(name, a) for a in display_preview.actions(settings) if 'Position' not in a]
    requests += [(name, 'Off') for name in sorted(saved) if name not in on and now[name]['enabled']]
    requests += [(name, {'Position': {'position': {'Specific': s['position']}}})
                 for name, s in sorted(on.items()) if s.get('position') and s['position'] != now[name].get('position')]
    return requests


def arrivals(live, seen):
    """The external displays plugged in since `seen` (every one at startup, when `seen` is None).
    Another monitor on the same connector counts: the pairs compare connector and identity."""
    before = {tuple(pair) for pair in seen or ()}
    return {name for name, ident in display_preview.connection_key(live)
            if not name.startswith(INTERNAL) and (name, ident) not in before}


def switched_on(saved, names):
    """Saved settings with these displays on, keeping the rest of what was saved for them.

    2026-11-29: outputs.kdl kept connector DP-8 off for the S2725DS, so the AW3425DW plugged
    into DP-8 stayed dark. One file serves every desk and every monitor, so its `off` can belong
    to another monitor or another day: a monitor that has just been plugged in is lit. Switched
    off in the display settings while it stays plugged in, it stays off.
    """
    return {name: dict(s, enabled=True) if name in names else s for name, s in saved.items()}


def saved_settings(live):
    """Each connected output's settings in the niri config: its first matching block, as niri reads it."""
    config, blocks = display_preview.config, display_preview.outputs
    rows = blocks.inspect(config.Graph(config.main_path({})), None)
    return {name: next((r['settings'] for r in rows if blocks.matches(r['identifier'], dict(data, name=name))), {})
            for name, data in live.items()}


def outputs():
    return json.loads(subprocess.run(['niri', 'msg', '-j', 'outputs'], check=True,
                                     capture_output=True, text=True, timeout=TIMEOUT).stdout)


def settle(seen=None):
    """Applies plan() until it has nothing left to do, after restoration() if the connected
    displays are not the `seen` ones, with the monitors just plugged in switched on. Returns
    the connected displays, or None while a preview owns the outputs."""
    # A preview verifies the exact state it asked for; it never leaves zero displays lit.
    if display_preview.active():
        return None
    live = outputs()
    connected = display_preview.connection_key(live)
    if seen is None or connected != seen:
        arrived = arrivals(live, seen)
        try:
            saved = switched_on(saved_settings(live), arrived)
            if seen is None:
                # niri has just applied the file: only a monitor it left dark needs a hand.
                saved = {name: s for name, s in saved.items()
                         if name in arrived and live[name].get('current_mode') is None}
            requests = restoration(live, saved)
        except Exception:
            # An unreadable config must not stop the checks below, nor leave a new monitor dark.
            requests = [(name, 'On') for name in sorted(arrived) if live[name].get('current_mode') is None]
        for name, action in requests:
            try:
                display_preview.ipc({'Output': {'output': name, 'action': action}})
            except (OSError, ValueError):
                pass  # e.g. a saved mode this display lacks: the rest still applies
        if requests:
            time.sleep(0.3)
            live = outputs()
    for _ in range(3):
        actions = plan(live)
        if not actions:
            break
        for action in actions:
            subprocess.run(['niri', 'msg', 'output', *action], capture_output=True, timeout=TIMEOUT)
        time.sleep(0.3)
        live = outputs()
    return connected


def main():
    events = subprocess.Popen(['niri', 'msg', '-j', 'event-stream'], stdout=subprocess.PIPE, text=True)
    hotplug = subprocess.Popen(['udevadm', 'monitor', '--udev', '--subsystem-match=drm'],
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    watch = selectors.DefaultSelector()
    watch.register(events.stdout, selectors.EVENT_READ, 'niri')
    watch.register(hotplug.stdout, selectors.EVENT_READ, 'udev')
    due = time.monotonic()
    seen = None  # niri has just applied the file: only monitors it left dark get lit
    try:
        while True:
            for key, _ in watch.select(max(0, due - time.monotonic()) if due else None):
                line = key.fileobj.readline()
                if not line:
                    if key.data == 'niri':
                        return 0  # niri is gone
                    watch.unregister(key.fileobj)
                elif key.data == 'udev' or '"ConfigLoaded"' in line:
                    due = time.monotonic() + SETTLE
            if due and time.monotonic() >= due:
                try:
                    connected = settle(seen)
                    if connected is None:
                        due = time.monotonic() + 1
                    else:
                        seen, due = connected, None
                except (OSError, ValueError, subprocess.SubprocessError):
                    due = time.monotonic() + 2
    finally:
        for process in (events, hotplug):
            process.kill()


if __name__ == '__main__':
    raise SystemExit(main())

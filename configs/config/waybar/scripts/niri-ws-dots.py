#!/usr/bin/env python3
"""Workspace dots and current-workspace window icons for Waybar on niri.

Waybar's own niri/workspaces buttons have no tooltips, and in workspace-taskbar
mode the window icons sit inside the workspace button: after GTK3 re-maps that
button (every workspace switch with current-only), its input window covers the
icons and clicks never reach them. So both parts are plain custom modules:

  custom/ws#N   dot for workspace N on the bar's output; tooltip lists windows
  custom/win#K  icon of the K-th window (column order) on the bar's output's
                visible workspace; the icon is embedded with Waybar's
                "\\0icon\\1f<name>\\n" directive
  custom/wso#K  K-th dot of the other outputs' workspaces (outputs left to
                right, then by index); the first dot of each output gets the
                "group-start" class so CSS can draw a divider before it

  niri-ws-dots.py watch          Long-running (hidden custom/ws-watch module).
                                 Follows niri's event stream and writes
                                 $XDG_RUNTIME_DIR/waybar-niri-ws/<output>/
                                 {N.json, win-K.json, other-K.json}, then
                                 signals Waybar: SIGRTMIN+(12+N) per changed
                                 dot, SIGRTMIN+22 once if any window icon
                                 changed, SIGRTMIN+23 once if any other-output
                                 dot changed. A lock keeps one watcher when
                                 several bars start one.
  niri-ws-dots.py click N        Focus workspace N on the clicked bar's output.
  niri-ws-dots.py click-other K  Focus the workspace behind custom/wso#K.
  niri-ws-dots.py focus-win K    Focus window K of that output's visible workspace.
  niri-ws-dots.py close-win K    Close it.

Click commands get no WAYBAR_OUTPUT_NAME, so the clicked bar's output is the
only output with a Waybar layer, or else the focused output (niri focuses the
output under a click before Waybar sees it).
"""

import fcntl
import html
import json
import os
import signal
import socket
import sys
import threading
import time
from pathlib import Path

DOT_SIGNAL_BASE = 12  # dot N uses Waybar "signal": 12 + N
WIN_SIGNAL = 22  # every custom/win#K
OTHER_SIGNAL = 23  # every custom/wso#K
MAX_DOTS = 9
MAX_WINS = 10
TITLE_MAX = 60
# Dots are drawn by CSS (size, colour, pill for the visible workspace); the text
# only has to be non-empty so Waybar shows the module.
DOT_TEXT = "\u200b"

# app_id (lower case, prefix match) -> Nerd Font glyph shown in dot tooltips
APP_GLYPHS = [
    ("chromium", "\U000f02af"),
    ("google-chrome", "\U000f02af"),
    ("firefox", "\U000f0239"),
    ("microsoft-edge", "\U000f01e9"),
    ("kitty", "\U000f018d"),
    ("foot", "\U000f018d"),
    ("alacritty", "\U000f018d"),
    ("com.mitchellh.ghostty", "\U000f018d"),
    ("org.wezfurlong.wezterm", "\U000f018d"),
    ("code", "\U000f0a1e"),
    ("cursor", "\U000f0a1e"),
    ("org.gnome.nautilus", "\U000f024b"),
    ("thunar", "\U000f024b"),
    ("nemo", "\U000f024b"),
    ("steam", "\U000f04d3"),
    ("discord", "\U000f066f"),
    ("vesktop", "\U000f066f"),
    ("org.telegram", ""),
    ("wechat", "\U000f0611"),
    ("qq", "\U000f0605"),
    ("obsidian", "\U000f0b7c"),
    ("mpv", "\U000f040a"),
]
GLYPH_DEFAULT = "\U000f05af"

RELEVANT_EVENTS = {
    "WorkspacesChanged",
    "WorkspaceActivated",
    "WorkspaceActiveWindowChanged",
    "WorkspaceUrgencyChanged",
    "WindowsChanged",
    "WindowOpenedOrChanged",
    "WindowClosed",
    "WindowFocusChanged",
    "WindowLayoutsChanged",
    "WindowUrgencyChanged",
}


def runtime_dir() -> Path:
    base = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
    return Path(base) / "waybar-niri-ws"


def niri_connect() -> socket.socket:
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.connect(os.environ["NIRI_SOCKET"])
    return sock


def niri_request(request):
    with niri_connect() as sock:
        sock.sendall(json.dumps(request).encode() + b"\n")
        reply = json.loads(sock.makefile("rb").readline())
    if "Ok" not in reply:
        raise RuntimeError(f"niri: {reply}")
    return reply["Ok"]


def niri_action(action: str, **fields) -> None:
    niri_request({"Action": {action: fields}})


# ---------------------------------------------------------------- app icons


class DesktopIcons:
    """app_id -> Icon= of the matching desktop entry (by file name or StartupWMClass)."""

    def __init__(self):
        self.by_id = {}
        self.by_wmclass = {}
        self.loaded_at = 0.0
        self.load()

    def load(self):
        data_home = os.environ.get("XDG_DATA_HOME") or str(Path.home() / ".local/share")
        data_dirs = os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"
        dirs = [data_home] + data_dirs.split(":")
        by_id, by_wmclass = {}, {}
        for base in reversed(dirs):  # earlier directories take precedence
            for entry in sorted(Path(base, "applications").rglob("*.desktop")):
                icon = wmclass = None
                in_entry = False
                try:
                    lines = entry.read_text(errors="replace").splitlines()
                except OSError:
                    continue
                for line in lines:
                    if line.startswith("["):
                        in_entry = line.strip() == "[Desktop Entry]"
                    elif in_entry and line.startswith("Icon="):
                        icon = line[5:].strip()
                    elif in_entry and line.startswith("StartupWMClass="):
                        wmclass = line[15:].strip()
                if icon:
                    by_id[entry.stem.lower()] = icon
                    if wmclass:
                        by_wmclass[wmclass.lower()] = icon
        self.by_id, self.by_wmclass = by_id, by_wmclass
        self.loaded_at = time.monotonic()

    def lookup(self, app_id: str):
        app = app_id.lower()
        return (
            self.by_id.get(app)
            or self.by_wmclass.get(app)
            or self.by_id.get(app.rsplit(".", 1)[-1])
        )

    def icon_for(self, app_id: str) -> str:
        if not app_id:
            return "application-x-executable"
        icon = self.lookup(app_id)
        if icon is None and time.monotonic() - self.loaded_at > 60:
            self.load()  # maybe a newly installed app
            icon = self.lookup(app_id)
        return icon or app_id.lower()


def glyph_for(app_id: str) -> str:
    app = app_id.lower()
    for prefix, glyph in APP_GLYPHS:
        if app.startswith(prefix):
            return glyph
    return GLYPH_DEFAULT


# ---------------------------------------------------------------- state


def window_order(win):
    pos = (win.get("layout") or {}).get("pos_in_scrolling_layout")
    # Floating windows have no column; list them after the tiled ones.
    return (0, pos[0], pos[1], win["id"]) if pos else (1, 0, 0, win["id"])


def clean_title(win) -> str:
    title = " ".join((win.get("title") or win.get("app_id") or "?").split())
    if len(title) > TITLE_MAX:
        title = title[: TITLE_MAX - 1] + "…"
    return title


def niri_state():
    """Workspaces by (output, idx) and their windows in column order."""
    workspaces = niri_request("Workspaces")["Workspaces"]
    windows = niri_request("Windows")["Windows"]
    by_ws = {}
    for win in windows:
        if win.get("workspace_id") is not None:
            by_ws.setdefault(win["workspace_id"], []).append(win)
    state = {}
    for ws in workspaces:
        if ws.get("output"):
            state[(ws["output"], ws["idx"])] = (ws, sorted(by_ws.get(ws["id"], []), key=window_order))
    return state


def output_order():
    """[(connector, model)] for the enabled outputs, left to right."""
    outputs = niri_request("Outputs")["Outputs"]

    def position(item):
        logical = item[1].get("logical") or {}
        return (logical.get("x", 0), logical.get("y", 0), item[0])

    return [(name, out.get("model") or name) for name, out in sorted(outputs.items(), key=position)]


def other_workspaces(state, output, order):
    """[(ws, windows, starts_group)] for every output except `output`."""
    result = []
    for name, _model in order:
        if name == output:
            continue
        group = sorted(
            ((ws, wins) for (out, _), (ws, wins) in state.items() if out == name),
            key=lambda item: item[0]["idx"],
        )
        result += [(ws, wins, i == 0) for i, (ws, wins) in enumerate(group)]
    return result[:MAX_DOTS]


def render_dot(ws, windows, model: str, starts_group: bool = False) -> str:
    classes = ["group-start"] if starts_group else []
    if ws.get("is_active"):
        classes.append("active")
    if ws.get("is_focused"):
        classes.append("focused")
    if ws.get("is_urgent"):
        classes.append("urgent")
    if not windows:
        classes.append("empty")

    label = ws.get("name") or f"工作区 {ws['idx']}"
    lines = [f"<b>{html.escape(label)}</b> · {html.escape(model)}"]
    if not windows:
        lines.append("（空）")
    for win in windows:
        line = f"{glyph_for(win.get('app_id') or '')}  {html.escape(clean_title(win))}"
        if win["id"] == ws.get("active_window_id"):
            line = f"<b>{line}</b>"
        lines.append(line)

    return json.dumps(
        {
            "text": DOT_TEXT,
            "tooltip": "\n".join(lines),
            "class": classes,
        },
        ensure_ascii=False,
    )


def render_win(ws, win, icons: DesktopIcons) -> str:
    classes = []
    if win.get("is_focused"):
        classes.append("focused")
    elif win["id"] == ws.get("active_window_id"):
        classes.append("active")
    if win.get("is_urgent"):
        classes.append("urgent")
    icon = icons.icon_for(win.get("app_id") or "")
    return json.dumps(
        {
            "text": f"\\0icon\\1f{icon}\\n",
            "tooltip": html.escape(clean_title(win)),
            "class": classes,
        },
        ensure_ascii=False,
    )


def snapshot(icons: DesktopIcons) -> dict:
    """{(output, file name): JSON line} for every dot and visible-workspace icon."""
    state = niri_state()
    order = output_order()
    models = dict(order)
    files = {}
    for (output, idx), (ws, windows) in state.items():
        if idx <= MAX_DOTS:
            files[(output, f"{idx}.json")] = render_dot(ws, windows, models.get(output, output))
        if ws.get("is_active"):
            for k, win in enumerate(windows[:MAX_WINS], start=1):
                files[(output, f"win-{k}.json")] = render_win(ws, win, icons)
    for output in {out for out, _ in state}:
        others = other_workspaces(state, output, order)
        for k, (ws, windows, starts_group) in enumerate(others, start=1):
            model = models.get(ws["output"], ws["output"])
            files[(output, f"other-{k}.json")] = render_dot(ws, windows, model, starts_group)
    return files


# ---------------------------------------------------------------- watcher


def waybar_pids():
    uid = os.getuid()
    for proc in Path("/proc").iterdir():
        if not proc.name.isdigit():
            continue
        try:
            if (proc / "comm").read_text().strip() == "waybar" and proc.stat().st_uid == uid:
                yield int(proc.name)
        except OSError:
            continue


def publish(root: Path, previous: dict, icons: DesktopIcons) -> dict:
    current = snapshot(icons)
    changed = set()
    for key, data in current.items():
        if previous.get(key) == data:
            continue
        output, name = key
        folder = root / output
        folder.mkdir(parents=True, exist_ok=True)
        tmp = folder / f".{name}.tmp"
        tmp.write_text(data + "\n")
        os.replace(tmp, folder / name)
        changed.add(name)
    for key in previous.keys() - current.keys():
        output, name = key
        (root / output / name).unlink(missing_ok=True)
        changed.add(name)

    signals = set()
    for name in changed:
        if name.startswith("win-"):
            signals.add(WIN_SIGNAL)
        elif name.startswith("other-"):
            signals.add(OTHER_SIGNAL)
        else:
            signals.add(DOT_SIGNAL_BASE + int(name.split(".")[0]))
    if signals:
        pids = list(waybar_pids())
        for sig in sorted(signals):
            for pid in pids:
                try:
                    os.kill(pid, signal.SIGRTMIN + sig)
                except OSError:
                    pass
    return current


def watch() -> None:
    root = runtime_dir()
    root.mkdir(parents=True, exist_ok=True)
    lock = open(root / "watch.lock", "w")
    fcntl.flock(lock, fcntl.LOCK_EX)  # a second bar's watcher waits here

    for old in root.glob("*/*.json"):
        old.unlink(missing_ok=True)

    icons = DesktopIcons()
    dirty = threading.Event()

    def follow_events():
        try:
            sock = niri_connect()
            sock.sendall(b'"EventStream"\n')
            stream = sock.makefile("rb")
            stream.readline()  # {"Ok":"Handled"}
            for line in stream:
                try:
                    event = next(iter(json.loads(line)))
                except (ValueError, StopIteration):
                    continue
                if event in RELEVANT_EVENTS:
                    dirty.set()
        finally:
            os._exit(1)  # niri went away

    threading.Thread(target=follow_events, daemon=True).start()

    previous = {}
    dirty.set()
    while True:
        dirty.wait()
        time.sleep(0.05)  # let a burst of events settle
        dirty.clear()
        try:
            previous = publish(root, previous, icons)
        except (OSError, RuntimeError, ValueError) as exc:
            print(f"niri-ws-dots: {exc}", file=sys.stderr, flush=True)
        time.sleep(0.15)  # at most ~5 updates a second (terminal titles spin)


# ---------------------------------------------------------------- clicks


def bar_output() -> str:
    layers = niri_request("Layers")["Layers"]
    outputs = {layer["output"] for layer in layers if layer.get("namespace") == "waybar"}
    if len(outputs) == 1:
        return outputs.pop()
    return niri_request("FocusedOutput")["FocusedOutput"]["name"]


def click_dot(idx: int) -> None:
    ws_windows = niri_state().get((bar_output(), idx))
    if ws_windows:
        niri_action("FocusWorkspace", reference={"Id": ws_windows[0]["id"]})


def click_other(k: int) -> None:
    others = other_workspaces(niri_state(), bar_output(), output_order())
    if 0 < k <= len(others):
        niri_action("FocusWorkspace", reference={"Id": others[k - 1][0]["id"]})


def visible_window(k: int):
    output = bar_output()
    for (out, _), (ws, windows) in niri_state().items():
        if out == output and ws.get("is_active") and 0 < k <= len(windows):
            return windows[k - 1]
    return None


def main() -> int:
    args = sys.argv[1:]
    if args == ["watch"]:
        watch()
    elif len(args) == 2 and args[0] == "click":
        click_dot(int(args[1]))
    elif len(args) == 2 and args[0] == "click-other":
        click_other(int(args[1]))
    elif len(args) == 2 and args[0] in ("focus-win", "close-win"):
        win = visible_window(int(args[1]))
        if win:
            niri_action("FocusWindow" if args[0] == "focus-win" else "CloseWindow", id=win["id"])
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())

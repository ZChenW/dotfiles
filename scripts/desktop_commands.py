#!/usr/bin/env python3
"""Commands the live niri config and Waybar modules start, for Doctor.

Prints one line per command: `name<TAB>cmd<TAB>source` for a command looked
up on PATH (Doctor resolves it with the login shell niri-session imports) or
`missing<TAB>path<TAB>source` for a script path that does not exist or is not
executable. Guarded spawns (`command -v x && ...`) are skipped.
"""
import json
import os
from pathlib import Path
import re
import shlex
import sys

BUILTINS = {'command', 'exec', 'test', '[', 'true', 'false', 'cd', 'echo', 'printf',
            'read', 'export', 'source', '.', 'eval', 'set', 'if', 'then', 'fi', 'for'}
# Built-in actions of Waybar's taskbar and idle modules, not programs.
WAYBAR_ACTIONS = {'activate', 'deactivate', 'minimize', 'minimize-raise', 'maximize',
                  'fullscreen', 'close', 'toggle', 'mode', 'tz_up', 'tz_down',
                  'shift_up', 'shift_down', 'shift_reset'}
WAYBAR_KEYS = ('exec', 'exec-if', 'on-click', 'on-click-right', 'on-click-middle',
               'on-click-backward', 'on-click-forward', 'on-scroll-up', 'on-scroll-down',
               'on-double-click')


def config_home():
    return os.environ.get('XDG_CONFIG_HOME') or os.path.join(os.environ['HOME'], '.config')


def expand(word):
    word = word.replace('${XDG_CONFIG_HOME:-$HOME/.config}', config_home())
    word = os.path.expandvars(os.path.expanduser(word))
    return None if '$' in word else word


def first_command(shell):
    """The program a shell string starts, or None when it is guarded."""
    shell = shell.strip()
    if shell.startswith('command -v') or shell.startswith('['):
        return None
    try:
        lexer = shlex.shlex(shell, posix=True, punctuation_chars=True)
        lexer.whitespace_split = True
        words = list(lexer)
    except ValueError:
        return None
    while words and (words[0] == 'exec' or re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]*=.*', words[0])):
        words = words[1:]
    if not words or words[0] in BUILTINS or words[0] in WAYBAR_ACTIONS:
        return None
    return expand(words[0])


def classify(command):
    return ('path', command) if '/' in command else ('name', command)


def niri_commands(folder):
    found = []
    spawn = re.compile(r'\bspawn(?:-at-startup)?\s+"((?:\\.|[^"\\])*)"')
    spawn_sh = re.compile(r'\bspawn-sh(?:-at-startup)?\s+"((?:\\.|[^"\\])*)"')
    for path in sorted(Path(folder).glob('*.kdl')):
        for line in path.read_text(errors='replace').splitlines():
            if line.strip().startswith('//'):
                continue
            for match in spawn.finditer(line):
                command = expand(match.group(1).replace('\\"', '"'))
                if command:
                    found.append((*classify(command), 'niri'))
            for match in spawn_sh.finditer(line):
                command = first_command(match.group(1).replace('\\"', '"').replace('\\\\', '\\'))
                if command:
                    found.append((*classify(command), 'niri'))
    return found


def read_jsonc(path):
    tokens = r'("(?:\\.|[^"\\])*")|//[^\n]*|/\*[\s\S]*?\*/'
    text = re.sub(tokens, lambda m: m.group(1) or '', path.read_text(errors='replace'))
    return json.loads(re.sub(r',\s*([}\]])', r'\1', text))


def waybar_commands(folder):
    found = []
    for path in sorted(Path(folder).glob('*.jsonc')):
        try:
            data = read_jsonc(path)
        except ValueError:
            continue
        bars = data if isinstance(data, list) else [data]
        for bar in bars:
            for module in bar.values() if isinstance(bar, dict) else ():
                if not isinstance(module, dict):
                    continue
                for key in WAYBAR_KEYS:
                    value = module.get(key)
                    command = first_command(value) if isinstance(value, str) else None
                    if command:
                        found.append((*classify(command), 'waybar'))
    return found


def report(found):
    rows, seen = [], set()
    for kind, command, source in found:
        if (kind, command) in seen:
            continue
        seen.add((kind, command))
        if kind == 'path':
            if not (os.path.isfile(command) and os.access(command, os.X_OK)):
                rows.append(('missing', command, source))
        else:
            rows.append((kind, command, source))
    return rows


def main():
    config = Path(config_home())
    found = niri_commands(config / 'niri') + waybar_commands(config / 'waybar')
    for kind, command, source in report(found):
        print(f'{kind}\t{command}\t{source}')


if __name__ == '__main__':
    sys.exit(main())

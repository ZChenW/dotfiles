#!/usr/bin/env python3
"""Three-way state of managed files: base, live and repo.

base  what the last successful install or update installed, recorded per
      file in ${XDG_STATE_HOME:-~/.local/state}/dotfiles/applied.json;
live  the file in $HOME now;
repo  the rendered repository file (shared tree plus host overlay).

Update applies the repo only where live still equals base; a live change
the repo does not have is kept, and a file changed on both sides is a
conflict. Snapshot is the mirror image. Without applied.json nothing is
guessed: differences are listed and the caller decides.
"""
import argparse
from collections import namedtuple
from datetime import datetime, timezone
import fnmatch
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys

Row = namedtuple('Row', 'rel key status host')

_spec = importlib.util.spec_from_file_location('portability', Path(__file__).with_name('portability.py'))
portability = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(portability)


def digest_bytes(data):
    return hashlib.sha256(data).hexdigest()


def digest_text(text):
    return digest_bytes(text.encode('utf-8'))


def digest(path):
    try:
        return digest_bytes(path.read_bytes()) if path.is_file() else None
    except OSError:
        return None


def home_key(path):
    home = Path(os.environ['HOME']).resolve()
    path = Path(os.path.abspath(path))
    try:
        return path.relative_to(home).as_posix()
    except ValueError:
        return path.as_posix()


def state_path():
    state = os.environ.get('XDG_STATE_HOME') or os.path.join(os.environ['HOME'], '.local/state')
    return Path(state) / 'dotfiles/applied.json'


def load_base(path):
    """The recorded files, or None when nothing was ever recorded."""
    try:
        data = json.loads(Path(path).read_text())
    except FileNotFoundError:
        return None
    files = data.get('files')
    return dict(files) if isinstance(files, dict) else None


def excluded(rel, patterns):
    """rsync-like: /x anchors at the top, x/ matches directories, else any component."""
    parts = rel.split('/')
    for pattern in patterns:
        if pattern.startswith('/'):
            anchored = pattern[1:]
            if anchored.endswith('/'):
                if rel.startswith(anchored):
                    return True
            elif rel == anchored or rel.startswith(anchored + '/'):
                return True
        elif pattern.endswith('/'):
            if any(fnmatch.fnmatchcase(part, pattern[:-1]) for part in parts[:-1]):
                return True
        elif any(fnmatch.fnmatchcase(part, pattern) for part in parts):
            return True
    return False


def names(root, mode, patterns):
    if mode == 'file':
        return {''} if root.is_file() else set()
    if not root.is_dir():
        return set()
    found = set()
    for path in root.rglob('*'):
        if path.is_file():
            rel = path.relative_to(root).as_posix()
            if not excluded(rel, patterns):
                found.add(rel)
    return found


def scope_key(dest, mode):
    key = home_key(dest)
    return key, (key if mode == 'file' else key + '/')


def base_names(base, dest, mode, patterns):
    if not base:
        return set()
    key, prefix = scope_key(dest, mode)
    if mode == 'file':
        return {''} if key in base else set()
    return {k[len(prefix):] for k in base if k.startswith(prefix) and not excluded(k[len(prefix):], patterns)}


def _at(root, rel):
    return root / rel if rel else root


def _key(dest, rel):
    return home_key(_at(dest, rel))


def _host(relative, rel, dest):
    name = relative + '/' + rel if rel else relative
    return bool(relative) and portability.is_machine_file(name)


def plan(rendered, dest, mode, base, patterns, relative=''):
    """Update view of one mapping: what to do with each file."""
    rows = []
    every = names(rendered, mode, patterns) | names(dest, mode, patterns) | base_names(base, dest, mode, patterns)
    for rel in sorted(every):
        live, repo, key = digest(_at(dest, rel)), digest(_at(rendered, rel)), _key(dest, rel)
        if live == repo:
            status = 'in-sync'
        elif base is None or key not in base:
            if live is None:
                status = 'apply'
            elif repo is None:
                status = 'untracked'
            else:
                status = 'differs' if base is None else 'conflict'
        elif live == base[key]:
            status = 'apply'
        elif repo == base[key]:
            status = 'local'
        else:
            status = 'conflict'
        rows.append(Row(rel, key, status, _host(relative, rel, dest)))
    return rows


def record(records, rendered, dest, mode, base, patterns, relative=''):
    """After a sync, note what the mapping now holds for write_state."""
    base = base or {}
    key, _ = scope_key(dest, mode)
    lines = [f'S\t{key}\t{mode}']
    for rel in sorted(names(rendered, mode, patterns) | base_names(base, dest, mode, patterns)):
        live, repo, file_key = digest(_at(dest, rel)), digest(_at(rendered, rel)), _key(dest, rel)
        if repo is not None and live == repo:
            lines.append(f'R\t{file_key}\t{repo}')
        elif live != repo and file_key in base:
            # A kept local change (or an unforced conflict) keeps its old base.
            lines.append(f'K\t{file_key}')
    with open(records, 'a', encoding='utf-8') as stream:
        stream.write('\n'.join(lines) + '\n')


def write_state(path, records, base, commit, profile, host):
    files = dict(base or {})
    scopes, added, kept = [], {}, set()
    for line in Path(records).read_text().splitlines():
        kind, *fields = line.split('\t')
        if kind == 'S':
            scopes.append((fields[0], fields[1]))
        elif kind == 'R':
            added[fields[0]] = fields[1]
        elif kind == 'K':
            kept.add(fields[0])

    def in_scope(key):
        return any(key == scope if mode == 'file' else key.startswith(scope + '/') for scope, mode in scopes)

    for key in list(files):
        if in_scope(key) and key not in kept:
            del files[key]
    files.update(added)
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    data = {
        'version': 1,
        'commit': commit,
        'profile': profile,
        'host': host,
        'applied_at': datetime.now(timezone.utc).isoformat(timespec='seconds'),
        'files': dict(sorted(files.items())),
    }
    temporary = path.with_name(path.name + '.tmp')
    temporary.write_text(json.dumps(data, indent=1) + '\n')
    os.replace(temporary, path)


def snapshot_plan(rendered, dest, mode, base, patterns, relative='', commit_time=None):
    """Snapshot view of one mapping: capture live, or keep the repo's file."""
    rows = []
    every = names(rendered, mode, patterns) | names(dest, mode, patterns) | base_names(base, dest, mode, patterns)
    for rel in sorted(every):
        live_path = _at(dest, rel)
        live, repo, key = digest(live_path), digest(_at(rendered, rel)), _key(dest, rel)
        host = _host(relative, rel, dest)
        if host:
            status = 'host'
        elif live == repo:
            status = 'same'
        elif base is None:
            if repo is not None and live is None:
                status = 'refuse-delete'
            elif (repo is not None and commit_time is not None
                  and commit_time(rel) > live_path.stat().st_mtime):
                status = 'refuse-older'
            else:
                status = 'capture'
        else:
            previous = base.get(key)
            live_changed, repo_changed = live != previous, repo != previous
            if repo_changed and not live_changed:
                status = 'keep-repo'
            elif live_changed and not repo_changed:
                status = 'capture'
            elif live_changed:
                status = 'conflict'
            else:
                status = 'same'
        rows.append(Row(rel, key, status, host))
    return rows


def git_commit_time(repo_root, repo_path, mode):
    def commit_time(rel):
        path = repo_path if mode == 'file' else f'{repo_path}/{rel}'
        out = subprocess.run(['git', '-C', repo_root, 'log', '-1', '--format=%ct', '--', path],
                             capture_output=True, text=True).stdout.strip()
        return int(out) if out else 0
    return commit_time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('operation', choices=('plan', 'record', 'write', 'snapshot-plan', 'commit'))
    parser.add_argument('--rendered', type=Path)
    parser.add_argument('--dest', type=Path)
    parser.add_argument('--mode', choices=('dir', 'file'), default='dir')
    parser.add_argument('--relative', default='')
    parser.add_argument('--exclude', action='append', default=[])
    parser.add_argument('--state', type=Path, default=None)
    parser.add_argument('--records', type=Path)
    parser.add_argument('--commit', default='')
    parser.add_argument('--profile', default='')
    parser.add_argument('--host', default='')
    parser.add_argument('--repo-root', default='')
    parser.add_argument('--repo-path', default='')
    args = parser.parse_args()
    state = args.state or state_path()
    base = load_base(state)

    if args.operation == 'commit':
        # Exit status 1: no install record at all (the commit may be empty
        # when the repo was not a git checkout).
        try:
            print(json.loads(state.read_text()).get('commit', ''))
        except (FileNotFoundError, ValueError):
            return 1
        return 0
    if args.operation == 'write':
        write_state(state, args.records, base, args.commit, args.profile, args.host)
        return
    if args.operation == 'record':
        record(args.records, args.rendered, args.dest, args.mode, base, args.exclude, args.relative)
        return
    if args.operation == 'plan':
        rows = plan(args.rendered, args.dest, args.mode, base, args.exclude, args.relative)
    else:
        commit_time = (git_commit_time(args.repo_root, args.repo_path, args.mode)
                       if args.repo_root and args.repo_path else None)
        rows = snapshot_plan(args.rendered, args.dest, args.mode, base, args.exclude,
                             args.relative, commit_time)
    # "." stands for the mapping itself (a single file): an empty field would
    # vanish when bash splits on tabs, which count as whitespace for IFS.
    for row in rows:
        print(f'{row.status}\t{row.rel or "."}\t{row.key}\t{int(row.host)}')


if __name__ == '__main__':
    sys.exit(main())

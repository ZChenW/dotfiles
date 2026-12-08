#!/usr/bin/env python3
"""Three-way state of managed files: base (last install), live, repo."""
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('drift', ROOT / 'scripts/drift.py')
drift = importlib.util.module_from_spec(spec)
spec.loader.exec_module(drift)


class DriftTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.home = self.root / 'home'
        self.env = patch.dict(os.environ, HOME=str(self.home), XDG_STATE_HOME=str(self.root / 'state'))
        self.env.start()
        self.addCleanup(self.env.stop)
        self.repo = self.root / 'rendered/waybar'
        self.live = self.home / '.config/waybar'
        self.repo.mkdir(parents=True)
        self.live.mkdir(parents=True)

    def put(self, base, **files):
        for name, text in files.items():
            path = base / name.replace('__', '/')
            path.parent.mkdir(parents=True, exist_ok=True)
            if text is None:
                path.unlink(missing_ok=True)
            else:
                path.write_text(text)

    def base_of(self, **files):
        return {'.config/waybar/' + name.replace('__', '/'): drift.digest_text(text) for name, text in files.items()}

    def plan(self, base, excludes=()):
        rows = drift.plan(self.repo, self.live, 'dir', base, list(excludes), 'config/waybar')
        return {row.rel: row.status for row in rows}

    def test_update_three_way_rules(self):
        base = self.base_of(same='a', repo_new='a', local='a', both='a', gone_repo='a', gone_live='a')
        self.put(self.repo, same='a', repo_new='b', local='a', both='b', added='x', gone_live='a')
        self.put(self.live, same='a', repo_new='a', local='mine', both='mine', gone_repo='a', mine='m')
        self.assertEqual(self.plan(base), {
            'same': 'in-sync',
            'repo_new': 'apply',        # live == base: take the repo
            'local': 'local',           # live changed, repo did not: keep live
            'both': 'conflict',         # both changed
            'added': 'apply',           # new in the repo, absent live
            'gone_repo': 'apply',       # removed from the repo, unchanged live: delete
            'gone_live': 'local',       # deleted live, repo unchanged: keep it deleted
            'mine': 'untracked',        # never installed by the dotfiles: never delete
        })

    def test_without_a_base_nothing_is_guessed(self):
        self.put(self.repo, a='repo', b='same', c='new')
        self.put(self.live, a='live', b='same', d='mine')
        self.assertEqual(self.plan(None), {'a': 'differs', 'b': 'in-sync', 'c': 'apply', 'd': 'untracked'})

    def test_generated_and_backup_files_are_ignored(self):
        self.put(self.repo, colors_css='seed')
        self.put(self.live, colors_css='palette')
        (self.live / 'style.css.bak').write_text('old')
        (self.live / 'backups').mkdir()
        (self.live / 'backups/x').write_text('old')
        rows = self.plan({}, ['/colors_css', '*.bak', 'backups/'])
        self.assertEqual(rows, {})

    def test_host_fragments_are_labelled(self):
        self.put(self.repo, **{'config.jsonc': 'r', 'style.css': 'r'})
        self.put(self.live, **{'config.jsonc': 'r', 'style.css': 'r'})
        rows = drift.plan(self.repo, self.live, 'dir', {}, [], 'config/waybar')
        self.assertEqual({r.rel: r.host for r in rows}, {'config.jsonc': True, 'style.css': False})

    def test_records_keep_the_old_base_for_kept_local_changes(self):
        records = self.root / 'records'
        base = self.base_of(local='a', applied='a', removed='a')
        self.put(self.repo, local='a', applied='b')
        self.put(self.live, local='mine', applied='b')
        drift.record(records, self.repo, self.live, 'dir', base, [], 'config/waybar')
        state = self.root / 'state/dotfiles/applied.json'
        drift.write_state(state, records, base, 'abc123', 'personal', 'P16')
        data = json.loads(state.read_text())
        self.assertEqual(data['commit'], 'abc123')
        self.assertEqual(data['profile'], 'personal')
        self.assertEqual(data['host'], 'P16')
        files = data['files']
        self.assertEqual(files['.config/waybar/local'], drift.digest_text('a'))
        self.assertEqual(files['.config/waybar/applied'], drift.digest_text('b'))
        self.assertNotIn('.config/waybar/removed', files)

    def test_records_of_other_mappings_survive(self):
        records = self.root / 'records'
        base = {'.zshrc': drift.digest_text('z'), '.config/waybar/old': drift.digest_text('o')}
        self.put(self.repo, new='n')
        self.put(self.live, new='n')
        drift.record(records, self.repo, self.live, 'dir', base, [], 'config/waybar')
        state = self.root / 'state/dotfiles/applied.json'
        drift.write_state(state, records, base, 'c', 'standard', 'h')
        files = json.loads(state.read_text())['files']
        self.assertEqual(set(files), {'.zshrc', '.config/waybar/new'})

    def test_snapshot_three_way_rules(self):
        base = self.base_of(repo_newer='a', live_newer='a', both='a')
        self.put(self.repo, repo_newer='b', live_newer='a', both='b', repo_added_since='new')
        self.put(self.live, repo_newer='a', live_newer='c', both='c', fresh='f')
        rows = drift.snapshot_plan(self.repo, self.live, 'dir', base, [], 'config/waybar', None)
        self.assertEqual({r.rel: r.status for r in rows}, {
            'repo_newer': 'keep-repo',
            'live_newer': 'capture',
            'both': 'conflict',
            'repo_added_since': 'keep-repo',
            'fresh': 'capture',
        })

    def test_snapshot_without_base_refuses_deletes_and_older_overwrites(self):
        self.put(self.repo, kept='r', newer='r', older='r')
        self.put(self.live, newer='l', older='l')
        os.utime(self.live / 'newer', (2000, 2000))
        os.utime(self.live / 'older', (9000, 9000))
        commit_times = {'kept': 1000, 'newer': 5000, 'older': 5000}
        rows = drift.snapshot_plan(self.repo, self.live, 'dir', None, [], 'config/waybar',
                                   lambda rel: commit_times[rel])
        self.assertEqual({r.rel: r.status for r in rows}, {
            'kept': 'refuse-delete',
            'newer': 'refuse-older',
            'older': 'capture',
        })

    def test_cli_rows_of_a_single_file_keep_four_fields(self):
        # bash reads the rows with IFS=$'\t', which folds empty fields away.
        import subprocess
        import sys
        rendered = self.root / 'rendered/.zprofile'
        rendered.write_text('repo\n')
        live = self.home / '.zprofile'
        live.write_text('live\n')
        out = subprocess.run(
            [sys.executable, '-B', str(ROOT / 'scripts/drift.py'), 'plan',
             '--rendered', str(rendered), '--dest', str(live), '--mode', 'file',
             '--relative', 'home/.zprofile'],
            capture_output=True, text=True, check=True).stdout
        self.assertEqual(out, 'differs\t.\t.zprofile\t0\n')


if __name__ == '__main__':
    unittest.main()

"""No Herdr needed: stand-ins for both record what the layouts ask of them."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

FUNCTIONS = Path(__file__).resolve().parents[1] / 'functions'
FISH = shutil.which('fish')

# The terminal app: a new pane for each split, and a new tab with one pane
HERDR = r'''#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
log = open(os.environ['TEST_LOG'], 'a+')
log.seek(0)
number = len(log.readlines()) + 1
log.write(json.dumps(args) + '\n')
print(json.dumps({'result': {'pane': {'pane_id': f'p{number}'}, 'root_pane': {'pane_id': f'p{number}'},
                             'tab': {'tab_id': f't{number}'}, 'workspace': {'workspace_id': f'w{number}'}}}))
'''

# The desktop app: spaces with tabs with panes, in one file. Splits make halves.
DESKTOP = r'''#!/usr/bin/env python3
import json, os, sys
name, args = os.path.basename(sys.argv[0]), sys.argv[1:]
path = os.environ['TEST_LOG'] + '.state'
state = json.load(open(path)) if os.path.exists(path) else {
    'spaces': [{'id': 's1', 'name': 'one', 'machine': None,
                'tabs': [{'id': 'b1', 'terminals': [{'terminal': 't1', 'pane': 'p1'}]}]}],
    'sizes': {'t1': [160, 48]}}
answer = {'ok': True}

def add(tab, size):
    number = len(state['sizes']) + 1
    tab['terminals'].append({'terminal': f't{number}', 'pane': f'p{number}'})
    state['sizes'][f't{number}'] = size
    return tab['terminals'][-1]

if name == 'hc' and args[0] == 'get':
    cols, rows = state['sizes'][args[1]]
    answer = {'cols': cols, 'rows': rows, 'pid': 1, 'cwd': '/start', 'foreground': {'cwd': '/now'}}
elif args[0] == 'ls':
    answer = state
elif args[0] == 'status':
    answer = {'font_size': 10.0, 'zoom': 2.0}
else:
    with open(os.environ['TEST_LOG'], 'a') as log:
        log.write(json.dumps([name, *args]) + '\n')
    options = dict(zip(args[2::2], args[3::2]))
    if args[:2] == ['do', 'tab.new']:
        space = next(s for s in state['spaces'] if s['id'] == options['--space'])
        space['tabs'].append({'id': f"b{len(state['sizes']) + 1}", 'terminals': []})
        answer = add(space['tabs'][-1], [160, 48])
    elif args[:2] == ['do', 'pane.split']:
        for tab in [t for s in state['spaces'] for t in s['tabs']]:
            for pane in list(tab['terminals']):
                if pane['pane'] == options['--pane']:
                    size = state['sizes'][pane['terminal']]
                    size[options['--direction'] == 'down'] //= 2
                    answer = add(tab, list(size))
json.dump(state, open(path, 'w'))
print(json.dumps(answer))
'''


class HerdrTests(unittest.TestCase):
    def run_fish(self, command, desktop, inside=True, folder='project'):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            (root / 'bin').mkdir()
            here = root / folder
            for name in ('api', 'web app'):
                (here / name).mkdir(parents=True)
            for name in ('herdr-app', 'hc', 'herdr-core') if desktop else ('herdr',):
                file = root / 'bin' / name
                file.write_text(DESKTOP if desktop else HERDR)
                file.chmod(0o755)
            for tool in ('jq', 'python3', 'seq', 'sleep', 'env', 'basename', 'head'):
                (root / 'bin' / tool).symlink_to(shutil.which(tool))
            env = {'PATH': str(root / 'bin'), 'HOME': str(root), 'EDITOR': 'vi', 'TEST_LOG': str(root / 'log')}
            if inside and desktop:
                env.update(HC_TERMINAL_ID='t1')
            elif inside:
                env.update(HERDR_PANE_ID='p0', HERDR_TAB_ID='t0', HERDR_WORKSPACE_ID='w0')
            result = subprocess.run([FISH, '--no-config', '-c',
                'set -p fish_function_path $argv[1]; eval $argv[2]', str(FUNCTIONS), command],
                env=env, cwd=here, capture_output=True, text=True)
            self.assertEqual(result.stderr, '')
            log = root / 'log'
            calls = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
            return result, [[part.replace(str(here), 'HERE') for part in call] for call in calls]

    def test_hdl_in_the_terminal_app(self):
        _, calls = self.run_fish('hdl cx "cy resume"', desktop=False)
        self.assertEqual(calls, [
            ['tab', 'rename', 't0', 'project'],
            ['pane', 'split', 'p0', '--direction', 'down', '--ratio', '0.85', '--cwd', 'HERE', '--no-focus'],
            ['pane', 'split', 'p0', '--direction', 'right', '--ratio', '0.7', '--cwd', 'HERE', '--no-focus'],
            ['pane', 'split', 'p3', '--direction', 'down', '--ratio', '0.5', '--cwd', 'HERE', '--no-focus'],
            ['pane', 'run', 'p4', 'cy resume'],
            ['pane', 'run', 'p3', 'cx'],
            ['pane', 'run', 'p0', 'vi .'],
        ])

    def test_hdl_in_the_desktop_app(self):
        _, calls = self.run_fish('hdl cx', desktop=True)
        splits = [call for call in calls if call[2:3] and call[2] == 'pane.split']
        self.assertEqual([call[3:7] for call in splits],
                         [['--direction', 'down', '--pane', 'p1'], ['--direction', 'right', '--pane', 'p1']])
        for call in splits:
            self.assertEqual(json.loads(call[8])[1:], ['-C', 'builtin cd HERE'])
        # 85% of 48 rows and 70% of 160 columns, from halves, at 26 and 11.4 pixels a cell
        self.assertEqual([call[3:] for call in calls if call[2] == 'pane.resize'], [
            ['--direction', 'down', '--pane', 'p1', '--px', '437'],
            ['--direction', 'right', '--pane', 'p1', '--px', '365'],
        ])
        self.assertEqual(calls[0], ['herdr-app', 'do', 'tab.rename', '--id', 'b1', '--name', 'project'])
        self.assertEqual(calls[-3:], [
            ['hc', 'send', 't3', 'cx'],
            ['hc', 'send', 't1', 'vi .'],
            ['herdr-app', 'do', 'pane.focus', '--pane', 'p1'],
        ])

    def test_a_smaller_share_moves_the_border_of_the_new_pane(self):
        _, calls = self.run_fish('__omafish_herdr split p1/t1 right 0.25 /tmp', desktop=True)
        self.assertEqual(calls[-1][2:], ['pane.resize', '--direction', 'left', '--pane', 'p2', '--px', '456'])

    def test_hdlm_builds_the_other_tabs_and_ends_in_the_first(self):
        for desktop in (False, True):
            with self.subTest(desktop=desktop):
                _, calls = self.run_fish('hdlm cx', desktop)
                self.assertEqual(calls[-1][-1], 'cd HERE/api; and hdl cx')
                new_tabs = [call for call in calls if 'tab.new' in call or call[:2] == ['tab', 'create']]
                self.assertEqual(len(new_tabs), 1)
                self.assertIn('HERE/web app', new_tabs[0])

    def test_every_layout_says_so_outside_of_herdr(self):
        for desktop in (False, True):
            for command in ('hdl cx', 'hdlm cx', 'hds', 'hsl 2 cx'):
                with self.subTest(command=command, desktop=desktop):
                    result, calls = self.run_fish(command, desktop, inside=False)
                    self.assertEqual(result.returncode, 1)
                    self.assertIn('You must start herdr', result.stdout)
                    self.assertEqual(calls, [])

    def test_tmux_layouts_run_the_herdr_ones_inside_of_either(self):
        for desktop in (False, True):
            with self.subTest(desktop=desktop):
                self.assertEqual(self.run_fish('tds', desktop)[1], self.run_fish('hds', desktop)[1])

    def test_profiles_save_the_folder_a_pane_is_in_now(self):
        result, _ = self.run_fish('__omafish_herdr panes s1', desktop=True)
        self.assertEqual(result.stdout, 'b1\t1\t/now\n')

    def test_h_opens_the_herdr_that_is_installed(self):
        self.assertEqual(self.run_fish('h status', desktop=False)[1], [['status']])
        self.assertEqual(self.run_fish('h send t1 hi', desktop=True)[1], [['hc', 'send', 't1', 'hi']])


if __name__ == '__main__':
    unittest.main()

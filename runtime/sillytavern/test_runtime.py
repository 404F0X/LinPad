import copy
import importlib.util
import io
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

from openstep_parser import OpenStepDecoder

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
spec = importlib.util.spec_from_file_location('runtime_project', HERE / 'make-project.py')
project_tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(project_tool)


class ProjectTests(unittest.TestCase):
    def setUp(self):
        with (ROOT / 'iSH.xcodeproj/project.pbxproj').open() as stream:
            self.source = OpenStepDecoder.ParseFromFile(stream)

    def test_runtime_target_has_no_swift_or_desktop_package(self):
        before = copy.deepcopy(self.source)
        project, key = project_tool.derive(self.source)
        self.assertEqual(self.source, before)
        objects = project['objects']
        target = objects[key]
        self.assertEqual(target['packageProductDependencies'], [])
        self.assertEqual(objects[project['rootObject']]['packageReferences'], [])
        compiled = []
        for phase_id in target['buildPhases']:
            phase = objects[phase_id]
            if phase['isa'] == 'PBXSourcesBuildPhase':
                compiled += [objects[objects[k]['fileRef']]['path'] for k in phase['files']]
            self.assertNotEqual(phase.get('name'), 'Bundle Repair Kit')
            self.assertFalse(phase['isa'] == 'PBXCopyFilesBuildPhase' and str(phase.get('dstSubfolderSpec')) == '13')
        self.assertIn('app/SillyTavernViewController.m', compiled)
        self.assertFalse(any(name.endswith('.swift') for name in compiled))

    def test_serialized_project_round_trips(self):
        project, _ = project_tool.derive(self.source)
        encoded = project_tool.openstep(project)
        self.assertEqual(OpenStepDecoder.ParseFromFile(io.StringIO(encoded)), project)

    def test_generated_host_is_single_scene_without_terminal_storyboard(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / 'app').mkdir()
            shutil.copy2(ROOT / 'app/Info.plist', root / 'app/Info.plist')
            previous = project_tool.ROOT
            try:
                project_tool.ROOT = root
                project_tool.write_project(self.source)
            finally:
                project_tool.ROOT = previous
            with (root / 'runtime/sillytavern/out/Info.plist').open('rb') as stream:
                info = plistlib.load(stream)
            scene = info['UIApplicationSceneManifest']
            self.assertFalse(scene['UIApplicationSupportsMultipleScenes'])
            for configurations in scene['UISceneConfigurations'].values():
                self.assertTrue(all('UISceneStoryboardFile' not in item for item in configurations))
            self.assertTrue((root / 'SillyTavernRuntime.xcodeproj/xcshareddata/xcschemes/SillyTavernRuntime.xcscheme').is_file())


class LauncherTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='st-runtime-test-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.install = self.root / 'existing install'
        self.state = self.root / 'state'
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.env = dict(os.environ, LINPAD_ST_DIR=str(self.install), LINPAD_ST_STATE=str(self.state),
                        LINPAD_ST_BIN_PATH=str(self.bin) + ':' + os.environ['PATH'],
                        ST_TEST_CALLS=str(self.root / 'calls'), ST_TEST_EXIT='0')
        self.stub('node', 'if [ "$1" = -e ]; then exit 0; fi\nprintf "node:%s\\n" "$*" >> "$ST_TEST_CALLS"\nexit "$ST_TEST_EXIT"\n')
        self.stub('npm', 'echo npm >> "$ST_TEST_CALLS"\nmkdir -p node_modules\nexit "${ST_TEST_NPM_EXIT:-0}"\n')

    def stub(self, name, code):
        path = self.bin / name
        path.write_text('#!/bin/sh\n' + code)
        path.chmod(0o755)

    def existing(self):
        self.install.mkdir()
        (self.install / 'server.js').write_text('// test server\n')
        (self.install / 'package-lock.json').write_text('{}\n')
        (self.install / 'chats.json').write_text('keep my data\n')

    def run_launcher(self):
        return subprocess.run(['sh', str(HERE / 'linpad-sillytavern')], env=self.env, capture_output=True, text=True,
                              errors='replace')

    def test_relaunch_skips_install_and_preserves_user_data(self):
        self.existing()
        self.assertEqual(self.run_launcher().returncode, 0)
        self.env['ST_TEST_EXIT'] = '23'
        self.assertEqual(self.run_launcher().returncode, 23)
        calls = (self.root / 'calls').read_text().splitlines()
        self.assertEqual(calls.count('npm'), 1)
        self.assertEqual(calls[-1], 'node:server.js --listen false --autorun false --port 8000')
        self.assertEqual((self.install / 'chats.json').read_text(), 'keep my data\n')

    def test_failed_dependency_install_never_starts_server(self):
        self.existing()
        self.env['ST_TEST_NPM_EXIT'] = '17'
        self.assertEqual(self.run_launcher().returncode, 17)
        self.assertFalse((self.state / 'dependencies.sha256').exists())
        self.assertNotIn('node:', (self.root / 'calls').read_text())

    def test_existing_non_installation_is_preserved(self):
        self.install.mkdir()
        note = self.install / 'important.txt'
        note.write_text('keep\n')
        self.assertNotEqual(self.run_launcher().returncode, 0)
        self.assertEqual(note.read_text(), 'keep\n')

    def test_first_install_fetches_fixed_revision(self):
        remote = self.root / 'remote'
        remote.mkdir()
        for args in [['init', '-q'], ['config', 'user.name', 'Runtime test'],
                     ['config', 'user.email', 'runtime-test@localhost']]:
            subprocess.run(['git', '-C', str(remote), *args], check=True, capture_output=True)
        (remote / 'server.js').write_text('// pinned test revision\n')
        (remote / 'package-lock.json').write_text('{}\n')
        subprocess.run(['git', '-C', str(remote), 'add', '.'], check=True)
        subprocess.run(['git', '-C', str(remote), 'commit', '-qm', 'Test source'], check=True)
        revision = subprocess.check_output(['git', '-C', str(remote), 'rev-parse', 'HEAD'], text=True).strip()
        self.env.update(LINPAD_ST_REPOSITORY=str(remote), LINPAD_ST_REVISION=revision)
        result = self.run_launcher()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(subprocess.check_output(['git', '-C', str(self.install), 'rev-parse', 'HEAD'], text=True).strip(), revision)


    def make_repo(self, name, files):
        repo = self.root / name
        repo.mkdir()
        for args in [['init', '-q', '-b', 'main'], ['config', 'user.name', 'Runtime test'],
                     ['config', 'user.email', 'runtime-test@localhost']]:
            subprocess.run(['git', '-C', str(repo), *args], check=True, capture_output=True)
        for path, text in files.items():
            (repo / path).write_text(text)
        subprocess.run(['git', '-C', str(repo), 'add', '.'], check=True)
        subprocess.run(['git', '-C', str(repo), 'commit', '-qm', 'Test source'], check=True)
        return repo, subprocess.check_output(['git', '-C', str(repo), 'rev-parse', 'HEAD'], text=True).strip()

    def test_bundled_extensions_are_seeded_once(self):
        self.existing()
        remote, pinned = self.make_repo('extension', {'manifest.json': '{"display_name": "pinned"}\n'})
        (remote / 'manifest.json').write_text('{"display_name": "newer"}\n')
        subprocess.run(['git', '-C', str(remote), 'commit', '-qam', 'Newer'], check=True)
        listing = self.root / 'extensions.txt'
        listing.write_text('# comment\n\nhelper main %s %s\nbroken main %s %s\n'
                           % (pinned, remote.as_uri(), pinned, (self.root / 'missing').as_uri()))
        self.env['LINPAD_ST_EXTENSIONS'] = str(listing)
        third_party = self.install / 'public/scripts/extensions/third-party'

        result = self.run_launcher()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('pinned', (third_party / 'helper/manifest.json').read_text())
        self.assertEqual(subprocess.check_output(['git', '-C', str(third_party / 'helper'), 'branch', '--show-current'],
                                                 text=True).strip(), 'main')
        self.assertFalse((third_party / 'broken').exists())
        self.assertEqual((self.state / 'extensions.seeded').read_text(), 'helper\n')

        shutil.rmtree(third_party / 'helper')  # removed by the user: stays removed
        self.assertEqual(self.run_launcher().returncode, 0)
        self.assertFalse((third_party / 'helper').exists())

    def test_prepare_only_fails_on_missing_extension_and_skips_server(self):
        self.existing()
        listing = self.root / 'extensions.txt'
        listing.write_text('broken main 0000000000000000000000000000000000000000 %s\n'
                           % (self.root / 'missing').as_uri())
        self.env.update(LINPAD_ST_EXTENSIONS=str(listing), LINPAD_ST_PREPARE_ONLY='1')
        self.assertNotEqual(self.run_launcher().returncode, 0)
        self.assertNotIn('node:', (self.root / 'calls').read_text())


if __name__ == '__main__':
    unittest.main()

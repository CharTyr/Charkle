#!/usr/bin/env python3
import copy
import hashlib
from pathlib import Path
import runpy
import tempfile
import unittest

verify = runpy.run_path(str(Path(__file__).with_name('verify-release-update.py')))['verify']


class ReleaseUpdateTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.file = Path(tmp.name) / 'Charkle_1.2.3_x64-setup.exe'
        self.file.write_bytes(b'installer')
        dmg = dict(name='Charkle-1.2.3-arm64.dmg', state='uploaded', size=4,
                   id='mac', updatedAt='t0', digest='sha256:abcd', downloadCount=3)
        self.before = dict(tagName='v1.2.3', body='Intro\r\n## macOS（v1.2.3）\r\nMac notes\r\n## Windows\r\nPending\r\n## Android\r\nDroid\r\n', assets=[dmg])
        self.after = copy.deepcopy(self.before)
        self.after['assets'][0]['downloadCount'] += 1
        self.after['body'] = self.before['body'].replace('Pending', 'Ready')
        self.after['assets'].append(dict(name=self.file.name, state='uploaded', size=9,
                                        digest='sha256:' + hashlib.sha256(b'installer').hexdigest()))

    def check(self):
        verify(self.before, self.after, 'Windows', self.file)

    def test_append_and_replace(self):
        self.check()
        self.before['assets'].append(dict(name=self.file.name, size=1))
        self.check()

    def test_macos_replacement_preserves_windows_notes_and_installer(self):
        mac_file = self.file.with_name('Charkle-1.2.3-arm64.dmg')
        mac_file.write_bytes(b'dmg')
        self.after['body'] = self.before['body'].replace('Mac notes', 'New DMG')
        windows_asset = dict(self.after['assets'][-1], id='win', updatedAt='t0')
        self.before['assets'].append(windows_asset)
        self.after['assets'][-1] = windows_asset
        self.after['assets'][0].update(size=3, digest='sha256:' + hashlib.sha256(b'dmg').hexdigest())
        verify(self.before, self.after, 'macOS', mac_file)
        self.after['assets'][-1] = dict(windows_asset, id='replaced')
        with self.assertRaises(ValueError):
            verify(self.before, self.after, 'macOS', mac_file)

    def test_fenced_sample_heading_is_not_a_platform_section(self):
        example = '~~~md\n## Windows\n~~~\n'
        self.before['body'] = example + self.before['body']
        self.after['body'] = example + self.after['body']
        self.check()

    def test_foreign_release_changes(self):
        for original, replacement in [('Mac notes', 'Draft'), ('Droid', 'Modified'), ('Pending', '## Windows')]:
            with self.subTest(original=original):
                self.after['body'] = self.before['body'].replace(original, replacement)
                with self.assertRaises(ValueError):
                    self.check()
        self.after['body'] = self.before['body']
        self.after['assets'].pop(0)
        with self.assertRaises(ValueError):
            self.check()

    def test_wrong_version_state_size_or_digest(self):
        for field, wrong in [('state', 'new'), ('size', 8), ('digest', 'sha256:wrong')]:
            with self.subTest(field=field):
                asset = self.after['assets'][-1]
                original, asset[field] = asset[field], wrong
                with self.assertRaises(ValueError):
                    self.check()
                asset[field] = original
        self.after['tagName'] = 'v1.2.4'
        with self.assertRaises(ValueError):
            self.check()


if __name__ == '__main__':
    unittest.main()

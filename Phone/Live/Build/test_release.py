"""Offline release regression tests. No device access, signing, app assessment or uploads."""
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
from zipfile import ZipFile
import contextlib
import io
import plistlib
import unittest

import release as r


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory(prefix="Mobile Dive's release ")
        self.addCleanup(tmp.cleanup)
        self.stage = Path(tmp.name)
        self.mac = self.stage / 'Mobile Dive.app'
        self.phone = self.stage / 'SkydiveLive.app'
        self.driver = self.mac / r.HAL
        self.target = self.stage / 'final.zip'
        self.calls = []
        self.team = '0123456789'
        self.ios_debug = False
        self.bad_slice = None
        self.ticket = True
        self.recheck_failure = False
        self.symbol = b'0000000100000560 T _SkydiveMicrophoneCreate\n'
        self.factory = r.read(r.ROOT / 'Phone/Live/Audio/Driver/Info.plist')
        m = r.read(r.ROOT / 'Phone/Live/Build/Info.plist')
        i = dict(m, CFBundleIdentifier=r.APP, CFBundleExecutable='SkydiveLive',
                 MinimumOSVersion='27.0', CFBundleSupportedPlatforms=['iPhoneOS'],
                 UIBackgroundModes=['audio', 'screen-capture'], UIUserInterfaceStyle='Dark',
                 NSMicrophoneUsageDescription='Test', NSCameraUsageDescription='Test',
                 ITSAppUsesNonExemptEncryption=False)
        self.write(self.mac / 'Contents/Info.plist', plistlib.dumps(m))
        sdk = self.mac / r.SPARKLE
        self.write(sdk / 'Versions/B/Sparkle')
        self.write(sdk / 'Versions/B/Resources/Info.plist', plistlib.dumps(dict(
            CFBundleIdentifier='org.sparkle-project.Sparkle', CFBundleShortVersionString='2.11.0')))
        (sdk / 'Versions/Current').symlink_to('B')
        (sdk / 'Sparkle').symlink_to('Versions/Current/Sparkle')
        (sdk / 'Resources').symlink_to('Versions/Current/Resources')
        self.write(self.phone / 'Info.plist', plistlib.dumps(i))
        self.write(self.driver / 'Contents/Info.plist', plistlib.dumps(self.factory))
        self.write(self.phone / 'PrivacyInfo.xcprivacy',
                   (r.ROOT / 'Phone/Live/iOS/App/PrivacyInfo.xcprivacy').read_bytes())
        self.write(self.phone / 'Assets.car')
        self.write(self.phone / 'default.metallib', b'MTLB')
        self.write(self.phone / 'VoiceGlowKit-LICENSE.txt',
                   (r.ROOT / 'Phone/Live/iOS/App/VoiceGlowKit-LICENSE.txt').read_bytes())
        self.write(self.mac / 'Contents/Resources/Orb.png', (r.ROOT / 'Phone/Live/Design/Orb.png').read_bytes())
        self.write(self.mac / 'Contents/Resources/AppIcon.icns', b'icns')
        for name, source in r.NOTICES.items():
            self.write(self.mac / 'Contents/Resources' / name, (r.ROOT / source).read_bytes())
        for binary in (self.mac / r.MAC_BIN, self.phone / 'SkydiveLive', self.driver / r.HAL_BIN):
            self.write(binary)
            binary.chmod(0o755)
        for root in (self.mac / 'Contents', self.phone, self.driver / 'Contents'):
            self.write(root / '_CodeSignature/CodeResources')
        tool = patch.object(r, 'run', side_effect=self.simulate)
        self.addCleanup(tool.stop)
        self.real = r.run
        tool.start()
        output = contextlib.redirect_stdout(io.StringIO())
        self.addCleanup(output.__exit__, None, None, None)
        output.__enter__()

    @staticmethod
    def write(path, data=b'fixture'):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def simulate(self, executable, *args, diagnostic=False):
        self.calls.append((executable, args))
        if executable == '/usr/bin/ditto':
            return self.real(executable, *args)  # real archive round trip on synthetic data
        if executable == '/usr/bin/lipo':
            return b'x86_64 arm64' if args[-1].name == r.HAL_BIN.name else b'arm64'
        if executable == '/usr/bin/nm':
            return self.symbol
        if executable == '/usr/bin/xcrun':
            self.assertEqual(args[:2], ('stapler', 'validate'))
            r.check(self.ticket, 'Missing ticket')
            return b''
        if executable == '/usr/sbin/spctl':
            r.check(not (self.recheck_failure and args[-1] != self.mac), 'Extracted copy failed')
            return b''
        self.assertEqual(executable, '/usr/bin/codesign')
        self.assertIn(args[0], ['-d', '--verify'])
        if args[0] == '--verify':
            return b''
        ios = args[-1] == self.phone
        if '--entitlements' in args:
            return plistlib.dumps({'get-task-allow': self.ios_debug,
                                   'application-identifier': self.team + '.' + r.APP,
                                   'com.apple.developer.team-identifier': self.team,
                                   'beta-reports-active': True}) if ios else b''
        self.assertTrue(diagnostic)
        team = self.team
        flags = 'CodeDirectory v=20500 flags=0x10000(runtime)'
        stamp = 'Timestamp=some date'
        if 'x86_64' in args:
            if self.bad_slice == 'team':
                team = 'DEVELOP123'
            elif self.bad_slice == 'runtime':
                flags = 'CodeDirectory v=20500 flags=0x0(none)'
            elif self.bad_slice == 'timestamp':
                stamp = 'Signed Time=some date'
        issuer = 'Apple Distribution' if ios else 'Developer ID Application'
        return f'{flags}\nAuthority={issuer}: Mock\nTeamIdentifier={team}\n{stamp}\n'

    def test_modes(self):
        r.validate(self.mac, self.phone, 'development')
        r.validate(self.mac, self.phone, 'candidate')
        self.assertFalse(any(x in ('/usr/bin/xcrun', '/usr/sbin/spctl') for x, _ in self.calls))
        reqs = [s for _, args in self.calls for s in args if str(s).startswith('-R=')]
        self.assertEqual(len(reqs), 4)
        self.assertTrue(all('anchor apple generic' in x for x in reqs))
        self.assertTrue(any(r.DRIVER in x and '1.2.840.113635.100.6.1.13' in x for x in reqs))

    def test_update_guard(self):
        p = self.mac / 'Contents/Info.plist'
        info = r.read(p)
        info['SURequireSignedFeed'] = False
        p.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(ValueError, 'update settings'):
            r.validate(self.mac, self.phone, 'candidate')
        (self.mac / r.SPARKLE / 'Headers').symlink_to(self.stage)
        with self.assertRaisesRegex(ValueError, 'Sparkle symlink'):
            r.inventory(self.mac)

    def test_glow_attribution(self):
        self.write(self.phone / 'VoiceGlowKit-LICENSE.txt', b'incomplete')
        with self.assertRaisesRegex(ValueError, 'VoiceGlowKit notice'):
            r.validate(self.mac, self.phone, 'development')

    def test_orb_assets(self):
        shader = self.phone / 'default.metallib'
        shader.unlink()
        with self.assertRaisesRegex(ValueError, 'shader library'):
            r.validate(self.mac, self.phone, 'development')
        self.write(shader, b'MTLB')
        self.write(self.mac / 'Contents/Resources/Orb.png', b'stale')
        with self.assertRaisesRegex(ValueError, 'dashboard artwork'):
            r.validate(self.mac, self.phone, 'development')

    def test_non_native_driver_slice(self):
        for reason in ('team', 'runtime', 'timestamp'):
            self.bad_slice = reason
            with self.subTest(reason=reason), self.assertRaisesRegex(ValueError, 'x86_64'):
                r.validate(self.mac, self.phone, 'public')

    def test_debug_export(self):
        self.ios_debug = True
        with self.assertRaisesRegex(ValueError, 'Debug entitlement'):
            r.validate(self.mac, self.phone, 'public')

    def test_device_marker(self):
        p = self.mac / 'Contents/Info.plist'
        self.write(p, plistlib.dumps(dict(r.read(p), LiveDevelopmentTarget='redacted')))
        r.validate(self.mac, self.phone, 'development')
        with self.assertRaisesRegex(ValueError, 'LIVE_TARGET'):
            r.validate(self.mac, self.phone, 'candidate')

    def test_stale_contents_and_links(self):
        for p in [self.phone / 'LiVe.JSON', self.mac / 'Contents/Resources/notes.txt',
                  self.driver / 'Contents/Resources/uninstalled.dat']:
            self.write(p)
            with self.subTest(file=p.name), self.assertRaises(ValueError):
                r.validate(self.mac, self.phone, 'development')
            p.unlink()
        (self.driver / 'unsafe').symlink_to(self.stage)
        with self.assertRaisesRegex(ValueError, 'Unexpected link'):
            r.validate(self.mac, self.phone, 'development')

    def test_driver_symbol(self):
        self.symbol = b'0000000100000560 T _UnrelatedFactory'
        with self.assertRaisesRegex(ValueError, 'factory'):
            r.validate(self.mac, self.phone, 'candidate')

    def test_ticket_and_archive(self):
        self.ticket = False
        with self.assertRaisesRegex(ValueError, 'Missing ticket'):
            r.validate(self.mac, self.phone, 'public')
        self.ticket = True
        self.recheck_failure = True
        with self.assertRaisesRegex(ValueError, 'Extracted copy failed'):
            r.package(self.mac, self.phone, self.target)
        self.assertFalse(self.target.exists())
        self.recheck_failure = False
        r.package(self.mac, self.phone, self.target)
        with ZipFile(self.target) as z:
            self.assertIn('Mobile Dive.app/' + str(r.MAC_BIN), z.namelist())
            self.assertTrue(all(path.startswith('Mobile Dive.app/') for path in z.namelist()))
        with self.assertRaisesRegex(ValueError, 'unused'):
            r.package(self.mac, self.phone, self.target)


if __name__ == '__main__':
    unittest.main()

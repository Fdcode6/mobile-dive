"""Mobile Dive release gate. No signing, notarization submissions or installs."""
from pathlib import Path
from tempfile import TemporaryDirectory
import hashlib
import os
import plistlib
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
APP = 'io.github.pallavag.skydive.live'
DRIVER = 'io.github.pallavag.skydive-live.microphone'
HAL = Path('Contents/PlugIns/SkydiveMicrophone.driver')
MAC_BIN = Path('Contents/MacOS/skydive-mac-cli')
HAL_BIN = Path('Contents/MacOS/SkydiveMicrophone')
# The privileged installer reconstructs exactly these three files.
HAL_FILES = {'Contents/Info.plist', str(HAL_BIN), 'Contents/_CodeSignature/CodeResources'}
SPARKLE = Path('Contents/Frameworks/Sparkle.framework')
NOTICES = {
    'Sparkle-LICENSE.txt': 'Phone/Live/Build/Sparkle-LICENSE.txt',
    'LICENSE': 'LICENSE',
    'THIRD-PARTY-LICENSES.txt': 'Phone/Vendor/RoamRun/THIRD-PARTY-LICENSES.txt',
    'iphone-control.txt': 'Phone/Vendor/iphone-control/LICENSE',
    'RoamRun.txt': 'Phone/Vendor/RoamRun/LICENSE',
    'en.lproj/InfoPlist.strings': 'Phone/Live/Build/InfoPlist.strings',
}


def check(ok, reason):
    if not ok:
        raise ValueError(reason)


def read(path):
    return plistlib.loads(path.read_bytes())


def run(*args, diagnostic=False):
    process = subprocess.run(args, capture_output=True)
    if process.returncode:
        reason = process.stderr.decode(errors='replace').strip() or process.stdout.decode(errors='replace').strip()
        raise ValueError(f'{args[0]} failed for {args[-1]}: {reason}')
    if diagnostic:
        return process.stderr.decode(errors='replace')
    return process.stdout


def inventory(root):
    check(root.is_dir() and not root.is_symlink(), f'Expected a real app directory at {root}')
    files = set()
    for path in root.rglob('*'):
        name = path.name.lower()
        if path.is_symlink() and root / SPARKLE in path.parents:
            leaf = str(path.relative_to(root / SPARKLE))
            links = {x: 'Versions/Current/' + x for x in
                     ('Autoupdate', 'Headers', 'Modules', 'PrivateHeaders', 'Resources', 'Sparkle', 'Updater.app', 'XPCServices')}
            links['Versions/Current'] = 'B'
            check(links.get(leaf) == os.readlink(path) and path.exists() and
                  (root / SPARKLE).resolve() in path.resolve().parents, 'Invalid Sparkle symlink')
            continue
        check(not path.is_symlink() and (path.is_file() or path.is_dir()),
              f'Unexpected link or special file in {root.name}: {name}')
        check(name not in {'live.json', 'live.log', 'live-status.json', '.env', '.git'} and
              not name.startswith('.env.') and path.suffix.lower() not in
              {'.p12', '.p8', '.key', '.pem', '.mobileconfig', '.keychain-db', '.log'},
              f'Unexpected private file in {root.name}: {name}')
        if path.is_file():
            files.add(str(path.relative_to(root)))
    return files


def metadata(mac, phone, release):
    mac_files = inventory(mac)
    inventory(phone)
    driver = mac / HAL
    check(inventory(driver) == HAL_FILES, 'Driver differs from the three-file microphone installer payload')
    resources = mac / 'Contents/Resources'
    for name, source in NOTICES.items():
        check((resources / name).read_bytes() == (ROOT / source).read_bytes(), f'Missing or outdated {name}')
    allowed = {'Contents/Info.plist', str(MAC_BIN), 'Contents/_CodeSignature/CodeResources',
               'Contents/CodeResources', 'Contents/Resources/AppIcon.icns', 'Contents/Resources/Orb.png'}
    allowed.update('Contents/Resources/' + name for name in NOTICES)
    framework = mac / SPARKLE
    fwinfo = read(framework / 'Resources/Info.plist')
    check(fwinfo.get('CFBundleIdentifier') == 'org.sparkle-project.Sparkle' and
          fwinfo.get('CFBundleShortVersionString') == '2.11.0' and
          (framework / 'Sparkle').is_file(), 'Missing or unexpected Sparkle framework')
    allowed.update(f for f in mac_files if f.startswith(str(SPARKLE) + '/Versions/B/'))
    allowed.update(str(HAL / name) for name in HAL_FILES)
    check(not mac_files - allowed, f'Unexpected Mac payload: {sorted(mac_files - allowed)}')
    check((resources / 'AppIcon.icns').read_bytes()[:4] == b'icns', 'Missing Mac icon')
    check((resources / 'Orb.png').read_bytes() == (ROOT / 'Phone/Live/Design/Orb.png').read_bytes(),
          'Missing or outdated Mac dashboard artwork')
    check((phone / 'Assets.car').stat().st_size > 0, 'Missing iPhone asset catalog')
    glow_license = 'VoiceGlowKit-LICENSE.txt'
    check((phone / glow_license).read_bytes() == (ROOT / 'Phone/Live/iOS/App' / glow_license).read_bytes(),
          'Missing or changed VoiceGlowKit notice')
    shaders = phone / 'default.metallib'
    check(shaders.is_file() and shaders.read_bytes()[:4] == b'MTLB', 'Missing iPhone orb shader library')

    m = read(mac / 'Contents/Info.plist')
    d = read(driver / 'Contents/Info.plist')
    i = read(phone / 'Info.plist')
    for info, name, identifier, executable, kind in [
        (m, 'Mac app', APP+'.mac', MAC_BIN.name, 'APPL'),
        (d, 'HAL driver', DRIVER, HAL_BIN.name, 'BNDL'),
        (i, 'iPhone app', APP, 'SkydiveLive', 'APPL'),
    ]:
        if release or info is not i:
            check(info.get('CFBundleIdentifier') == identifier, f'Incorrect {name} identifier')
        check(info.get('CFBundleExecutable') == executable and info.get('CFBundlePackageType') == kind,
              f'Incorrect {name} executable or bundle type')
        if release:
            check('LiveDevelopmentTarget' not in info, 'Rebuild without LIVE_TARGET for distribution')
    check(d == read(ROOT / 'Phone/Live/Audio/Driver/Info.plist'),
          'HAL driver metadata differs from the factory registration in this checkout')
    for info in [m, i]:
        check(info.get('CFBundleDisplayName') == 'Mobile Dive', 'Incorrect display name')
        check(info.get('NSLocalNetworkUsageDescription', '').strip(), 'Missing Local Network prompt')
        check('_mobiledive._tcp' in info.get('NSBonjourServices', []), 'Missing Bonjour service')
    planned = read(ROOT / 'Phone/Live/Build/Info.plist')
    check(m.get('SUFeedURL') == 'https://mobile-dive.web.app/updates/appcast.xml' and
          m.get('SUPublicEDKey') == planned['SUPublicEDKey'] and m.get('SUAllowsPackageUpdates') is False and
          all(m.get(key) is True for key in ('SUEnableAutomaticChecks', 'SUAllowsAutomaticUpdates',
              'SUAutomaticallyUpdate', 'SURequireSignedFeed', 'SUVerifyUpdateBeforeExtraction')),
          'Invalid automatic update settings')
    for key in ('CFBundleShortVersionString', 'CFBundleVersion'):
        check(m[key] == i[key] and re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', m[key]),
              f'Invalid or mismatched {key}')
        if release:
            check(m[key] == planned[key], f'Release {key} differs from the current source')
    check(m['LSMinimumSystemVersion'] == d['LSMinimumSystemVersion'] == '26.0', 'Review macOS minimum version')
    check(i.get('CFBundleSupportedPlatforms') == ['iPhoneOS'] and i.get('MinimumOSVersion') == '27.0',
          'Expected an iOS 27 device build')
    check(set(i.get('UIBackgroundModes', [])) == {'screen-capture', 'audio'}, 'Review iOS background modes')
    check(i.get('NSCameraUsageDescription') and i.get('NSMicrophoneUsageDescription'), 'Missing permission text')
    check(i.get('ITSAppUsesNonExemptEncryption') is False, 'Review iOS export compliance metadata')
    check(i.get('UIUserInterfaceStyle') == 'Dark', 'Launch appearance must be dark')
    manifest = read(phone / 'PrivacyInfo.xcprivacy')
    check(manifest == read(ROOT / 'Phone/Live/iOS/App/PrivacyInfo.xcprivacy'),
          'Privacy manifest differs from the reviewed source')
    reasons = {x['NSPrivacyAccessedAPIType']: x['NSPrivacyAccessedAPITypeReasons']
               for x in manifest['NSPrivacyAccessedAPITypes']}
    for category, reason in [('SystemBootTime', '35F9.1'), ('UserDefaults', 'CA92.1')]:
        check(reason in reasons.get('NSPrivacyAccessedAPICategory'+category, []),
              f'Review privacy reason for {category}')
    return m


def architectures(binary):
    check(os.access(binary, os.X_OK), f'Not an executable: {binary}')
    return set(run('/usr/bin/lipo', '-archs', binary).decode().split())


def check_driver(mac):
    archs = architectures(mac / MAC_BIN)
    driver = mac / HAL / HAL_BIN
    check(archs and archs <= {'arm64', 'x86_64'}, 'Unexpected companion CPU architecture')
    check(architectures(driver) == {'arm64', 'x86_64'}, 'Expected a universal HAL driver')
    for arch in ('arm64', 'x86_64'):
        symbols = run('/usr/bin/nm', '-arch', arch, '-gU', driver).decode()
        check(re.search(r' T _SkydiveMicrophoneCreate$', symbols, re.M),
              f'Missing HAL factory export on {arch}')
    return archs


def distribution_signature(bundle, identifier, archs, team=None, ios=False):
    for arch in sorted(archs):
        detail = run('/usr/bin/codesign', '-d', '--verbose=4', '--architecture', arch, bundle, diagnostic=True)
        current = re.search(r'^TeamIdentifier=([A-Z0-9]{10})$', detail, re.M)
        check(current, f'No distribution signing team for {bundle.name} ({arch})')
        team = team or current[1]
        check(current[1] == team, f'Different signing team for {bundle.name} ({arch})')
        entitlements = run('/usr/bin/codesign', '-d', '--architecture', arch, '--entitlements', '-', '--xml', bundle)
        ent = plistlib.loads(entitlements) if entitlements else {}
        check(not ent.get('get-task-allow') and not ent.get('com.apple.security.get-task-allow'),
              f'Debug entitlement on {bundle.name} ({arch})')
        if ios:
            check(re.search(r'^Authority=(Apple|iPhone) Distribution:', detail, re.M) and
                  ent.get('beta-reports-active') is True and
                  ent.get('com.apple.developer.team-identifier') == team and
                  ent.get('application-identifier') == team + '.' + identifier,
                  'Supply the TestFlight distribution app extracted from the exported IPA')
        else:
            check(re.search(r'^Authority=Developer ID Application:', detail, re.M),
                  f'Missing Developer ID Application signature for {bundle.name} ({arch})')
            check(re.search(r'^CodeDirectory .*flags=.*\bRuntime\b', detail, re.I | re.M),
                  f'Hardened runtime missing on {bundle.name} ({arch})')
            check(re.search(r'^Timestamp=.+', detail, re.M), f'Secure timestamp missing on {bundle.name} ({arch})')
    # Apply the identity requirement separately so it does not propagate the
    # outer app identifier to differently identified nested code.
    requirement = f'anchor apple generic and identifier "{identifier}" and certificate leaf[subject.OU] = "{team}"'
    if not ios:
        requirement += (' and certificate 1[field.1.2.840.113635.100.6.2.6] exists'
                        ' and certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
    run('/usr/bin/codesign', '--verify', '--all-architectures', '-R='+requirement, bundle)
    return team


def validate(mac, phone, mode):
    info = metadata(mac, phone, mode != 'development')
    archs = check_driver(mac)
    check(architectures(phone / 'SkydiveLive') == {'arm64'}, 'Expected arm64 iPhone app')
    for app in (mac / HAL, mac, phone):
        run('/usr/bin/codesign', '--verify', '--strict', '--deep', '--all-architectures', app)
    if mode != 'development':
        team = distribution_signature(mac, APP+'.mac', archs)
        distribution_signature(mac / SPARKLE, 'org.sparkle-project.Sparkle', archs, team)
        distribution_signature(mac / HAL, DRIVER, {'arm64', 'x86_64'}, team)
        distribution_signature(phone, APP, {'arm64'}, team, ios=True)
    if mode in ('public', 'package'):
        run('/usr/bin/xcrun', 'stapler', 'validate', mac)
        run('/usr/sbin/spctl', '--assess', '--type', 'execute', mac)
    print('Mobile Dive', info['CFBundleShortVersionString'], 'build', info['CFBundleVersion'],
          '• Mac', '+'.join(sorted(archs)), '•', mode, 'checks passed')


def package(mac, phone, target):
    check(mac.name == 'Mobile Dive.app', 'Expected Mobile Dive.app for public ZIP')
    check(target.suffix == '.zip' and not os.path.lexists(target), 'Specify a new, unused .zip destination')
    for root in (mac, phone):
        check(root.resolve() not in target.resolve().parents, 'ZIP destination must be outside both apps')
    with TemporaryDirectory(dir=target.parent) as work:
        archive = Path(work) / 'release.zip'
        extracted = Path(work) / 'extracted'
        run('/usr/bin/ditto', '-c', '-k', '--keepParent', '--norsrc', '--noextattr', '--noacl', mac, archive)
        run('/usr/bin/ditto', '-x', '-k', archive, extracted)
        check(list(extracted.iterdir()) == [extracted / mac.name], 'Unexpected ZIP root')
        validate(extracted / mac.name, phone, 'public')
        # Publish locally only after verifying the extracted copy. Never overwrite.
        os.link(archive, target)
        print(hashlib.sha256(target.read_bytes()).hexdigest(), ' ', target.name, sep='')


if __name__ == '__main__':
    args = sys.argv[1:]
    mode = args[0] if args else 'development'
    mac = Path(args[1]).absolute() if len(args) > 1 else ROOT / 'build/live/Mobile Dive.app'
    phone = Path(args[2]).absolute() if len(args) > 2 else ROOT / 'build/ios/Build/Products/Release-iphoneos/SkydiveLive.app'
    try:
        check(mode in ('development', 'candidate', 'public', 'package'), 'Unknown release mode')
        check((mode == 'package' and len(args) == 4) or (mode != 'package' and len(args) <= 3),
              'Expected a mode, the paired app paths and a new ZIP path only for package mode')
        validate(mac, phone, mode)
        if mode == 'package':
            package(mac, phone, Path(args[3]).absolute())
        if mode in ('development', 'candidate'):
            print('Preflight only. Public distribution has not been verified.')
        else:
            print('Confirm first install, TestFlight eligibility and both download links before announcing.')
    except (KeyError, TypeError, IndexError, ValueError, OSError, plistlib.InvalidFileException) as error:
        sys.exit(f'Mobile Dive release check failed: {error}')

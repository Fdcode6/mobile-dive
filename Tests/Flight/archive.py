"""Local inspection only. Never log device IDs, profile bytes or signing identities."""
import json,plistlib,subprocess,sys
from pathlib import Path
archive=Path(sys.argv[1])
apps=list((archive/'Products/Applications').glob('*.app'))
assert len(apps)==1 and apps[0].name=='MobileDive.app'
root=apps[0]
assert not list(root.rglob('*.xctest')) and not list(root.rglob('*.dmg'))
assert not list(root.rglob('*.app')) and not list(root.rglob('*.mobiledevicepairing'))
assert not [p for p in root.rglob('*') if 'luxtts' in p.name.lower()], 'GPL word list'
ext=list(root.rglob('*.appex'))
assert len(ext)==1 and ext[0].name=='MobileDiveRoute.appex'
def verify(b,identifier):
    def run(*args):
        return subprocess.check_output(args,stderr=subprocess.DEVNULL)
    run('codesign','--verify','--deep','--strict',b)
    i=plistlib.loads((b/'Info.plist').read_bytes())
    assert i['CFBundleIdentifier']==identifier
    assert ('NSCameraUsageDescription' in i)==(b==root)
    if int(i['CFBundleVersion'])>=6:
        assert i['UIDeviceFamily']==[1]
        assert not any(path.name in ('BuildManifest.plist', 'Image.dmg', 'DeveloperImage')
                       or path.suffix in ('.trustcache', '.cryptex_info', '.root_hash')
                       for path in b.rglob('*'))
        if b == root:
            exe=(b/i['CFBundleExecutable']).read_bytes()
            assert b'https://gs.apple.com/TSS/controller?action=2' in exe
            assert b'raw.githubusercontent.com/doronz88/DeveloperDiskImage/' in exe
            assert b'--test-missing' not in exe and b'--test-signed-in' not in exe
            assert b'selfcheck.json' not in exe and b'Troubleshooting.md' in exe
            assert set(i['NSBonjourServices'])=={'_remotepairing-pairable-host._tcp','_remotepairing._tcp'}
            assert i['BGTaskSchedulerPermittedIdentifiers']==[identifier+'.pairing.*']
    live=b==root and int(i['CFBundleVersion'])>=3
    if live:
        assert i.get('NSMicrophoneUsageDescription')
        assert set(i['UIBackgroundModes'])=={'audio','screen-capture'}
        exe=(b/i['CFBundleExecutable']).read_bytes()
        assert b'local-probe.json' not in exe and b'flight-live.json' in exe
        assert not (root/'DeveloperImage').exists()
    else:
        assert 'NSMicrophoneUsageDescription' not in i
        assert 'UIBackgroundModes' not in i
    libs=run('otool','-L',b/i['CFBundleExecutable'])
    for library in [b'XCTest',b'XCUIAutomation']:
        assert library not in libs, library
    for library in [b'WebRTC.framework',b'ScreenCaptureKit.framework']:
        assert (library in libs)==live, library
    ent=plistlib.loads(run('codesign','-d','--entitlements','-','--xml',b))
    assert ent.get('com.apple.developer.networking.networkextension')==['packet-tunnel-provider']
    assert not ent.get('com.apple.security.application-groups')
    profile=plistlib.loads(run('security','cms','-D','-i',b/'embedded.mobileprovision'))
    assert ent['application-identifier']==profile['Entitlements']['application-identifier']
    return dict(product=b.name,build=i['CFBundleVersion'],version=i['CFBundleShortVersionString'],
        developerProfile=bool(profile['Entitlements'].get('get-task-allow')),signature="valid", role="local route" if b==ext[0] else ("voice and control" if live else "visible target"))
data=[verify(root,'io.github.pallavag.skydive.live'),verify(ext[0],'io.github.pallavag.skydive.live.route')]
assert data[0]['build']==data[1]['build']
live=int(data[0]['build'])>=3
print(json.dumps({'products':data,'testBundleCount':0,'XCTest':False,'mic':live,'screenCapture':live,'mediaUpload':live},indent=2))

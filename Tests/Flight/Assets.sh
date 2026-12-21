#!/bin/bash
# Offline by default. --download additionally exercises the five pinned GETs
# on Wi-Fi. No mode opens a developer connection or submits an Apple request.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
mkdir -p build/FlightSourceLab
work=$(mktemp -d "$PWD/build/FlightSourceLab/test.XXXXXXXX")
trap 'rm -r "$work"' EXIT
export TMPDIR="$work"
unset FLIGHT_TEST_ASSETS
# Reproduce the public filenames using local Xcode files only when this
# release's matching image is present. No fixture assets enter the repo.
if python3 - "$work" <<'PY'
import pathlib,sys,plistlib,shutil
src=pathlib.Path('/Library/Developer/DeveloperDiskImages/iOS_DDI/Restore')
manifest=src/'BuildManifest.plist'
if not manifest.is_file(): sys.exit(3)
value=plistlib.loads(manifest.read_bytes())
if value['ProductBuildVersion']!='27C47': sys.exit(3)
output=pathlib.Path(sys.argv[1])/'assets'
output.mkdir()
parts=next(v['Manifest'] for v in value['BuildIdentities']
           if v['Info']['Variant'].endswith('Developer Disk Image Cryptex'))
for tag,suffix in [('GenericDmg',''),('GenericTrustCache','.trustcache'),
                   ('CryptexInfoPlist','.cryptex_info'),('GenericVolume','.root_hash')]:
    item=parts['Cryptex1,'+tag]['Info']
    source=(src/item['Path']).resolve()
    assert src.resolve() in source.parents
    item['Path']='Image.dmg'+suffix
    shutil.copyfile(source,output/item['Path'])
(output/manifest.name).write_bytes(plistlib.dumps(value))
PY
then export FLIGHT_TEST_ASSETS="$work/assets"
else
    status=$?
    [[ "$status" == 3 ]] || exit "$status"
    echo 'Matching Xcode 27C47 unavailable. Synthetic tests only unless --download is specified.'
fi
swiftc -swift-version 5 -warnings-as-errors -O -parse-as-library \
  -module-cache-path "$PWD/build/FlightSourceLab/modules" \
  iOS/App/FlightAssets.swift Tests/Flight/Assets.swift -o "$work/check"
"$work/check" "$@"

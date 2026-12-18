"""Build an isolated QA source tree in cwd from a Mobile Dive checkout."""
import difflib
import shutil
import sys
import uuid
from pathlib import Path

here = Path(__file__).resolve().parent
root = Path(sys.argv[1]).resolve()
live = root / "Phone" / "Live"
app = live / "iOS" / "App"
Path("App").mkdir()
Path("UI").mkdir()
for name in ["Canopy.swift", "LiveApp.swift", "Orb.metal", "Setup.swift", "VoiceLight.swift", "VoiceGlowKit-LICENSE.txt"]:
    shutil.copyfile(app / name, Path("App") / name)
for name in ["LiveLink.swift","SetupStep.swift"]:
    shutil.copyfile(live / "Shared" / name, Path("App") / name)
shutil.copytree(app / "Assets.xcassets", Path("App/Assets.xcassets"))
shutil.copytree(app / "VoiceGlowKit", Path("App/VoiceGlowKit"))
shutil.copyfile(here / "Peer.swift", "App/Peer.swift")
shutil.copyfile(here / "AnswerTests.swift", "UI/AnswerTests.swift")
suffix = "lab" + uuid.uuid4().hex[:14]
Path("project.yml").write_text((here / "project.yml").read_text().replace("SUFFIX", suffix))
Path("bundle").write_text("org.localtesting.mdanswer." + suffix + "\n")

source = (app / "Call.swift").read_text()
# Fail closed if production construction changes.
assert source.count("LiveLink(config: config, server: false") == 2
assert source.count('"live-status.json"') == 1
assert source.count("await AVAudioApplication.requestRecordPermission()") == 1
copy = source.replace("LiveLink(config: config, server: false",
                      "LiveLink(loopbackSecret: config.secret, port: QAPeer.port, server: false")
copy = copy.replace("await AVAudioApplication.requestRecordPermission()", "QAPeer.testPermission")
assert "requestRecordPermission" not in copy and "LiveLink(config:" not in copy
copy = copy.replace('"live-status.json"', "Pairing.statusFilename")
Path("App/Call.swift").write_text(copy)
Path("Call.shim.diff").write_text("".join(difflib.unified_diff(
    source.splitlines(True),copy.splitlines(True),"Call.swift","QA/Call.swift")))

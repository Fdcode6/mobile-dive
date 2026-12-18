"""Verify welcome, guide and session captures, the event trace and clean diagnostics."""
import json
from pathlib import Path
from shutil import copyfile

raw = Path("raw")
out = Path("screenshots")
out.mkdir(exist_ok=True)
captures = set()
for case in json.loads((raw / "manifest.json").read_text()):
    for a in case["attachments"]:
        name = a["suggestedHumanReadableName"].split("_")[0].split(".")[0]
        if name[:1].isdigit():
            copyfile(raw / a["exportedFileName"], out / (name + ".png"))
            captures.add(name)

events = Path("events.log").read_text()
print(events)
assert "FAIL" not in events
expected = [
    "loopback listener ready",
    "probe 1 reply ready bytes [2,1]",
    "probe 2 reply closeViewer bytes [2,3]",
    "probe 3 reply usagePaused bytes [2,9]",
    "probe 4 reply reconnect bytes [2,8]",
    "probe 5 reply reconnect bytes [2,8]",
    "probe 6 reply ready bytes [2,1]",
    "fake microphone permission requested after probe 6",
    "fake picker presented after probe 6",
    "both TLS channels established",
    "iPhone advertised answers-v2",
    "App state active, alerts enabled = true",
    "foreground UUID-matched receipt. Correct Call.answer = true",
    "App state background, alerts enabled = true",
    "background UUID-matched receipt. Correct Call.answer = true",
    "authorized = true, delivered = 1, exact background payloads = 1",
    "streams interrupted", "same session reconnected", "listening restored"
]
pos = 0
for message in expected:
    assert message in events[pos:], message
    pos = events.index(message, pos) + len(message)
for message in ["fake microphone permission", "fake picker", "both TLS channels established",
                "first synthetic audio packet received", "first synthetic picture packet received"]:
    assert events.count(message) == 1, message
end = json.loads(Path("live-status.json").read_text())
assert end["phase"] == "idle" and not end["listening"] and end["answers"] == 2
assert min(end["audioPackets"], end["frames"]) > 0
assert "1,411" not in str(end) and "1,363" not in str(end)
for name in ["0-welcome", "0-sharing-info", "0-requirements", "0-setup-mac", "0-setup-developer", "0-ready",
             "1-connection", "2-permission", "3-blocked", "3-reset", "3-usage", "3-warming", "4-foreground", "5-notification",
             "6-return", "7-expanded", "7-paused", "8-cleared", "8-live-settings", "8-practice", "9-ended"]:
    assert name in captures, name
print("PASS welcome, guide navigation, paired home, blocked viewer, quota pause, retry, "
      "two answer receipts, one iOS notification, voice glow and practice controls")

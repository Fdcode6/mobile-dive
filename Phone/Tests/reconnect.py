"""Opt-in smoke test on a personal iPhone. Never sends input or reads the screen.

With control already offline, run this script and then
return to Wi-Fi when ready. It observes only the CLI status socket.
"""
import argparse
import json
import subprocess
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("cli")
parser.add_argument("--timeout", type=int, default=120)
options = parser.parse_args()

def status():
    output = subprocess.check_output([options.cli, "iphone", "status", "--json"], timeout=7)
    result = json.loads(output)
    if not result.get("running") or not result.get("listening"):
        raise RuntimeError("Start the service with Tailscale connected first")
    return result

start = status()
if start["control"] not in ("waiting_for_wifi", "waiting_for_control"):
    raise SystemExit("Expected waiting_for_wifi or waiting_for_control. Leave an existing live tunnel alone.")
print("Waiting for Wi-Fi on the iPhone…", flush=True)
begin = time.monotonic()
while time.monotonic() - begin < options.timeout:
    result = status()
    if result["pid"] != start["pid"]:
        raise RuntimeError("The service restarted during the check")
    if result["ready"] and result["connections"] > start["connections"]:
        print(f"Automatic recovery verified after {time.monotonic() - begin:.1f}s of observation")
        break
    time.sleep(1)
else:
    raise SystemExit("No automatic recovery observed within the timeout.")

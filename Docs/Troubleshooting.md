# Fix a problem

Every problem in Mobile Dive has a code such as **MD-31**. The app shows what happened and what to do. This page has the same steps with more background. Tap **Details** in the app to copy a report.

## Try these first

1. Join Wi-Fi, keep the iPhone unlocked and stay in Mobile Dive.
2. Disconnect other VPNs, or [let Mobile Dive share yours](#keep-your-own-vpn).
3. Restart the iPhone and unlock it. This restarts the iOS service Mobile Dive connects to.
4. Tap **Check connection**, then **Test one tap**. Both work without a ChatGPT account.

## No Developer Mode

Developer Mode is in Settings → Privacy & Security, near the bottom. If it isn’t there:

1. In Mobile Dive, tap **Pair this iPhone** on Wi-Fi and leave it waiting.
2. After about 10 seconds, close Settings from the app switcher and open Privacy & Security again.
3. Turn on Developer Mode, restart, unlock and confirm. Then pair again.

One other project [reports](https://github.com/barismd/BariStore/blob/main/docs/pairing.md) that waiting to pair makes the switch appear. We haven’t confirmed it on a phone that has never used Xcode. If it doesn’t appear, connecting the iPhone to a Mac with Xcode once is the known way. Tell us which one worked for you.

## Keep your own VPN

iOS runs one VPN at a time. Mobile Dive Local normally replaces yours until the session ends, and OpenAI is then reached without it.

If your VPN app can return `10.7.0.1` to this iPhone, Mobile Dive notices, uses it and leaves your VPN connected. You don’t have to change anything in Mobile Dive. The report then says `Route: your VPN`.

| App | Setting |
|---|---|
| sing-box 1.12 or later | Add `"loopback_address": ["10.7.0.1"]` to the `tun` inbound ([documentation](https://sing-box.sagernet.org/configuration/inbound/tun/)) |
| Clash Mi and other mihomo apps | Add `loopback-address: [10.7.0.1]` under `tun:` ([example](https://github.com/StikDebug/StikDebug/blob/main/loopback.yaml)) |
| Surge 5.23 or later | In Enhanced Mode, add `10.7.0.1/32` to `tun-included-routes` and `10.7.0.1 = reflect` under `[IP Rewrite]` ([documentation](https://manual.nssurge.com/features/ip-rewrite.html)) |
| Shadowrocket | Settings → Other → Include Route 10.7.0.1/32, then reconnect |

These settings come from each app’s documentation or from other on-device tools. We haven’t tested every app. Other VPNs, including Tailscale and most commercial ones, don’t offer this and will be replaced during a session.

## Read a report

A report has fixed words and numbers only. It never contains names, addresses, account details, screen contents or anything you typed.

| Line | Meaning |
|---|---|
| `Route` | Whether Mobile Dive Local or your own VPN carried the connection |
| `Pairing service: advertised` | iOS named the port it is using |
| `silent · greeting no-answer port 49152` | Something accepted the connection and wasn’t the pairing service |
| `search-found 8953 ports` | The service had moved, and Mobile Dive found it |
| `renew-route` | The connection stalled, so Mobile Dive opened a new one |
| `ready · connected ok port 58104` | The secure connection opened |
| `Screens` | On a phone with two screens: how many, which is lit, its size and how it is turned |
| `Shared picture` | On a phone with two screens: the size iOS gave for the shared content, the newest frame and the part Mobile Dive used. Sizes and turns only |
| `Call` | How long the call ran, with counts of taps, app switches and errors from Skydive |
| `skydive-said · limit_exceeded backlog` | Skydive reported an error. The first word is its own name for it, the second is what Mobile Dive made of it |

Send it with [a new issue](https://github.com/PallavAg/mobile-dive/issues/new) or through TestFlight feedback. Say what you were doing and whether a restart helped.

## Pairing

### MD-10

**Allow Local Network**

iOS blocked Mobile Dive from finding this iPhone.

1. Tap Open Settings and turn on Local Network.
2. If it’s missing, open Settings → Privacy & Security → Local Network and turn on Mobile Dive.
3. Come back and try again.

iOS asks for Local Network once. If you tapped Don’t Allow, only Settings can change it.

### MD-11

**Join Wi-Fi to pair**

iOS only pairs over Wi-Fi. The network doesn’t need internet access.

1. Turn off Airplane Mode and join a Wi-Fi network you trust.
2. If you’re away from Wi-Fi, another phone’s hotspot works.
3. Tap Pair again.

### MD-12

**Pairing timed out**

iOS didn’t get a confirmation before Mobile Dive had to stop waiting.

1. Tap Pair again, then go straight to Settings → Privacy & Security → Developer Mode.
2. If Developer Mode isn’t listed, wait 10 seconds, close Settings from the app switcher and open it again. It can appear while Mobile Dive is waiting to pair.
3. Turn on Developer Mode if it’s off. After the restart, unlock, confirm and pair again.
4. Choose Mobile Dive and approve.

Mobile Dive waits four minutes and shows its progress outside the app. If iOS declines that background time, it can wait only about 30 seconds, so open Settings straight away.

### MD-13

**Pairing didn’t finish**

iOS opened the connection but didn’t confirm the pairing.

1. Tap Pair again and choose Mobile Dive in Developer Mode.
2. If it fails twice, restart your iPhone.

### MD-14

**Keep your iPhone unlocked**

The phone locked before pairing finished.

1. Unlock your iPhone and tap Pair again.

### MD-15

**Pair this iPhone again**

Mobile Dive couldn’t read its saved pairing.

1. Unlock your iPhone and tap Pair again.

### MD-16

**Couldn’t start pairing**

Mobile Dive couldn’t open its pairing service.

1. Close Mobile Dive from the app switcher and open it again.
2. Tap Pair again. If it still fails, restart your iPhone.

## Local VPN

### MD-20

**Allow the local VPN**

iOS needs your approval to add Mobile Dive Local. It only connects this iPhone to itself.

1. Tap Try again, then Allow, and enter your passcode.
2. On a work or school iPhone, an administrator may block VPNs.

The profile routes one private address, `10.7.0.1`, back to this iPhone. It has no server and carries no internet traffic.

### MD-21

**The local VPN didn’t start**

Another VPN or a VPN rule may be holding the connection.

1. In Settings → General → VPN & Device Management, disconnect other VPNs.
2. Turn off Connect On Demand for any VPN that keeps coming back.
3. Tap Try again.

### MD-22

**The local VPN stopped**

Something turned off Mobile Dive Local while it was in use. That’s usually another VPN reconnecting.

1. Turn off Connect On Demand for your other VPN, or disconnect it for now.
2. Tap Try again.

To keep your VPN connected instead, see [Keep your own VPN](#keep-your-own-vpn).

### MD-23

**Turn off the local VPN**

Mobile Dive couldn’t confirm that Mobile Dive Local is off.

1. In Settings → General → VPN & Device Management → VPN, turn off Mobile Dive Local.
2. Come back and try again.

## Opening controls

### MD-30

**Start once without cellular**

iOS refuses new control connections while cellular is the only network.

1. Join Wi-Fi, or turn on Airplane Mode in Control Center.
2. Tap Try again and wait for Mobile Dive to connect.
3. Turn cellular back on when asked. The session keeps working.

iOS closes its pairing service while cellular is the only network. It is open on Wi-Fi and in Airplane Mode. A connection made then keeps working after cellular returns.

### MD-31

**Controls aren’t running**

iOS isn’t offering its control service on this iPhone right now.

1. Check that Developer Mode is on in Settings → Privacy & Security.
2. Join Wi-Fi.
3. Restart your iPhone, unlock it and try again. A restart starts the service again.

Mobile Dive asked iOS for the service’s port, tried the usual one and then greeted every other high port on this iPhone. None answered as the pairing service.

### MD-32

**Another VPN is answering**

Something else replied at the address Mobile Dive uses to reach this iPhone.

1. Disconnect other VPN, proxy and ad-blocking apps.
2. Tap Try again. If it still happens, restart your iPhone.

More than 48 ports accepted a connection without answering, which means a proxy or VPN is replying for the whole address.

### MD-33

**Pair this iPhone again**

iOS no longer recognizes this pairing. That happens after a passcode change, a reset or removing Mobile Dive in Developer Mode.

1. Join Wi-Fi and tap Pair again.
2. Choose Mobile Dive in Settings → Privacy & Security → Developer Mode.

The old entry stays listed in Developer Mode. You can remove it there.

### MD-34

**That wasn’t this iPhone**

The device that answered couldn’t prove it’s the iPhone you paired. Mobile Dive stopped before sending anything.

1. Disconnect other VPNs and try again.
2. If you restored or replaced this iPhone, pair it again.

### MD-35

**The pairing check stalled**

iOS answered, then stopped before confirming the pairing.

1. Keep the phone unlocked and tap Try again.
2. If it fails twice, restart your iPhone.
3. Still stuck? Open Settings here and choose Pair again.

### MD-36

**The control connection stalled**

iOS recognized this iPhone but didn’t finish opening its secure control connection. Mobile Dive already tried again.

1. Restart your iPhone, unlock it and try again.
2. Disconnect other VPNs.
3. If it continues, choose Pair again in Settings here.

Other on-device tools report the same stall on iOS 27.2 and 27.2.1. Mobile Dive opens a new route and tries twice more before showing this.

### MD-37

**iOS controls didn’t respond**

The secure connection opened, but iOS didn’t list its control services.

1. Wait a few seconds and tap Try again.
2. If it fails twice, restart your iPhone.

### MD-38

**Unlock your iPhone**

iOS only opens controls while the phone is unlocked.

1. Unlock your iPhone and tap Try again.

### MD-39

**Something went wrong in Mobile Dive**

The connection couldn’t start inside the app.

1. Close Mobile Dive from the app switcher and open it again.
2. If it keeps happening, tap Details and send the report.

## Setting up controls

### MD-40

**Turn on Developer Mode**

iOS only offers these controls while Developer Mode is on.

1. Open Settings → Privacy & Security → Developer Mode and turn it on.
2. Restart, unlock, tap Turn On and enter your passcode.
3. Come back and tap Try again.

Developer Mode normally appears after a phone has been used with Xcode. On iOS 27 it can also appear while an app is waiting to pair. See [No Developer Mode](#no-developer-mode).

### MD-41

**Join Wi-Fi**

Setup downloads 20.5 MB and needs Wi-Fi once. You can use cellular afterward.

1. Join a Wi-Fi network with internet access.
2. Tap Try again.

### MD-42

**The download didn’t finish**

Mobile Dive couldn’t get Apple’s control files from GitHub or its backup, jsDelivr. Finished files are kept.

1. Check that this Wi-Fi has internet access.
2. If your network blocks both sites, connect your usual VPN and tap Try again. The download runs before the local VPN starts.

Mobile Dive tries GitHub, then two jsDelivr addresses, twice each. It continues a partial download instead of starting over and checks each file against a digest built into the app.

### MD-43

**Free up some space**

Mobile Dive couldn’t save the control files. Setup needs about 60 MB.

1. Check Settings → General → iPhone Storage.
2. Tap Try again.

### MD-44

**The files didn’t match**

A downloaded file wasn’t the one Mobile Dive expects, so nothing was installed.

1. Tap Try again to download a fresh copy.
2. If it repeats, try another network. Some networks replace downloads.

### MD-45

**iOS didn’t give a signing request**

The phone stopped before Mobile Dive could ask Apple to approve the control files.

1. Keep the phone unlocked and tap Try again.
2. If it fails twice, restart your iPhone.

### MD-46

**Couldn’t reach Apple**

Apple has to approve the control files for this iPhone, and its signing server didn’t answer.

1. Check that this Wi-Fi has internet access.
2. Turn off content filters or DNS blockers. They often block gs.apple.com.
3. Tap Try again.

The request goes to `gs.apple.com` over HTTPS and contains identifiers for this iPhone. It is the same server Xcode uses.

### MD-47

**Apple didn’t approve this version**

Apple’s signing server declined these control files for this iPhone.

1. Check TestFlight for a newer Mobile Dive.
2. If you’re on an iOS beta, support may arrive after Apple’s next release.

### MD-48

**iOS didn’t install the controls**

Apple approved the files, but iOS didn’t confirm the installation. Mobile Dive won’t repeat it without checking first.

1. Tap Try again to check what’s installed.
2. If it still isn’t ready, restart your iPhone and check once more.

### MD-49

**iOS is still getting ready**

The controls are installed, and iOS hasn’t started them yet.

1. Wait 30 seconds, then tap Try again.
2. If it takes longer, restart your iPhone.

### MD-50

**Restart your iPhone**

Apple’s control files are installed, but the controls aren’t running.

1. Restart your iPhone and unlock it.
2. Tap Try again.
3. If you use Xcode with this iPhone, connecting it once also updates the files.

### MD-51

**Couldn’t check what’s installed**

iOS didn’t say whether the control files are already there, so Mobile Dive left everything alone.

1. Keep the phone unlocked, stay on Wi-Fi and tap Try again.
2. If it fails twice, restart your iPhone.

### MD-52

**Setup paused**

Mobile Dive left the screen before setup finished.

1. Keep Mobile Dive open and tap Try again. Finished downloads are kept.

## Screen and network

### MD-60

**iOS isn’t sharing screen state**

Controls opened, but iOS didn’t say which app is in front. Only one device can ask at a time.

1. Unplug this iPhone from your Mac, or close Xcode, Device Hub and Accessibility Inspector.
2. Close other apps that control this iPhone.
3. Restart your iPhone if it still happens.

iOS answers one accessibility client at a time. A Mac with Xcode, Device Hub or Accessibility Inspector attached can hold that place.

### MD-61

**Come back to Mobile Dive**

A system panel stayed open, so setup stopped.

1. Close the panel, keep Mobile Dive on screen and tap Try again.

### MD-62

**The network didn’t change in time**

Mobile Dive was waiting for you to change Airplane Mode or Cellular Data.

1. Turn cellular back on if you still need it.
2. Tap Try again when you’re ready.

### MD-63

**The Home Screen didn’t open**

Mobile Dive couldn’t confirm a safe place to start.

1. Keep the phone unlocked and upright, then start again.

### MD-64

**Setup took too long**

Mobile Dive stopped so the local VPN wouldn’t stay on.

1. Tap Try again.
2. If it repeats, restart your iPhone.

### MD-65

**Turn cellular back on**

Mobile Dive stopped while this iPhone was offline.

1. Turn off Airplane Mode, or turn Cellular Data back on in Control Center.

## During a session

### MD-70

**Session ended**

The message says what ended the call. Start again when you’re ready.

“Turn your iPhone upright” on an iPhone Duo is a bug up to build 20. It appeared even when the phone was upright. Update to build 21.

### MD-71

**Microphone is off**

Skydive can’t hear you without the microphone.

1. Tap Open Settings and turn on Microphone.

### MD-72

**Skydive isn’t getting your screen**

The screen or microphone stopped reaching OpenAI.

1. Start again, turn on Microphone and choose Share Entire Screen.
2. Check your internet connection. If you normally use a VPN, open the guide from Details to keep it connected.

To use a VPN during a call, see [Keep your own VPN](#keep-your-own-vpn).

### MD-73

**Couldn’t reach Skydive**

Mobile Dive couldn’t start or keep a session with OpenAI. The app shows the reason.

1. Check your internet connection and try again.
2. If you normally use a VPN, Mobile Dive Local replaced it for this call. Open the guide from Details to share one VPN instead.

The integration is unofficial, so OpenAI can change it at any time. A declined account is [MD-76](#md-76) from build 21.

### MD-74

**ChatGPT needs attention**

Your sign-in expired or wasn’t approved. The app shows the reason.

Connect ChatGPT again. Pairing and setup stay as they are.

### MD-75

**Skydive stopped the call**

Skydive reported a problem that ended the call, or refused to start it. The app shows what it can tell from the error. Pairing and setup aren’t affected.

1. If the message mentions a limit, check your Skydive usage in ChatGPT and start again after it resets.
2. Otherwise tap Try again. If it keeps happening, send the report from Details.

Up to build 19, any error from Skydive ended the call and showed MD-73 with “Check your plan and usage”, even when the plan was fine. From build 20 a call carries on after an error that only turned down one step.

### MD-76

**This account can’t use Skydive**

OpenAI turned down the ChatGPT account you connected (HTTP 401 or 403). This is about your ChatGPT plan, not Mobile Dive. Mobile Dive is free and has no plan.

1. Check your ChatGPT plan. OpenAI lists Pro and a Business Premium seat as including Skydive. Plus and a Business Standard seat only have a limited trial.
2. In the EEA, the UK and Switzerland, only Business Premium includes it.
3. If you have more than one account or workspace, sign out in Mobile Dive and connect the right one.

Plans and regions change. [OpenAI’s Skydive page](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) has the current list. Up to build 20 this appeared as MD-73.

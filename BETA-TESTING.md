# WiFi Tether 16 Compatibility Beta 3

This rootless iOS 15–17 prerelease targets [issue #2](https://github.com/malafk/WiFiTether16/issues/2).
The iOS 17 rule layout is covered by a regression test. **The direct USB path
has not been verified on an iPhone.** Use a trusted computer and network.

## Test with Cellular Data off

1. Install `WiFiTether16_0.2.4-beta3_rootless-ios15-17.deb` in Sileo or
   Zebra. Reopen Settings and confirm **0.2.4 Beta 3**. The switch starts off.
2. Join Wi-Fi, turn **Cellular Data off**, and leave Airplane Mode off for
   the first test. Leave Personal Hotspot off, even if it is greyed out.
   Temporarily disable VPN and proxy apps.
3. Unlock the iPhone, connect a USB data cable and trust the computer.
4. Enable **Settings → WiFi Tether 16 → Route Hotspot Through Wi-Fi**.
   Wait about 30 seconds. If iOS declines sharing, the beta tries a direct
   IPv4 connection to one computer. It temporarily enables system IPv4
   forwarding after issuing a USB lease and verifying the Wi-Fi rules.
5. If it fails, use **Copy Diagnostics** before unplugging or toggling
   anything. Note whether a USB adapter appeared and got an address. Direct
   USB uses `172.20.10.18` with gateway `172.20.10.17`; an Apple hotspot
   normally uses gateway `172.20.10.1`. Keep automatic addressing enabled.
6. If the status becomes **Active — Wi-Fi → USB**, disable other internet
   connections on the computer and load a few websites. Let the connection run
   for two minutes. Confirm that Cellular Data stayed off throughout.
7. Compare the computer's public IPv4 to a known Wi-Fi client's public IPv4
   on the same network. Report whether they matched. The Active status
   verifies the live NAT rule, so include the actual traffic-test result.
8. If it works, try one USB reconnect. If it stops, save diagnostics from the
   failed state before turning the tweak off.

Turn the tweak off after testing, then unplug USB. Direct mode removes its
address and matching rules and restores forwarding when it still owns the
session. If networking does not recover, reboot with the tweak disabled.
On iOS 16 you can reinstall the stable release through your package manager.

## If you already use Personal Hotspot

The separate iOS 17 fix also applies when Apple has already created a hotspot
bridge. Only test this path if normal cellular tethering is acceptable:
**it can use mobile data**, especially before verification or if Wi-Fi drops.
Do not turn Cellular Data on to troubleshoot the Wi-Fi-only test.

## Send one complete report

Use the [beta report form](https://github.com/malafk/WiFiTether16/issues/new?template=compatibility-beta.yml).
Include your jailbreak name/version, computer OS/version, test steps, whether
Cellular Data remained off, and whether the computer showed a USB adapter.
Paste **all** of Copy Diagnostics. Successful tests are welcome too.

The export includes device and firmware details, the daemon version and PID,
startup stage, retries, host trust/attachment, DHCP counts, USB errors, numeric MIS replies,
interface types/flags/MTU/counters, forwarding state, the PF rule layout,
installed tweak package versions, and recent events across daemon restarts.
Available matching Apple crash reports are summarized with the faulting stack
and binary UUIDs. The maintainer keeps matching debug symbols for this build.
Jailbreak version and computer-side behavior still need to be supplied manually.

The normal diagnostic export omits network addresses and Wi-Fi names. Review
the report before posting it publicly. If a crash summary is missing or further
frames are needed, the full matching report is in **Settings → Privacy**
(iOS 15) or **Privacy & Security → Analytics & Improvements → Analytics Data**.
Look for `wifitether16d…ips` or a matching `Preferences…ips`. Review full
crash files for personal details before attaching them.
[Apple's crash log guide](https://developer.apple.com/documentation/xcode/acquiring-crash-reports-and-diagnostic-logs)

If Settings fails to open and you have terminal or file access, the daemon log
is at `/var/mobile/Library/Preferences/com.mal.wifitether16.beta.log` and the
last structured snapshot is at
`/var/mobile/Library/Preferences/com.mal.wifitether16.beta-status.plist`.

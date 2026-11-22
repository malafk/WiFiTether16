# WiFi Tether 16 Compatibility Beta 2

This experimental rootless build targets iOS 15–17. Beta 2 adds an attempt to
start USB tethering while Cellular Data is off. The new startup path is
unverified on hardware. The iOS 17.0.3 report that prompted this change is
[issue #1](https://github.com/malafk/WiFiTether16/issues/1).

## Run the test

1. Install `WiFiTether16_0.2.4-beta2_rootless-ios15-17.deb` using Sileo or
   Zebra, then reopen Settings. Confirm **0.2.4 Beta 2**. The new switch starts
   off when upgrading from beta 1.
2. Join a working Wi-Fi network on the phone. Turn **Cellular Data off**.
   Temporarily disable VPN or proxy apps for the baseline.
3. Connect the phone to the computer with a data-capable USB cable. Keep the
   phone unlocked and trust the computer if prompted.
4. Open **Settings → WiFi Tether 16** and enable **Route Hotspot Through Wi-Fi**.
   Apple's Personal Hotspot switch can stay off or greyed out. This beta
   attempts USB sharing directly.
5. Wait up to 30 seconds. Record the tweak's status and the computer's USB
   network status. If startup fails, use **Copy Diagnostics** and save the
   complete output before toggling anything. The daemon allows up to three
   startup attempts with a delay between failed attempts.
6. If the status becomes **Active — Wi-Fi → USB**, disable other internet
   connections on the computer and load a few websites. Let the connection run
   for two minutes. Confirm that Cellular Data stayed off throughout.
7. Compare the computer's public IPv4 to a known Wi-Fi client's public IPv4
   on the same network. Report whether they matched. The Active status
   verifies the live NAT rule, so include the actual traffic-test result.
8. If it works, try one USB reconnect. If it stops, save diagnostics from the
   failed state before turning the tweak off.

To stop testing, turn the tweak off and unplug USB. The daemon releases the
sharing client it created and restores the USB link state. If ordinary
tethering needs recovery, disable the tweak and toggle Personal Hotspot.
On iOS 16 you can reinstall the stable release through your package manager.

## Send one complete report

Use the [beta report form](https://github.com/malafk/WiFiTether16/issues/new?template=compatibility-beta.yml).
Include your jailbreak name/version, computer OS/version, test steps, whether
Cellular Data remained off, and whether the computer showed a USB adapter.
Paste **all** of Copy Diagnostics. Successful tests are welcome too.

The export includes device and firmware details, the daemon version and PID,
startup stage and retry count, USB configuration errors, numeric MIS replies,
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

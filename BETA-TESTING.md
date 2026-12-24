# WiFi Tether 16 Compatibility Beta 7

This rootless iOS 15–17 prerelease targets [issue #2](https://github.com/malafk/WiFiTether16/issues/2).
The last report showed a trusted PC asking for an IP address. iOS returned
error 51 when the phone tried to reply. Beta 7 sends that reply directly over
USB Ethernet. Use the same computer if possible. No need to reset trust or
network settings.
**Sharing with Cellular Data off still needs hardware confirmation.**
Use a trusted computer and network.

## Test with Cellular Data off

1. If upgrading, turn off the previous beta first if you can. Install
   `WiFiTether16_0.2.4-beta7_rootless-ios15-17.deb` in Sileo or
   Zebra. Reopen Settings and confirm **0.2.4 Beta 7**. The switch starts off.
2. Join Wi-Fi, turn **Cellular Data off**, and leave Airplane Mode off for
   the first test. Leave Personal Hotspot off, even if it is greyed out.
   Temporarily disable VPN and proxy apps.
3. Unlock the iPhone and connect a USB data cable. On Windows, open iTunes
   or Apple Devices. On Mac, use Finder. Select the iPhone and approve **Trust**
   if prompted. Make sure the app sees the phone before enabling the tweak.
   An Ethernet adapter appearing in Windows does not prove the PC is paired.
4. Enable **Settings → WiFi Tether 16 → Route Hotspot Through Wi-Fi**.
   Wait about 30 seconds. If iOS declines sharing, the beta tries a direct
   IPv4 connection to one computer. It temporarily enables system IPv4
   forwarding after issuing a USB lease and verifying the Wi-Fi rules.
5. If it fails, use **Copy Diagnostics** before unplugging or toggling
   anything. Note whether a USB adapter appeared and got an address. Direct
   USB uses `172.20.10.18` with gateway `172.20.10.17`; an Apple hotspot
   normally uses gateway `172.20.10.1`. Keep automatic addressing enabled.
   On Windows, run `ipconfig` and check the Apple Ethernet adapter. Report
   whether it got the direct address, a `169.254…` address, another address,
   or showed “Media disconnected”. No need to paste your full network details.
6. If the status becomes **Active — Wi-Fi → USB**, disable other internet
   connections on the computer and load a few websites. Let the connection run
   for two minutes. Confirm that Cellular Data stayed off throughout.
7. Compare the computer's public IPv4 to a known Wi-Fi client's public IPv4
   on the same network. Report whether they matched. The Active status
   verifies the live NAT rule, so include the actual traffic-test result.
8. If it works, try one USB reconnect. If it stops, save diagnostics from the
   failed state before turning the tweak off.

If Windows says **network cable unplugged**, check the phone's status:

- **Waiting for USB:** iOS or the USB driver does not see an attached host.
- **Waiting for trust:** keep the phone unlocked. Select it in iTunes, Apple
  Devices or Finder. Approve the prompt if this is your computer. The tweak
  checks again automatically. [Apple's pairing guide](https://support.apple.com/en-gb/109054)
- **Confirming USB trust:** leave the cable connected for a second check.
- **Trust check failed:** iOS did not give a usable answer. This does not
  necessarily mean you denied trust. Copy Diagnostics while still connected.
- **Waiting for USB DHCP:** trust was confirmed. Leave IPv4 set to automatic
  on the computer. Note whether the adapter still appears unplugged.

If the status says a USB request was paused, **copy diagnostics first**.
An interrupted request won't be repeated on each daemon restart. To retry
once, turn the tweak off, wait for **Disabled**, then turn it back on.
If the problem repeats, leave the tweak off and share the report.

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
Note whether the computer's device app could see the phone and whether a
Trust prompt appeared. Paste **all** of Copy Diagnostics. Successful tests
are welcome too.

The export includes device and firmware details, the daemon version and PID,
USB configuration result and pause state, startup stage, retries, host
trust/attachment, the pairing query outcome, sanitized iOS error text or
code, USB link state before/after the request, DHCP packet counts, numeric MIS replies,
interface types/flags/MTU/counters, forwarding state, the PF rule layout,
installed tweak package versions, and recent events across daemon restarts.
For direct mode, look for **USB DHCP** and **Last DHCP reply** near the top.
An OFFER means the phone sent an address proposal; an ACK means it sent a
lease, not that Windows received it. A NAK rejects an old address so the PC
can start again. Include the delivery method, attempt number and error codes
even if it recovered. No packet contents or client MAC are logged.

Look for **Trust permissions** near the top. This describes the daemon,
not the computer. A missing entry or inspection error is different from
an untrusted PC. Include the **Last trust error** line if present. The
report keeps the last failure even if a later check worked. Pairing records
are never requested; review error text for personal details before posting.
Available matching Apple crash reports are summarized with the faulting stack
and binary UUIDs. `matchesRunningDaemon = 0` means that crash came from a
different build; only its file name is included. The maintainer
keeps matching debug symbols for this build.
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

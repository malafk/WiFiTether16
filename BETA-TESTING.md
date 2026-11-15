# WiFi Tether 16 Compatibility Beta 1

This rootless `.deb` targets iOS 15–17. iOS 15 and 17 support is experimental.
Start with an iPhone running iOS 15.8.x or 17.x and a compatible rootless
Dopamine jailbreak. Results on rootless palera1n are welcome as a separate
configuration. This beta is for Wi-Fi-to-USB tethering.

## Run the test

1. Join a known Wi-Fi network. Temporarily turn off VPN or proxy apps for a
   clean baseline. Ensure normal Personal Hotspot works over USB on your
   computer. This baseline uses your cellular data, so keep it brief.
2. Install `WiFiTether16_0.2.4-beta1_rootless-ios15-17.deb` with Sileo or
   Zebra. If the stable tweak is installed, the beta takes its place. Its
   **Route Hotspot Through Wi-Fi** switch starts off on first install.
3. Open **Settings → WiFi Tether 16**, confirm **0.2.4 Beta 1**, and enable the
   switch while the phone is still on Wi-Fi. Turn on Personal Hotspot, then
   connect and trust the computer over USB.
4. Disable the computer's other internet connections. Wait for
   **Active — Wi-Fi → USB**, then load websites or run an IPv4-only HTTPS
   request. Compare the computer's public IPv4 to a known Wi-Fi client's
   public IPv4 on the same network. Record whether they match. The status
   alone verifies the rule, so include the result of the traffic test.
5. Check that traffic still works after two minutes and after one USB reconnect.
   If it stops, collect diagnostics before toggling anything. If the status
   drops or the phone leaves Wi-Fi, unplug USB to avoid cellular fallback.

To stop testing, turn the beta off and unplug USB. If ordinary tethering
behaves unexpectedly, turn Personal Hotspot off and on. You can uninstall the
beta through your package manager. On iOS 16, reinstall the stable package
to go back to it.

## Report a result

Use the [beta report form](https://github.com/malafk/WiFiTether16/issues/new?template=compatibility-beta.yml) with
the following details. Working setups help establish compatibility too.

- iPhone model, full iOS version and build, jailbreak name and version,
  rootless mode, and package version.
- Computer OS and version. Say whether ordinary cellular USB tethering
  worked with the beta switch off.
- Exact steps, actual result, and approximate time of failure with time zone.
  Include whether the phone stayed on Wi-Fi and whether the computer still
  showed the USB network as connected. For a passing test, report whether
  the IPv4 matched and how long it worked.
- Paste **Settings → WiFi Tether 16 → Copy Diagnostics** from the failing
  state. The export includes the device model and OS build, the daemon's
  PID and recent events, and the live route status. It omits IP addresses
  and Wi-Fi network names.
- If the daemon or Settings crashed, open **Settings → Privacy** (iOS 15)
  or **Privacy & Security** → **Analytics & Improvements → Analytics Data**.
  Attach the newest relevant `wifitether16d…ips` or `Preferences…ips` near
  the failure time. If you find a matching `JetsamEvent…ips` that names the
  daemon, include it. A `.txt` extension can help if the issue editor rejects
  the attachment. Review crash files for personal details before posting.
  [Apple's crash log guide](https://developer.apple.com/documentation/xcode/acquiring-crash-reports-and-diagnostic-logs)

If the tweak's Settings page fails to open and you already have local
terminal access on the phone, the daemon log is available at
`/var/mobile/Library/Preferences/com.mal.wifitether16.beta.log`.
It records recent events across daemon restarts. If no log exists, include
the install or launch error and any matching crash report.

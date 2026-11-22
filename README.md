# WiFi Tether 16

**Compatibility Beta 2** targets rootless iOS 15–17 for volunteer testing.
The beta and its iOS 15 and 17 ports are unverified on hardware. See the
[tester guide](BETA-TESTING.md) for setup and crash reporting.

WiFi Tether 16 shares your iPhone's Wi-Fi connection with a computer over USB
Personal Hotspot. It started as a way to get a PC with no Wi-Fi online and to
bring back the Wi-Fi-to-USB feature I used in TetherMe.

The iPhone stays on your existing Wi-Fi network. The computer uses its normal
iPhone USB network adapter.

## Showcase

<p align="center">
  <img src="assets/wifi-tether-16-active.png" alt="WiFi Tether 16 showing an active verified Wi-Fi to USB route" width="390">
</p>

The Settings page reports **Active — Wi-Fi → USB** only after it reads back and
verifies that Personal Hotspot's live NAT route is using the Wi-Fi interface.

## Features

- Routes USB Personal Hotspot traffic through the iPhone's active Wi-Fi link.
- Preserves Apple's USB gadget, DHCP, DNS proxy, and hotspot implementation.
- Detects Wi-Fi by functional interface type instead of assuming a fixed `en0`.
- Verifies the live NAT rule before reporting **Active — Wi-Fi → USB**.
- Restores Apple's original cellular tether route immediately when disabled.
- Provides live interface, route, and diagnostic information in Settings.
- Includes a one-tap diagnostics copier for troubleshooting and bug reports.

## Compatibility

- Rootless Dopamine jailbreak
- iOS 15–17 for this beta
- PreferenceLoader
- USB tethering to macOS, Windows, or Linux

The prior release was hardware-tested on iOS 16.3.1. A user also reported
success on iOS 16.7.16 with Dopamine. That testing applies to those earlier
builds. The beta checks for the required PacketFilter symbols and skips the
rewrite when it finds an unfamiliar cellular rule layout.

Beta 2 adds an experimental USB-sharing startup path with Cellular Data off.
It requests the USB Ethernet function and a sharing service bound to the active
Wi-Fi interface. This path needs hardware confirmation, including on iOS 17.0.3.

## Installation

1. Get the compatibility beta `.deb` from the [prerelease](https://github.com/malafk/WiFiTether16/releases/tag/v0.2.4-beta2).
2. Open it in Sileo or Zebra and install it.
3. Reopen **Settings > WiFi Tether 16**.

A respring is normally unnecessary. The beta starts with a separate,
off-by-default switch. See [how to run and report a beta test](BETA-TESTING.md).

## Usage

1. Join the desired Wi-Fi network on the iPhone.
2. Open **Settings > WiFi Tether 16**.
3. Turn **Cellular Data off** for the beta 2 test.
4. Connect and trust the computer over USB.
5. Enable **Route Hotspot Through Wi-Fi** in the tweak.
6. Wait up to 30 seconds for **Active — Wi-Fi → USB**, then test real traffic.

The Settings page should show:

- **Status:** Active — Wi-Fi → USB
- **NAT Route:** a verified Wi-Fi interface such as `en2`
- **Wi-Fi Uplink:** the iPhone's Wi-Fi address
- **USB Interface:** normally `bridge100 · 172.20.10.1`

No Apply action is required. **Refresh Live Status** only refreshes the display.

## Status meanings

| Status | Meaning |
| --- | --- |
| Disabled | Apple's original tether route is untouched. |
| Starting USB sharing | Enabling USB Ethernet and requesting Wi-Fi sharing. |
| Verifying Wi-Fi route | Corrected rules were submitted and are being read back. |
| Active — Wi-Fi → USB | The live NAT rule was verified on Wi-Fi. |
| Waiting for Wi-Fi | Join Wi-Fi before tethering. |
| Routing error | Open Diagnostics and copy the details for a bug report. |

## Important limitation

If the iPhone leaves Wi-Fi, disconnect USB to avoid Apple's normal cellular
fallback. Reconnect the computer after Wi-Fi is available again. Do not run
TetherMe or another tweak that modifies Personal Hotspot rules at the same time.

## How it works

When there is no active hotspot bridge, beta 2 asks USBDeviceConfig to add
`AppleUSBEthernet`, identifies the corresponding driver interface, and requests
a MobileInternetSharing service with the detected Wi-Fi interface as upstream.
It registers its USB host and enables the driver's link. Turning the tweak off
releases the beta's client, restores link state, and removes a USB function that
the beta added. Each request has a timeout and startup retries are bounded.

When Apple has already created cellular sharing rules, the daemon reads
`internet-sharing/base_v4` and performs one replacement transaction:

1. Cellular `pdp_ip*` interface references are replaced by the detected Wi-Fi
   infrastructure interface.
2. The NAT dynamic address is changed to that Wi-Fi interface.
3. The downstream pass rule is moved from cellular routing table 4 to the main
   routing table.
4. The committed rules are read back and verified before the UI reports Active.

Disabling the tweak restores the exact rule set captured before replacement.
When the tether client disconnects, Apple removes its sharing rules normally.

## Building

Requirements:

- Theos with an iOS 16 SDK
- An arm64-compatible toolchain
- `ldid`

```sh
export THEOS=/path/to/theos
make clean package FINALPACKAGE=1
```

The rootless package is written to `packages/`.

## Troubleshooting

- Confirm the iPhone is still joined to Wi-Fi.
- Confirm normal USB cellular tethering works with the tweak disabled.
- Toggle Personal Hotspot off and on, then reconnect USB.
- Open **Settings > WiFi Tether 16 > Copy Diagnostics** and include the complete
  output in an issue report. Beta 2 adds USB startup stages and replies,
  interface counters, forwarding state, PF layout, and available crash summaries.
- If networking behaves unexpectedly, disable the tweak; the original rule set
  is restored immediately.

## Contributing

Have an iPhone on iOS 15 or 17? Try the [tester guide](BETA-TESTING.md) and
share what happened in the [beta report form](https://github.com/malafk/WiFiTether16/issues/new?template=compatibility-beta.yml).
Reports where everything worked are welcome too. If something breaks, the
guide shows what to collect and where to find the crash report.

Documentation improvements, observations about how Personal Hotspot behaves
on other devices, and pull requests are welcome. Open an issue if you'd like
to discuss a larger change.

## Credits

Developed by **Mal** through live testing and reverse engineering on iOS 16.3.1.

This project is independent and is not affiliated with TetherMe or Apple.

## License

MIT — see [LICENSE](LICENSE).

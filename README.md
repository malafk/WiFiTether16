# WiFi Tether 16

WiFi Tether 16 shares an iPhone's existing Wi-Fi connection with a computer over
USB Personal Hotspot. It is designed for rootless Dopamine users on iOS 16 who
previously relied on TetherMe's Wi-Fi-to-USB routing feature and no longer have a
compatible release.

The tweak does not create a wireless repeater. The iPhone remains connected to
the upstream Wi-Fi network, while the computer connects to the iPhone using its
normal USB network adapter.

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
- iOS 16
- PreferenceLoader
- USB tethering to macOS, Windows, or Linux

The release is hardware-tested on iOS 16.3.1. Other iOS 16 versions may work,
but should be treated as unverified until reported by users.

Personal Hotspot must already work over USB when using cellular data. This tweak
changes the upstream route; it does not enable a carrier-disabled hotspot feature.

## Installation

1. Download the `.deb` from the latest GitHub release.
2. Open it in Sileo or Zebra and install it.
3. Reopen **Settings > WiFi Tether 16**.

A respring is normally unnecessary. The package restarts only the small routing
monitor and Apple's Mobile Internet Sharing daemon during installation.

## Usage

1. Join the desired Wi-Fi network on the iPhone.
2. Open **Settings > WiFi Tether 16**.
3. Enable **Route Hotspot Through Wi-Fi**.
4. Enable **Settings > Personal Hotspot > Allow Others to Join**.
5. Connect and trust the computer over USB.
6. If it was already tethering, disconnect and reconnect USB once.
7. Wait for **Active — Wi-Fi → USB**.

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
| Ready — connect USB | Wi-Fi is available; connect a trusted USB tether client. |
| Verifying Wi-Fi route | Corrected rules were submitted and are being read back. |
| Active — Wi-Fi → USB | The live NAT rule was verified on Wi-Fi. |
| Waiting for Wi-Fi | Join Wi-Fi before tethering. |
| Routing error | Open Diagnostics and copy the details for a bug report. |

## Important limitation

If the iPhone leaves Wi-Fi, disconnect USB to avoid Apple's normal cellular
fallback. Reconnect the computer after Wi-Fi is available again. Do not run
TetherMe or another tweak that modifies Personal Hotspot rules at the same time.

## How it works

Apple continues to create the USB gadget, `bridge100`, DHCP server, and DNS proxy.
Once those are live, the root daemon reads Apple's `internet-sharing/base_v4`
PacketFilter rules and performs one replacement transaction:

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
- Open **Settings > WiFi Tether 16 > Copy Diagnostics** and include the output in
  an issue report.
- If networking behaves unexpectedly, disable the tweak; the original rule set
  is restored immediately.

## Credits

Developed by **Mal** through live testing and reverse engineering on iOS 16.3.1.

This project is independent and is not affiliated with TetherMe or Apple.

## License

MIT — see [LICENSE](LICENSE).

# Changelog

## 0.2.4 Beta 2

- Adds experimental USB-sharing startup with Cellular Data disabled.
- Requests the Apple USB Ethernet function and a Wi-Fi-bound sharing service.
- Discovers the USB driver interface and explicitly enables its link.
- Bounds startup requests, retries, and cleanup to the beta's own session.
- Includes startup replies, interface flags/counters, PF layout, forwarding state,
  package versions, and available crash summaries in Copy Diagnostics.
- Resets the beta switch to off on first beta 2 install.

## 0.2.4 Beta 1

- Experimental rootless iOS 15 and 17 compatibility build with an opt-in switch.
- Checks PacketFilter symbols and the cellular hotspot rule layout before rewriting.
- Copies firmware and daemon events for beta reports and preserves recent events across restarts.

## 0.2.3

- Renamed the package, preferences, and daemon identifiers to `com.mal.wifitether16`.
- Migrates the enabled setting from the earlier package identifier automatically.
- Recovers automatically if Personal Hotspot regenerates cellular rules after a respring.

## 0.2.2

- Redesigned the Settings page with a branded header and live status badge.
- Reorganized controls, connection details, diagnostics, and compatibility info.
- Added instant status notifications and one-tap diagnostic copying.
- Updated all visible authorship to Mal.
- Expanded installation, usage, architecture, and troubleshooting documentation.

## 0.2.1

- Replaced the cellular NAT interface with the functional Wi-Fi interface.
- Corrected the downstream pass rule from cellular routing table 4 to the main table.
- Added live PacketFilter verification before reporting an active route.
- Added safe restoration of Apple's original tethering rule set when disabled.
- Hardware-verified Wi-Fi-to-USB routing on Dopamine/iOS 16.3.1.

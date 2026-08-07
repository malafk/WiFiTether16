# Changelog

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

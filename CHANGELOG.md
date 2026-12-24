# Changelog

## 0.2.4 Beta 7

- Sends initial DHCP replies directly over trusted USB Ethernet to avoid
  the failing broadcast route in #2. Keeps UDP fallbacks on the same adapter.
- Retries failed sends twice and keeps listening for client retransmissions.
  Reports the reply type, delivery method, retries and per-step errors.
- Adds offline tests for error 51, packet checksums, stale leases, disconnects
  and retry cancellation. Cellular-off sharing still needs a device test.

## 0.2.4 Beta 6

- Adds the missing Lockdown permissions for the two live USB flags and
  the tweak's own pairing client. The USB trust requirement is unchanged.
- Reports the running daemon's permissions, the last trust error and its
  type, and failed check count. Preserves iOS error names and numeric codes.
- Tests missing and mismatched permissions, a trusted host and explicit denial.
  The new switch starts off. End-to-end confirmation on iOS 17 is still needed.

## 0.2.4 Beta 5

- Checks the attached host's live iOS trust status and uses the standard
  pairing query when needed. Requires two confirmations on the same USB
  interface before enabling direct mode. Stops it on trust loss or timeout.
- Distinguishes an unattached host, pending approval and query failures.
  The new switch starts off. Pair the computer before enabling it.
- Adds redacted trust diagnostics, USB link readback and DHCP receive counts.
  Keeps current-build events and shortens unrelated old daemon crash reports.
- Adds simulated tests for the #2 trust failure, delayed replies, reconnects,
  revocation, unavailable APIs and diagnostic filtering. End-to-end sharing
  with Cellular Data off still needs device testing.

## 0.2.4 Beta 4

- Uses the system MIG reply port for USB Ethernet setup and teardown. Beta 3
  was killed with `EXC_GUARD / SEND_INVALID_REPLY` on iOS 17.0.3 (#2).
- Pauses interrupted USB configuration requests across daemon restarts.
  Switch off, wait for Disabled, then turn back on to retry. The new switch starts off.
- Reports the USB request outcome, pause state and whether crash reports
  match the running daemon's binary UUID.
- Adds local Mach request/reply tests and a separate-process interruption
  test. Cellular-off tethering still needs confirmation on an iPhone.

## 0.2.4 Beta 3

- Preserves the extra interface-free pass rule in the iOS 17.0.3 layout from #2.
- Tries direct USB IPv4 sharing after an explicit service-start refusal.
- Requires a trusted computer for direct mode, scopes DHCP to USB and checks
  the route before enabling forwarding. Direct mode is hardware-unverified.
- Rejects tunnel interfaces as Wi-Fi and avoids stale route restoration.
- Reports version mismatches, host attachment, trust and DHCP progress.
- Adds offline tests for rule rewriting, USB startup and DHCP. The new switch starts off.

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

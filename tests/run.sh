#!/bin/sh
set -eu
cd "$(dirname "$0")"
scratch=$(mktemp -d)
trap 'rm -f "$scratch/trust" "$scratch/config" "$scratch/usb" "$scratch/rules" "$scratch/lease" "$scratch/delivery" "$scratch/sdk" "$scratch/direct"; rmdir "$scratch"' EXIT
set -- -Wall -Wextra -Werror -fblocks
xcrun clang "$@" -fobjc-arc -fsanitize=address,undefined -framework Foundation -framework Security USBTrustTests.m ../WiFiTetherDaemon/WTUSBTrust.m ../WiFiTetherDaemon/WTTrustAccess.m -o "$scratch/trust"
xcrun clang "$@" -fobjc-arc -framework Foundation USBConfigurationTests.m -o "$scratch/config"
xcrun clang "$@" -fobjc-arc -framework Foundation USBProtocolTests.m -o "$scratch/usb"
xcrun clang "$@" -framework Foundation RulePolicyTests.m -o "$scratch/rules"
xcrun clang "$@" -fsanitize=address,undefined LeaseTests.c -o "$scratch/lease"
xcrun clang "$@" -fsanitize=address,undefined LeaseDeliveryTests.c -o "$scratch/delivery"
xcrun clang "$@" -fsanitize=address,undefined -DWT_TEST_SDK_ABI LeaseDeliveryTests.c -o "$scratch/sdk"
# The iOS PF weak imports are not linked or invoked in this offline daemon test.
xcrun clang "$@" -fobjc-arc -DOS_OBJECT_USE_OBJC=0 -fsanitize=address,undefined -framework Foundation -lresolv -Wl,-undefined,dynamic_lookup DirectUSBTests.m -o "$scratch/direct"
"$scratch/trust"
"$scratch/config"
"$scratch/usb"
"$scratch/rules"
"$scratch/lease"
"$scratch/delivery"
"$scratch/sdk"
"$scratch/direct"

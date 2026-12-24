#!/bin/sh
set -eu
cd "$(dirname "$0")"
scratch=$(mktemp -d)
trap 'rm -f "$scratch/config" "$scratch/usb" "$scratch/rules" "$scratch/lease"; rmdir "$scratch"' EXIT
set -- -Wall -Wextra -Werror -fblocks
xcrun clang "$@" -fobjc-arc -framework Foundation USBConfigurationTests.m -o "$scratch/config"
xcrun clang "$@" -fobjc-arc -framework Foundation USBProtocolTests.m -o "$scratch/usb"
xcrun clang "$@" -framework Foundation RulePolicyTests.m -o "$scratch/rules"
xcrun clang "$@" -fsanitize=address,undefined LeaseTests.c -o "$scratch/lease"
"$scratch/config"
"$scratch/usb"
"$scratch/rules"
"$scratch/lease"

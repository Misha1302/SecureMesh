#!/usr/bin/env bash
# Resolve the target once so a disconnect cannot redirect later ADB commands.
set -euo pipefail
serial=$(adb get-serialno | tr -d '\r')
if [[ ! "$serial" =~ ^emulator-[0-9]+$ ]] ||
   [[ "$(adb -s "$serial" shell getprop ro.kernel.qemu | tr -d '\r')" != 1 ]]; then
  echo 'SecureMesh interop requires a local Android emulator.' >&2
  exit 1
fi
printf '%s\n' "$serial"

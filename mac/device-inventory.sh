#!/bin/bash
#
# device-inventory.sh
# Collects hardware, OS, storage, security, and network details from a Mac and
# appends one row to a CSV inventory, with lifecycle flags.
#
# The CSV columns match the Windows script (windows/Get-DeviceInventory.ps1),
# so Mac and Windows devices can share one file.
#
# Uses only built-in macOS tools. No sudo needed. Works on Intel and Apple Silicon.
# Written for the bash 3.2 that ships with macOS.
#
# Usage:
#   ./device-inventory.sh [-o output.csv] [--low-ram GB] [--low-disk-pct N]
#                         [--min-macos N] [--max-uptime-days N]
#
# Examples:
#   ./device-inventory.sh
#   ./device-inventory.sh -o /Volumes/IT/device-inventory.csv --min-macos 26

set -u

# --- Defaults ---------------------------------------------------------------
OUTPUT="$(pwd)/device-inventory.csv"
LOW_RAM_GB=8
LOW_DISK_PCT=15
MIN_MACOS_MAJOR=15      # Oldest macOS major version you still consider supported
MAX_UPTIME_DAYS=30

usage() {
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    -o|--output)        OUTPUT="$2"; shift 2 ;;
    --low-ram)          LOW_RAM_GB="$2"; shift 2 ;;
    --low-disk-pct)     LOW_DISK_PCT="$2"; shift 2 ;;
    --min-macos)        MIN_MACOS_MAJOR="$2"; shift 2 ;;
    --max-uptime-days)  MAX_UPTIME_DAYS="$2"; shift 2 ;;
    -h|--help)          usage ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "This script is for macOS. On Windows, use windows/Get-DeviceInventory.ps1." >&2
  exit 1
fi

# --- Helpers ----------------------------------------------------------------
# Pull "Key: value" from system_profiler-style text. $1 = text, $2 = key.
field() {
  printf '%s\n' "$1" | sed -n "s/^ *$2: *//p" | head -1
}

# Wrap a value for CSV: double any quotes, then quote the whole field.
csv() {
  printf '"%s"' "$(printf '%s' "$1" | sed 's/"/""/g')"
}

or_unknown() {
  if [ -n "$1" ]; then printf '%s' "$1"; else printf 'Unknown'; fi
}

NOW_EPOCH=$(date +%s)
COLLECTED_AT=$(date "+%Y-%m-%d %H:%M:%S")

# --- Core system info -------------------------------------------------------
HW=$(system_profiler SPHardwareDataType 2>/dev/null)

HOSTNAME_VAL=$(scutil --get ComputerName 2>/dev/null || hostname -s)
MODEL=$(field "$HW" "Model Name")
MODEL_ID=$(field "$HW" "Model Identifier")
SERIAL=$(field "$HW" "Serial Number (system)")

# Apple Silicon reports "Chip"; Intel reports "Processor Name"
CPU=$(field "$HW" "Chip")
[ -z "$CPU" ] && CPU=$(field "$HW" "Processor Name")
CORES=$(field "$HW" "Total Number of Cores" | awk '{print $1}')
RAM_GB=$(field "$HW" "Memory" | awk '{ if ($2 == "TB") print $1*1024; else print $1 }')

OS_NAME=$(sw_vers -productName 2>/dev/null)
OS_VERSION=$(sw_vers -productVersion 2>/dev/null)
OS_BUILD=$(sw_vers -buildVersion 2>/dev/null)
OS_MAJOR=$(printf '%s' "$OS_VERSION" | cut -d. -f1)

# --- Storage ----------------------------------------------------------------
# On modern macOS, user data lives on the Data volume; free space is shared
# across the APFS container, so this reflects what's actually available.
DATA_VOL="/System/Volumes/Data"
[ -d "$DATA_VOL" ] || DATA_VOL="/"
read -r DISK_SIZE_GB DISK_FREE_GB DISK_FREE_PCT <<EOF
$(df -k "$DATA_VOL" | awk 'NR==2 { size=$2; avail=$4;
    printf "%d %d %d", size/1048576, avail/1048576, (size > 0 ? avail*100/size : 0) }')
EOF

DISKINFO=$(diskutil info / 2>/dev/null)
SOLID=$(field "$DISKINFO" "Solid State")
case "$SOLID" in
  Yes) DISK_TYPE="SSD" ;;
  No)  DISK_TYPE="HDD" ;;
  *)   DISK_TYPE="Unknown" ;;
esac

SMART=$(field "$DISKINFO" "SMART Status")
if [ -z "$SMART" ] || [ "$SMART" = "Not Supported" ]; then
  SMART=$(field "$(diskutil info disk0 2>/dev/null)" "SMART Status")
fi
case "$SMART" in
  Verified)  DISK_HEALTH="Healthy" ;;
  "")        DISK_HEALTH="Unknown" ;;
  *)         DISK_HEALTH="$SMART" ;;
esac

# --- Security ---------------------------------------------------------------
FV=$(fdesetup status 2>/dev/null | head -1)
case "$FV" in
  *"is On"*)  ENCRYPTION="FileVault On" ;;
  *"is Off"*) ENCRYPTION="FileVault Off" ;;
  *)          ENCRYPTION="Unknown" ;;
esac

# --- Battery ----------------------------------------------------------------
POWER=$(system_profiler SPPowerDataType 2>/dev/null)
BATTERY_HEALTH="N/A"
if printf '%s' "$POWER" | grep -q "Cycle Count"; then
  MAX_CAP=$(field "$POWER" "Maximum Capacity")
  CONDITION=$(field "$POWER" "Condition")
  CYCLES=$(field "$POWER" "Cycle Count")
  if [ -n "$MAX_CAP" ]; then
    BATTERY_HEALTH="$MAX_CAP"
  else
    BATTERY_HEALTH=$(or_unknown "$CONDITION")
  fi
  [ -n "$CYCLES" ] && BATTERY_HEALTH="$BATTERY_HEALTH ($CYCLES cycles)"
fi

# --- Uptime -----------------------------------------------------------------
BOOT_EPOCH=$(sysctl -n kern.boottime 2>/dev/null | sed -n 's/^{ *sec = \([0-9]*\),.*/\1/p')
if [ -n "$BOOT_EPOCH" ]; then
  LAST_BOOT=$(date -r "$BOOT_EPOCH" "+%Y-%m-%d %H:%M:%S")
  UPTIME_DAYS=$(awk -v n="$NOW_EPOCH" -v b="$BOOT_EPOCH" 'BEGIN { printf "%.1f", (n-b)/86400 }')
else
  LAST_BOOT="Unknown"; UPTIME_DAYS=""
fi

# --- Network (interface with the default route) -----------------------------
IFACE=$(route -n get default 2>/dev/null | awk '/interface:/ {print $2}')
IP=""; MAC=""
if [ -n "$IFACE" ]; then
  IP=$(ipconfig getifaddr "$IFACE" 2>/dev/null)
  MAC=$(ifconfig "$IFACE" 2>/dev/null | awk '/ether/ {print $2; exit}')
fi

CURRENT_USER=$(stat -f%Su /dev/console 2>/dev/null)

# --- Lifecycle flags --------------------------------------------------------
FLAGS=""
add_flag() { if [ -z "$FLAGS" ]; then FLAGS="$1"; else FLAGS="$FLAGS;$1"; fi; }

[ -n "$RAM_GB" ] && [ "${RAM_GB%.*}" -lt "$LOW_RAM_GB" ] && add_flag "LOW_RAM"
[ "$DISK_FREE_PCT" -lt "$LOW_DISK_PCT" ] && add_flag "LOW_DISK"
[ "$DISK_HEALTH" != "Healthy" ] && [ "$DISK_HEALTH" != "Unknown" ] && add_flag "DISK_HEALTH"
[ "$ENCRYPTION" = "FileVault Off" ] && add_flag "NOT_ENCRYPTED"
case "$BATTERY_HEALTH" in
  [0-9]*%*)
    PCT=${BATTERY_HEALTH%%%*}
    [ "$PCT" -lt 80 ] && add_flag "BATTERY_WORN" ;;
  "Service"*|"Replace"*)
    add_flag "BATTERY_WORN" ;;
esac
[ -n "$OS_MAJOR" ] && [ "$OS_MAJOR" -lt "$MIN_MACOS_MAJOR" ] && add_flag "OS_UNSUPPORTED"
if [ -n "$UPTIME_DAYS" ] && [ "${UPTIME_DAYS%.*}" -ge "$MAX_UPTIME_DAYS" ]; then
  add_flag "LONG_UPTIME"
fi
# OLD_HARDWARE isn't set on Macs: macOS doesn't expose a manufacture or firmware
# date. Track Mac age from purchase records instead (see README).

# --- Write ------------------------------------------------------------------
HEADER='"CollectedAt","Hostname","Platform","Manufacturer","Model","ModelIdentifier","SerialNumber","OSName","OSVersion","OSBuild","CPU","CPUCores","RAMGB","DiskSizeGB","DiskFreeGB","DiskFreePct","DiskType","DiskHealth","Encryption","BatteryHealth","LastBoot","UptimeDays","CurrentUser","IPAddress","MACAddress","FirmwareDate","FirmwareAgeYears","Flags"'

mkdir -p "$(dirname "$OUTPUT")"
if [ ! -s "$OUTPUT" ]; then
  printf '%s\n' "$HEADER" > "$OUTPUT"
fi

ROW="$(csv "$COLLECTED_AT"),$(csv "$HOSTNAME_VAL"),$(csv "macOS"),$(csv "Apple"),\
$(csv "$(or_unknown "$MODEL")"),$(csv "$(or_unknown "$MODEL_ID")"),$(csv "$(or_unknown "$SERIAL")"),\
$(csv "$OS_NAME"),$(csv "$OS_VERSION"),$(csv "$OS_BUILD"),$(csv "$(or_unknown "$CPU")"),$(csv "$CORES"),\
$(csv "$RAM_GB"),$(csv "$DISK_SIZE_GB"),$(csv "$DISK_FREE_GB"),$(csv "$DISK_FREE_PCT"),\
$(csv "$DISK_TYPE"),$(csv "$DISK_HEALTH"),$(csv "$ENCRYPTION"),$(csv "$BATTERY_HEALTH"),\
$(csv "$LAST_BOOT"),$(csv "$UPTIME_DAYS"),$(csv "$(or_unknown "$CURRENT_USER")"),\
$(csv "$(or_unknown "$IP")"),$(csv "$(or_unknown "$MAC")"),$(csv ""),$(csv ""),$(csv "$FLAGS")"

printf '%s\n' "$ROW" >> "$OUTPUT"

# --- Console summary --------------------------------------------------------
echo ""
echo "Device inventory: $HOSTNAME_VAL"
echo "  Apple $MODEL ($MODEL_ID)  |  S/N $SERIAL"
echo "  $OS_NAME $OS_VERSION (build $OS_BUILD)"
echo "  $CPU  |  $RAM_GB GB RAM"
echo "  Disk: $DISK_SIZE_GB GB $DISK_TYPE, $DISK_FREE_PCT% free, health $DISK_HEALTH"
echo "  $ENCRYPTION  |  Battery: $BATTERY_HEALTH  |  Up $UPTIME_DAYS days"
if [ -n "$FLAGS" ]; then
  echo "  Flags: $FLAGS"
else
  echo "  Flags: none"
fi
echo "  Saved to: $OUTPUT"
echo ""

#!/bin/bash
#
# IT Health Kit collector for macOS.
# Checks hardware, storage, security, updates, admin accounts, screen lock, and
# most-used apps, then writes <hostname>-<id>.json to the output folder.
#
# Uses only built-in macOS tools. No sudo needed. Intel and Apple Silicon.
# Written for the bash 3.2 that ships with macOS.
#
# Usage:
#   ./health-check.sh [-o OUTPUT_DIR] [--config FILE] [--only a,b] [--skip a,b] [--quiet]
#
# Checks: storage battery uptime network encryption firewall antivirus updates
#         admins screenlock apps
#
# Examples:
#   ./health-check.sh -o /Volumes/IT/health-data
#   ./health-check.sh --only firewall,encryption,updates

set -u
VERSION="1.1.0"
MODULES="storage battery uptime network encryption firewall antivirus updates admins screenlock apps"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

OUTPUT_DIR="$(pwd)/health-data"
CONFIG=""
ONLY=""
SKIP=""
QUIET=0

usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    -o|--output-dir) OUTPUT_DIR="$2"; shift 2 ;;
    --config)        CONFIG="$2"; shift 2 ;;
    --only)          ONLY="$2"; shift 2 ;;
    --skip)          SKIP="$2"; shift 2 ;;
    -q|--quiet)      QUIET=1; shift ;;
    -h|--help)       usage ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "This collector is for macOS. Use collectors/linux or collectors/windows instead." >&2
  exit 1
fi

# --- Configuration ----------------------------------------------------------
CFG_storage=1; CFG_battery=1; CFG_uptime=1; CFG_network=1; CFG_encryption=1; CFG_firewall=1
CFG_antivirus=1; CFG_updates=1; CFG_admins=1; CFG_screenlock=1; CFG_apps=1
CFG_low_ram_gb=8; CFG_low_disk_pct=15; CFG_refresh_years=4; CFG_max_uptime_days=30; CFG_min_macos=15
CFG_max_pending_updates=0; CFG_max_days_since_update=45; CFG_max_admins=2; CFG_max_lock_minutes=15; CFG_top_apps=10
KNOWN_KEYS=" $MODULES low_ram_gb low_disk_pct refresh_years max_uptime_days min_macos max_pending_updates max_days_since_update max_admins max_lock_minutes top_apps "

CONFIG_FILE=""
for c in "$CONFIG" "$OUTPUT_DIR/checks.conf" "$SCRIPT_DIR/checks.conf" "$SCRIPT_DIR/../checks.conf"; do
  if [ -n "$c" ] && [ -f "$c" ]; then CONFIG_FILE="$c"; break; fi
done
if [ -n "$CONFIG_FILE" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    key=$(printf '%s' "${line%%=*}" | tr -d ' \t\r')
    val=$(printf '%s' "${line#*=}" | tr -d ' \t\r')
    case "$line" in *=*) ;; *) continue ;; esac
    case "$KNOWN_KEYS" in *" $key "*) ;; *) continue ;; esac
    case "$val" in ''|*[!0-9-]*) continue ;; esac
    printf -v "CFG_$key" '%s' "$val"
  done < "$CONFIG_FILE"
fi
if [ -n "$ONLY" ]; then
  for m in $MODULES; do
    case ",$ONLY," in *",$m,"*) printf -v "CFG_$m" '1' ;; *) printf -v "CFG_$m" '0' ;; esac
  done
fi
if [ -n "$SKIP" ]; then
  for m in $MODULES; do
    case ",$SKIP," in *",$m,"*) printf -v "CFG_$m" '0' ;; esac
  done
fi
on() { eval "[ \"\${CFG_$1}\" = 1 ]"; }

# --- JSON helpers -----------------------------------------------------------
js() {   # JSON string, or null when empty
  if [ -z "$1" ]; then printf 'null'; return; fi
  printf '"%s"' "$(printf '%s' "$1" | tr '\n\r\t' '   ' | tr -d '\000-\037' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
}
jn() {   # JSON number, or null
  case "$1" in ''|*[!0-9.-]*|*.*.*) printf 'null' ;; *) printf '%s' "$1" ;; esac
}
jb() {   # JSON boolean from 1/0, or null
  case "$1" in 1) printf 'true' ;; 0) printf 'false' ;; *) printf 'null' ;; esac
}
field() { printf '%s\n' "$1" | sed -n "s/^ *$2: *//p" | head -1; }
iso_now() { date "+%Y-%m-%dT%H:%M:%S%z" | sed 's/\([+-][0-9][0-9]\)\([0-9][0-9]\)$/\1:\2/'; }
iso_epoch() { date -r "$1" "+%Y-%m-%dT%H:%M:%S%z" | sed 's/\([+-][0-9][0-9]\)\([0-9][0-9]\)$/\1:\2/'; }

FLAGS=""
add_flag() { if [ -z "$FLAGS" ]; then FLAGS="\"$1\""; else FLAGS="$FLAGS,\"$1\""; fi; }
CHECKS=""
ran() { if [ -z "$CHECKS" ]; then CHECKS="\"$1\""; else CHECKS="$CHECKS,\"$1\""; fi; }
SECTIONS=""
section() { SECTIONS="$SECTIONS,
  \"$1\": $2"; }
SECURITY=""
sec() { if [ -z "$SECURITY" ]; then SECURITY="\"$1\": $2"; else SECURITY="$SECURITY, \"$1\": $2"; fi; }

NOW_EPOCH=$(date +%s)

# --- Identity, OS, hardware (always on) -------------------------------------
HW=$(system_profiler SPHardwareDataType 2>/dev/null)
HOSTNAME_VAL=$(scutil --get ComputerName 2>/dev/null || hostname -s)
MODEL=$(field "$HW" "Model Name")
MODEL_ID=$(field "$HW" "Model Identifier")
SERIAL=$(field "$HW" "Serial Number (system)")
# Short ID that stays the same between runs, so two Macs with the same name get separate files
DEVICE_ID=""
ID_SOURCE=$(field "$HW" "Hardware UUID"); [ -z "$ID_SOURCE" ] && ID_SOURCE="$SERIAL"
[ -n "$ID_SOURCE" ] && DEVICE_ID=$(printf '%s' "$ID_SOURCE" | shasum -a 256 | cut -c1-8)
CPU=$(field "$HW" "Chip"); [ -z "$CPU" ] && CPU=$(field "$HW" "Processor Name")
CORES=$(field "$HW" "Total Number of Cores" | awk '{print $1}')
RAM_GB=$(field "$HW" "Memory" | awk '{ if ($2 == "TB") print $1*1024; else print $1 }')
OS_NAME=$(sw_vers -productName 2>/dev/null)
OS_VERSION=$(sw_vers -productVersion 2>/dev/null)
OS_BUILD=$(sw_vers -buildVersion 2>/dev/null)
OS_MAJOR=$(printf '%s' "$OS_VERSION" | cut -d. -f1)
CURRENT_USER=$(stat -f%Su /dev/console 2>/dev/null)

[ -n "$RAM_GB" ] && [ "${RAM_GB%.*}" -lt "$CFG_low_ram_gb" ] && add_flag LOW_RAM
[ -n "$OS_MAJOR" ] && [ "$OS_MAJOR" -lt "$CFG_min_macos" ] && add_flag OS_UNSUPPORTED
# OLD_HARDWARE isn't set on Macs: macOS doesn't expose a manufacture or firmware date.

section device "{ \"id\": $(js "$DEVICE_ID"), \"hostname\": $(js "$HOSTNAME_VAL"), \"manufacturer\": \"Apple\", \"model\": $(js "$MODEL"), \"modelIdentifier\": $(js "$MODEL_ID"), \"serialNumber\": $(js "$SERIAL") }"
section os "{ \"name\": $(js "$OS_NAME"), \"version\": $(js "$OS_VERSION"), \"build\": $(js "$OS_BUILD") }"
section hardware "{ \"cpu\": $(js "$CPU"), \"cpuCores\": $(jn "$CORES"), \"ramGB\": $(jn "$RAM_GB"), \"firmwareDate\": null, \"firmwareAgeYears\": null }"
section user "{ \"current\": $(js "$CURRENT_USER") }"

# --- Storage ----------------------------------------------------------------
if on storage; then
  ran storage
  DATA_VOL="/System/Volumes/Data"; [ -d "$DATA_VOL" ] || DATA_VOL="/"
  read -r SIZE_GB FREE_GB FREE_PCT <<EOF
$(df -k "$DATA_VOL" | awk 'NR==2 { s=$2; a=$4; printf "%d %d %d", s/1048576, a/1048576, (s > 0 ? a*100/s : 0) }')
EOF
  DISKINFO=$(diskutil info / 2>/dev/null)
  case "$(field "$DISKINFO" "Solid State")" in Yes) DTYPE="SSD" ;; No) DTYPE="HDD" ;; *) DTYPE="" ;; esac
  SMART=$(field "$DISKINFO" "SMART Status")
  if [ -z "$SMART" ] || [ "$SMART" = "Not Supported" ]; then SMART=$(field "$(diskutil info disk0 2>/dev/null)" "SMART Status"); fi
  case "$SMART" in Verified) DHEALTH="Healthy" ;; "") DHEALTH="" ;; *) DHEALTH="$SMART" ;; esac
  section storage "{ \"sizeGB\": $(jn "$SIZE_GB"), \"freeGB\": $(jn "$FREE_GB"), \"freePct\": $(jn "$FREE_PCT"), \"type\": $(js "$DTYPE"), \"health\": $(js "$DHEALTH") }"
  [ -n "$FREE_PCT" ] && [ "$FREE_PCT" -lt "$CFG_low_disk_pct" ] && add_flag LOW_DISK
  [ -n "$DHEALTH" ] && [ "$DHEALTH" != "Healthy" ] && add_flag DISK_HEALTH
fi

# --- Battery ----------------------------------------------------------------
if on battery; then
  ran battery
  POWER=$(system_profiler SPPowerDataType 2>/dev/null)
  if printf '%s' "$POWER" | grep -q "Cycle Count"; then
    BAT_PCT=$(field "$POWER" "Maximum Capacity" | tr -d '%')
    BAT_CYCLES=$(field "$POWER" "Cycle Count")
    BAT_COND=$(field "$POWER" "Condition")
    section battery "{ \"present\": true, \"healthPct\": $(jn "$BAT_PCT"), \"cycles\": $(jn "$BAT_CYCLES"), \"condition\": $(js "$BAT_COND") }"
    if [ -n "$BAT_PCT" ] && [ "$BAT_PCT" -lt 80 ] 2>/dev/null; then add_flag BATTERY_WORN
    else case "$BAT_COND" in Service*|Replace*) add_flag BATTERY_WORN ;; esac; fi
  else
    section battery "{ \"present\": false, \"healthPct\": null, \"cycles\": null, \"condition\": null }"
  fi
fi

# --- Uptime -----------------------------------------------------------------
if on uptime; then
  ran uptime
  BOOT=$(sysctl -n kern.boottime 2>/dev/null | sed -n 's/^{ *sec = \([0-9]*\),.*/\1/p')
  if [ -n "$BOOT" ]; then
    UP_DAYS=$(awk -v n="$NOW_EPOCH" -v b="$BOOT" 'BEGIN { printf "%.1f", (n-b)/86400 }')
    section uptime "{ \"lastBoot\": $(js "$(iso_epoch "$BOOT")"), \"days\": $(jn "$UP_DAYS") }"
    [ "${UP_DAYS%.*}" -ge "$CFG_max_uptime_days" ] && add_flag LONG_UPTIME
  else
    section uptime "{ \"lastBoot\": null, \"days\": null }"
  fi
fi

# --- Network ----------------------------------------------------------------
if on network; then
  ran network
  IFACE=$(route -n get default 2>/dev/null | awk '/interface:/ {print $2}')
  IP=""; MAC=""
  if [ -n "$IFACE" ]; then
    IP=$(ipconfig getifaddr "$IFACE" 2>/dev/null)
    MAC=$(ifconfig "$IFACE" 2>/dev/null | awk '/ether/ {print $2; exit}')
  fi
  section network "{ \"ip\": $(js "$IP"), \"mac\": $(js "$MAC") }"
fi

# --- Encryption (FileVault) -------------------------------------------------
if on encryption; then
  ran encryption
  case "$(fdesetup status 2>/dev/null | head -1)" in
    *"is On"*)  ENC=1; ENC_D="On" ;;
    *"is Off"*) ENC=0; ENC_D="Off" ;;
    *"progress"*|*"Encryption in"*) ENC=1; ENC_D="Encrypting" ;;
    *) ENC=""; ENC_D="Unknown" ;;
  esac
  sec encryption "{ \"enabled\": $(jb "$ENC"), \"method\": \"FileVault\", \"detail\": $(js "$ENC_D") }"
  [ "$ENC" = 0 ] && add_flag NOT_ENCRYPTED
fi

# --- Firewall ---------------------------------------------------------------
if on firewall; then
  ran firewall
  FW_OUT=$("${IHK_SOCKETFILTERFW:-/usr/libexec/ApplicationFirewall/socketfilterfw}" --getglobalstate 2>/dev/null)
  case "$FW_OUT" in
    *"State = 0"*|*disabled*) FW=0; FW_D="macOS firewall off" ;;
    *"State = 1"*|*"State = 2"*|*enabled*) FW=1; FW_D="macOS firewall on" ;;
    *) FW=""; FW_D="Unknown" ;;
  esac
  sec firewall "{ \"enabled\": $(jb "$FW"), \"detail\": $(js "$FW_D") }"
  [ "$FW" = 0 ] && add_flag FIREWALL_OFF
fi

# --- Antivirus (XProtect + Gatekeeper, plus common third-party tools) --------
if on antivirus; then
  ran antivirus
  PRODUCTS=""
  # macOS 15+ uses the copy in /var/protected; the older location can lag behind it.
  # Earlier versions only have the /Library/Apple copy.
  XP_PLIST="${IHK_XPROTECT_NEW:-/var/protected/xprotect/XProtect.bundle}/Contents/Info.plist"
  XP_VER=$(defaults read "$XP_PLIST" CFBundleShortVersionString 2>/dev/null)
  if [ -z "$XP_VER" ]; then
    XP_PLIST="/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist"
    XP_VER=$(defaults read "$XP_PLIST" CFBundleShortVersionString 2>/dev/null)
  fi
  XP_AGE=""
  if [ -n "$XP_VER" ]; then
    PRODUCTS="$(js "XProtect $XP_VER (built-in)")"
    XP_MTIME=$(stat -f %m "$XP_PLIST" 2>/dev/null)
    [ -n "$XP_MTIME" ] && XP_AGE=$(( (NOW_EPOCH - XP_MTIME) / 86400 ))
  fi
  for app in "Malwarebytes" "Sophos Endpoint" "CrowdStrike Falcon" "SentinelOne" "Bitdefender Endpoint Security Tools" "Norton 360" "Intego VirusBarrier" "Microsoft Defender"; do
    if [ -d "${IHK_APP_ROOT:-/Applications}/$app.app" ]; then
      if [ -z "$PRODUCTS" ]; then PRODUCTS="$(js "$app")"; else PRODUCTS="$PRODUCTS, $(js "$app")"; fi
    fi
  done
  GK=$(spctl --status 2>/dev/null)
  case "$GK" in *enabled*) GK_ON=1 ;; *disabled*) GK_ON=0 ;; *) GK_ON="" ;; esac
  if [ -n "$XP_VER" ] && [ "$GK_ON" != 0 ]; then AV=1; elif [ "$GK_ON" = 0 ]; then AV=0; else AV=""; fi
  # XProtect updates silently in the background; treat definitions older than 60 days as stale
  if [ -n "$XP_AGE" ]; then [ "$XP_AGE" -le 60 ] && AV_CUR=1 || AV_CUR=0; else AV_CUR=""; fi
  sec antivirus "{ \"enabled\": $(jb "$AV"), \"upToDate\": $(jb "$AV_CUR"), \"products\": [${PRODUCTS}], \"gatekeeper\": $(jb "$GK_ON") }"
  [ "$AV" = 0 ] && add_flag AV_OFF
  [ "$AV" = 1 ] && [ "$AV_CUR" = 0 ] && add_flag AV_OUTDATED
fi

# --- Screen lock and auto-login ---------------------------------------------
if on screenlock; then
  ran screenlock
  # Lock delay after screen saver / display sleep
  SL=$(sysadminctl -screenLock status 2>&1)
  case "$SL" in
    *"is off"*)        LOCK_DELAY="" ;;
    *immediate*)       LOCK_DELAY=0 ;;
    *"delay is"*)      LOCK_DELAY=$(printf '%s' "$SL" | sed -n 's/.*delay is \([0-9]*\) seconds.*/\1/p') ;;
    *)                 LOCK_DELAY="unknown" ;;
  esac
  SS_IDLE=$(defaults -currentHost read com.apple.screensaver idleTime 2>/dev/null)
  DISP_SLEEP=$(pmset -g 2>/dev/null | awk '$1 == "displaysleep" {print $2; exit}')
  IDLE=""
  [ -n "$SS_IDLE" ] && [ "$SS_IDLE" -gt 0 ] 2>/dev/null && IDLE=$SS_IDLE
  if [ -n "$DISP_SLEEP" ] && [ "$DISP_SLEEP" -gt 0 ] 2>/dev/null; then
    D=$(( DISP_SLEEP * 60 )); if [ -z "$IDLE" ] || [ "$D" -lt "$IDLE" ]; then IDLE=$D; fi
  fi
  if [ "$LOCK_DELAY" = "unknown" ]; then
    LOCK=""; LOCK_MIN=""; LOCK_SRC="Couldn't read lock setting"
  elif [ -z "$LOCK_DELAY" ] || [ -z "$IDLE" ]; then
    LOCK=0; LOCK_MIN=""; LOCK_SRC="None found"
  else
    LOCK=1; LOCK_MIN=$(( (IDLE + LOCK_DELAY + 59) / 60 )); LOCK_SRC="Screen saver or display sleep, then password"
  fi
  sec screenLock "{ \"enabled\": $(jb "$LOCK"), \"timeoutMinutes\": $(jn "$LOCK_MIN"), \"source\": $(js "$LOCK_SRC") }"
  AUTO_USER=$(defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null)
  if [ -n "$AUTO_USER" ]; then AUTO=1; else AUTO=0; fi
  sec autoLogin "{ \"enabled\": $(jb "$AUTO") }"
  [ "$LOCK" = 0 ] && add_flag NO_SCREEN_LOCK
  [ "$LOCK" = 1 ] && [ "$LOCK_MIN" -gt "$CFG_max_lock_minutes" ] && add_flag SCREEN_LOCK_SLOW
  [ "$AUTO" = 1 ] && add_flag AUTO_LOGIN
fi

[ -n "$SECURITY" ] && section security "{ $SECURITY }"

# --- Updates ----------------------------------------------------------------
if on updates; then
  ran updates
  SU=$(softwareupdate -l 2>&1)
  case "$SU" in
    *"No new software available"*) PENDING=0 ;;
    *"Label:"*) PENDING=$(printf '%s\n' "$SU" | grep -c 'Label:') ;;
    *) PENDING="" ;;
  esac
  # Newest macOS or security update in the install history. The file also lists apps and
  # background data files, so its modified date says nothing about OS updates.
  HIST="/Library/Receipts/InstallHistory.plist"
  LAST_ISO=$(plutil -convert xml1 -o - "$HIST" 2>/dev/null | awk '
    /<key>date<\/key>/        { getline; gsub(/.*<date>|<\/date>.*/, ""); d = $0 }
    /<key>displayName<\/key>/ { getline; gsub(/.*<string>|<\/string>.*/, ""); n = $0 }
    /<\/dict>/ {
      if (n ~ /^(macOS|Security Update|Rapid Security Response|Background Security)/ && n !~ /SDK|Simulator|Platform/ && d > last) last = d
      d = ""; n = ""
    }
    END { print last }')
  LAST_TS=""
  [ -n "$LAST_ISO" ] && LAST_TS=$(date -j -u -f "%Y-%m-%dT%H:%M:%SZ" "$LAST_ISO" "+%s" 2>/dev/null)
  if [ -n "$LAST_TS" ]; then
    LAST_DATE=$(date -r "$LAST_TS" "+%Y-%m-%d"); SINCE=$(( (NOW_EPOCH - LAST_TS) / 86400 ))
  else LAST_DATE=""; SINCE=""; fi
  section updates "{ \"pendingCount\": $(jn "$PENDING"), \"lastInstalled\": $(js "$LAST_DATE"), \"daysSinceUpdate\": $(jn "$SINCE") }"
  [ -n "$PENDING" ] && [ "$PENDING" -gt "$CFG_max_pending_updates" ] && add_flag UPDATES_PENDING
  # Apple can go weeks between releases, so an old date is fine when nothing is waiting
  [ -n "$SINCE" ] && [ "$SINCE" -gt "$CFG_max_days_since_update" ] && [ "$PENDING" != 0 ] && add_flag UPDATES_STALE
fi

# --- Admin accounts ---------------------------------------------------------
if on admins; then
  ran admins
  MEMBERS=$(dscl . -read /Groups/admin GroupMembership 2>/dev/null | sed 's/^GroupMembership: *//')
  ACCTS=""; COUNT=0
  for u in $MEMBERS; do
    [ "$u" = "root" ] && continue
    COUNT=$((COUNT + 1))
    if [ -z "$ACCTS" ]; then ACCTS="$(js "$u")"; else ACCTS="$ACCTS, $(js "$u")"; fi
  done
  section admins "{ \"count\": $COUNT, \"accounts\": [${ACCTS}] }"
  [ "$COUNT" -gt "$CFG_max_admins" ] && add_flag TOO_MANY_ADMINS
fi

# --- Top apps (Spotlight launch counts) -------------------------------------
if on apps; then
  ran apps
  TMP_APPS=$(mktemp -t ihk-apps.XXXXXX)
  APP_DIRS="${IHK_APP_DIRS:-/Applications /Applications/Utilities /System/Applications}"
  for dir in $APP_DIRS; do for app in "$dir"/*.app; do
    [ -d "$app" ] || continue
    USES=$(mdls -raw -name kMDItemUseCount "$app" 2>/dev/null)
    LAST=$(mdls -raw -name kMDItemLastUsedDate "$app" 2>/dev/null)
    case "$USES" in ''|'(null)'|*[!0-9]*) USES=0 ;; esac
    case "$LAST" in ''|'(null)') LAST="" ;; *) LAST=$(printf '%s' "$LAST" | cut -c1-10) ;; esac
    [ "$USES" -gt 0 ] || [ -n "$LAST" ] || continue
    NAME=$(basename "$app" .app)
    printf '%s\t%s\t%s\n' "$USES" "${LAST:-0000-00-00}" "$NAME" >> "$TMP_APPS"
  done; done
  APPS=""
  while IFS="$(printf '\t')" read -r USES LAST NAME; do
    [ -z "$NAME" ] && continue
    [ "$LAST" = "0000-00-00" ] && LAST=""
    ITEM="{ \"name\": $(js "$NAME"), \"uses\": $(jn "$USES"), \"lastUsed\": $(js "$LAST") }"
    if [ -z "$APPS" ]; then APPS="$ITEM"; else APPS="$APPS, $ITEM"; fi
  done <<EOF
$(sort -t "$(printf '\t')" -k1,1nr -k2,2r "$TMP_APPS" | head -n "$CFG_top_apps")
EOF
  rm -f "$TMP_APPS"
  if [ -n "$APPS" ]; then METHOD="macOS Spotlight launch counts"; else METHOD="Unavailable (Spotlight indexing may be off)"; fi
  section topApps "{ \"method\": $(js "$METHOD"), \"apps\": [${APPS}] }"
fi

# --- Write ------------------------------------------------------------------
mkdir -p "$OUTPUT_DIR"
SAFE_NAME=$(printf '%s' "$HOSTNAME_VAL" | sed 's/[^A-Za-z0-9._-]/_/g')
OUT_FILE="$OUTPUT_DIR/$SAFE_NAME${DEVICE_ID:+-$DEVICE_ID}.json"
TMP_OUT="$OUT_FILE.tmp.$$"
{
  printf '{\n  "schema": 1,\n  "collector": { "name": "it-health-kit", "version": "%s", "platform": "macos" },\n' "$VERSION"
  printf '  "collectedAt": %s,\n  "checksRun": [%s]' "$(js "$(iso_now)")" "$CHECKS"
  printf '%s,\n  "flags": [%s]\n}\n' "$SECTIONS" "$FLAGS"
} > "$TMP_OUT" && mv "$TMP_OUT" "$OUT_FILE"

if [ "$QUIET" = 0 ]; then
  echo ""
  echo "IT Health Check: $HOSTNAME_VAL"
  echo "  Apple $MODEL ($MODEL_ID)  |  S/N $SERIAL"
  echo "  $OS_NAME $OS_VERSION (build $OS_BUILD)  |  $RAM_GB GB RAM"
  echo "  Checks run: $(printf '%s' "$CHECKS" | tr -d '"' | sed 's/,/, /g')"
  if [ -n "$FLAGS" ]; then echo "  Flags: $(printf '%s' "$FLAGS" | tr -d '"' | sed 's/,/, /g')"; else echo "  Flags: none"; fi
  echo "  Saved to: $OUT_FILE"
  echo ""
fi

#!/usr/bin/env bash
#
# IT Health Kit collector for Linux.
# Checks hardware, storage, security, updates, admin accounts, screen lock, and
# most-used apps, then writes <hostname>-<id>.json to the output folder.
#
# Works on Debian/Ubuntu, Fedora/RHEL, Arch, openSUSE, and most systemd distros.
# Runs without root; a few values (serial number, disk health) need sudo.
# Run it as the desktop user (not root) for accurate screen-lock and app results.
#
# Usage:
#   ./health-check.sh [-o OUTPUT_DIR] [--config FILE] [--only a,b] [--skip a,b] [--quiet]
#
# Checks: storage battery uptime network encryption firewall antivirus updates
#         admins screenlock apps
#
# Examples:
#   ./health-check.sh -o /mnt/it-share/health-data
#   ./health-check.sh --skip updates,apps

set -u
VERSION="1.1.0"
MODULES="storage battery uptime network encryption firewall antivirus updates admins screenlock apps"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

OUTPUT_DIR="$(pwd)/health-data"
CONFIG=""; ONLY=""; SKIP=""; QUIET=0

usage() { sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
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

if [ "$(uname -s)" != "Linux" ]; then
  echo "This collector is for Linux. Use collectors/mac or collectors/windows instead." >&2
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
    case "$line" in *=*) ;; *) continue ;; esac
    key=$(printf '%s' "${line%%=*}" | tr -d ' \t\r')
    val=$(printf '%s' "${line#*=}" | tr -d ' \t\r')
    case "$KNOWN_KEYS" in *" $key "*) ;; *) continue ;; esac
    case "$val" in ''|*[!0-9-]*) continue ;; esac
    printf -v "CFG_$key" '%s' "$val"
  done < "$CONFIG_FILE"
fi
if [ -n "$ONLY" ]; then
  for m in $MODULES; do case ",$ONLY," in *",$m,"*) printf -v "CFG_$m" '1' ;; *) printf -v "CFG_$m" '0' ;; esac; done
fi
if [ -n "$SKIP" ]; then
  for m in $MODULES; do case ",$SKIP," in *",$m,"*) printf -v "CFG_$m" '0' ;; esac; done
fi
on() { local v="CFG_$1"; [ "${!v}" = 1 ]; }
has() { command -v "$1" >/dev/null 2>&1; }

# --- JSON helpers -----------------------------------------------------------
js() {
  if [ -z "$1" ]; then printf 'null'; return; fi
  printf '"%s"' "$(printf '%s' "$1" | tr '\n\r\t' '   ' | tr -d '\000-\037' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
}
jn() { case "$1" in ''|*[!0-9.-]*|*.*.*) printf 'null' ;; *) printf '%s' "$1" ;; esac; }
jb() { case "$1" in 1) printf 'true' ;; 0) printf 'false' ;; *) printf 'null' ;; esac; }
iso() { date "$@" "+%Y-%m-%dT%H:%M:%S%z" | sed 's/\([+-][0-9][0-9]\)\([0-9][0-9]\)$/\1:\2/'; }
readf() { [ -r "$1" ] && tr -d '\n' < "$1" 2>/dev/null | sed 's/^ *//; s/ *$//'; }

FLAGS=""; add_flag() { FLAGS="${FLAGS:+$FLAGS,}\"$1\""; }
CHECKS=""; ran() { CHECKS="${CHECKS:+$CHECKS,}\"$1\""; }
SECTIONS=""; section() { SECTIONS="$SECTIONS,
  \"$1\": $2"; }
SECURITY=""; sec() { SECURITY="${SECURITY:+$SECURITY, }\"$1\": $2"; }

NOW_EPOCH=$(date +%s)
DESKTOP_USER="${SUDO_USER:-$(id -un)}"
DESKTOP=""
for p in gnome-shell plasmashell xfce4-session cinnamon mate-session budgie-wm lxqt-session; do
  if pgrep -x "$p" >/dev/null 2>&1; then DESKTOP="$p"; break; fi
done

# --- Identity, OS, hardware (always on) -------------------------------------
DMI=/sys/class/dmi/id
HOSTNAME_VAL=$(hostname 2>/dev/null || cat /etc/hostname 2>/dev/null)
VENDOR=$(readf $DMI/sys_vendor)
MODEL=$(readf $DMI/product_version)
case "$MODEL" in ''|"None"|"Not Specified"|"To be filled"*|"System Version"|0*) MODEL=$(readf $DMI/product_name) ;; esac
MODEL_ID=$(readf $DMI/product_name)
SERIAL=$(readf $DMI/product_serial)
[ -z "$SERIAL" ] && [ -e $DMI/product_serial ] && SERIAL="Unknown (needs sudo)"
# Short ID that stays the same between runs (with or without sudo), so two computers with
# the same name get separate files. Hashed because machine-id shouldn't be shared as is.
DEVICE_ID=""
MACHINE_ID=$(readf /etc/machine-id)
[ -n "$MACHINE_ID" ] && DEVICE_ID=$(printf '%s' "it-health-kit:$MACHINE_ID" | sha256sum | cut -c1-8)
BIOS_DATE_RAW=$(readf $DMI/bios_date)   # MM/DD/YYYY
FW_DATE=""; FW_AGE=""
if printf '%s' "$BIOS_DATE_RAW" | grep -Eq '^[0-9]{2}/[0-9]{2}/[0-9]{4}$'; then
  FW_DATE="${BIOS_DATE_RAW:6:4}-${BIOS_DATE_RAW:0:2}-${BIOS_DATE_RAW:3:2}"
  FW_EPOCH=$(date -d "$FW_DATE" +%s 2>/dev/null)
  [ -n "$FW_EPOCH" ] && FW_AGE=$(awk -v n="$NOW_EPOCH" -v f="$FW_EPOCH" 'BEGIN { printf "%.1f", (n-f)/31557600 }')
fi

OS_NAME=""; OS_VERSION=""
if [ -r /etc/os-release ]; then
  OS_NAME=$(. /etc/os-release; printf '%s' "${NAME:-Linux}")
  OS_VERSION=$(. /etc/os-release; printf '%s' "${VERSION_ID:-${BUILD_ID:-}}")
fi
OS_BUILD=$(uname -r)
CPU=$(awk -F': *' '/^model name/ {print $2; exit}' /proc/cpuinfo 2>/dev/null)
[ -z "$CPU" ] && has lscpu && CPU=$(lscpu | awk -F': *' '/^Model name/ {print $2; exit}')
CORES=$(nproc 2>/dev/null)
RAM_GB=$(awk '/^MemTotal/ { printf "%d", ($2/1048576)+0.5 }' /proc/meminfo)
CURRENT_USER=$(who 2>/dev/null | awk '$2 ~ /^(:|tty|seat)/ {print $1; exit}')
[ -z "$CURRENT_USER" ] && CURRENT_USER=$(who 2>/dev/null | awk 'NR==1 {print $1}')
[ -z "$CURRENT_USER" ] && CURRENT_USER="$DESKTOP_USER"

[ -n "$RAM_GB" ] && [ "$RAM_GB" -lt "$CFG_low_ram_gb" ] && add_flag LOW_RAM
[ -n "$FW_AGE" ] && [ "${FW_AGE%.*}" -ge "$CFG_refresh_years" ] && add_flag OLD_HARDWARE
# Distro end-of-life varies too much to hard-code; watch UPDATES_STALE instead.

section device "{ \"id\": $(js "$DEVICE_ID"), \"hostname\": $(js "$HOSTNAME_VAL"), \"manufacturer\": $(js "$VENDOR"), \"model\": $(js "$MODEL"), \"modelIdentifier\": $(js "$MODEL_ID"), \"serialNumber\": $(js "$SERIAL") }"
section os "{ \"name\": $(js "$OS_NAME"), \"version\": $(js "$OS_VERSION"), \"build\": $(js "$OS_BUILD") }"
section hardware "{ \"cpu\": $(js "$CPU"), \"cpuCores\": $(jn "$CORES"), \"ramGB\": $(jn "$RAM_GB"), \"firmwareDate\": $(js "$FW_DATE"), \"firmwareAgeYears\": $(jn "$FW_AGE") }"
section user "{ \"current\": $(js "$CURRENT_USER") }"

ROOT_SRC=$(findmnt -no SOURCE / 2>/dev/null)

# --- Storage ----------------------------------------------------------------
if on storage; then
  ran storage
  read -r SIZE_GB FREE_GB FREE_PCT < <(df -kP / | awk 'NR==2 { s=$2; a=$4; printf "%d %d %d", s/1048576, a/1048576, (s > 0 ? a*100/s : 0) }')
  DTYPE=""; DHEALTH=""
  if has lsblk && [ -n "$ROOT_SRC" ]; then
    DISK=$(lsblk -nso NAME,TYPE "$ROOT_SRC" 2>/dev/null | awk '$2=="disk" {print $1}' | tr -cd 'A-Za-z0-9\n' | tail -1)
    if [ -n "$DISK" ] && [ -r "/sys/block/$DISK/queue/rotational" ]; then
      case "$(cat /sys/block/$DISK/queue/rotational)" in 0) DTYPE="SSD" ;; 1) DTYPE="HDD" ;; esac
    fi
    if [ -n "$DISK" ] && has smartctl && [ "$(id -u)" = 0 ]; then
      case "$(smartctl -H "/dev/$DISK" 2>/dev/null)" in
        *PASSED*|*": OK"*) DHEALTH="Healthy" ;;
        *FAILED*) DHEALTH="Failing" ;;
      esac
    fi
  fi
  section storage "{ \"sizeGB\": $(jn "$SIZE_GB"), \"freeGB\": $(jn "$FREE_GB"), \"freePct\": $(jn "$FREE_PCT"), \"type\": $(js "$DTYPE"), \"health\": $(js "$DHEALTH") }"
  [ -n "$FREE_PCT" ] && [ "$FREE_PCT" -lt "$CFG_low_disk_pct" ] && add_flag LOW_DISK
  [ -n "$DHEALTH" ] && [ "$DHEALTH" != "Healthy" ] && add_flag DISK_HEALTH
fi

# --- Battery ----------------------------------------------------------------
if on battery; then
  ran battery
  BAT=$(ls -d /sys/class/power_supply/BAT* 2>/dev/null | head -1)
  if [ -n "$BAT" ]; then
    FULL=$(readf "$BAT/energy_full"); DESIGN=$(readf "$BAT/energy_full_design")
    [ -z "$FULL" ] && FULL=$(readf "$BAT/charge_full") && DESIGN=$(readf "$BAT/charge_full_design")
    BPCT=""; [ -n "$FULL" ] && [ -n "$DESIGN" ] && [ "$DESIGN" -gt 0 ] && BPCT=$(( FULL * 100 / DESIGN ))
    BCYC=$(readf "$BAT/cycle_count"); [ "$BCYC" = 0 ] && BCYC=""
    section battery "{ \"present\": true, \"healthPct\": $(jn "$BPCT"), \"cycles\": $(jn "$BCYC"), \"condition\": $(js "$(readf "$BAT/health")") }"
    [ -n "$BPCT" ] && [ "$BPCT" -lt 80 ] && add_flag BATTERY_WORN
  else
    section battery "{ \"present\": false, \"healthPct\": null, \"cycles\": null, \"condition\": null }"
  fi
fi

# --- Uptime -----------------------------------------------------------------
if on uptime; then
  ran uptime
  UP_SEC=$(awk '{print int($1)}' /proc/uptime)
  UP_DAYS=$(awk -v s="$UP_SEC" 'BEGIN { printf "%.1f", s/86400 }')
  section uptime "{ \"lastBoot\": $(js "$(iso -d "@$((NOW_EPOCH - UP_SEC))")"), \"days\": $(jn "$UP_DAYS") }"
  [ "${UP_DAYS%.*}" -ge "$CFG_max_uptime_days" ] && add_flag LONG_UPTIME
fi

# --- Network ----------------------------------------------------------------
if on network; then
  ran network
  IP=""; MAC=""
  if has ip; then
    ROUTE=$(ip -4 route get 1.1.1.1 2>/dev/null | head -1)
    IFACE=$(printf '%s' "$ROUTE" | sed -n 's/.* dev \([^ ]*\).*/\1/p')
    IP=$(printf '%s' "$ROUTE" | sed -n 's/.* src \([^ ]*\).*/\1/p')
    [ -n "$IFACE" ] && MAC=$(readf "/sys/class/net/$IFACE/address")
  fi
  section network "{ \"ip\": $(js "$IP"), \"mac\": $(js "$MAC") }"
fi

# --- Encryption (LUKS / dm-crypt) -------------------------------------------
if on encryption; then
  ran encryption
  ENC=""; ENC_D="Unknown"
  if has lsblk && [ -n "$ROOT_SRC" ]; then
    if lsblk -nso TYPE "$ROOT_SRC" 2>/dev/null | grep -qx crypt; then ENC=1; ENC_D="Root disk encrypted (LUKS)"
    else ENC=0; ENC_D="Root disk not encrypted"; fi
  fi
  sec encryption "{ \"enabled\": $(jb "$ENC"), \"method\": \"LUKS\", \"detail\": $(js "$ENC_D") }"
  [ "$ENC" = 0 ] && add_flag NOT_ENCRYPTED
fi

# --- Firewall ---------------------------------------------------------------
svc_active() { has systemctl && [ "$(systemctl is-active "$1" 2>/dev/null)" = active ]; }
if on firewall; then
  ran firewall
  FW=""; FW_D="Unknown"
  if svc_active firewalld; then FW=1; FW_D="firewalld active"
  elif [ -r /etc/ufw/ufw.conf ] && grep -qi '^ENABLED=yes' /etc/ufw/ufw.conf; then FW=1; FW_D="ufw enabled"
  elif svc_active nftables && has nft && [ -n "$(nft list ruleset 2>/dev/null | grep -m1 hook)" ]; then FW=1; FW_D="nftables rules loaded"
  elif svc_active nftables; then FW=1; FW_D="nftables service active"
  elif has systemctl; then FW=0; FW_D="No active firewall (ufw, firewalld, nftables)"
  fi
  sec firewall "{ \"enabled\": $(jb "$FW"), \"detail\": $(js "$FW_D") }"
  [ "$FW" = 0 ] && add_flag FIREWALL_OFF
fi

# --- Antivirus (optional on Linux; reported, never flagged) ------------------
if on antivirus; then
  ran antivirus
  PRODUCTS=""; AV=0
  for s in clamav-daemon clamd@scan clamd falcon-sensor sentinelone mdatp sophos-spl; do
    if svc_active "$s"; then AV=1; PRODUCTS="${PRODUCTS:+$PRODUCTS, }$(js "$s")"; fi
  done
  AV_CUR=""
  if [ "$AV" = 1 ]; then
    DB=$(ls -t /var/lib/clamav/daily.c[lv]d 2>/dev/null | head -1)
    if [ -n "$DB" ]; then AGE=$(( (NOW_EPOCH - $(stat -c %Y "$DB")) / 86400 )); [ "$AGE" -le 7 ] && AV_CUR=1 || AV_CUR=0; fi
  fi
  sec antivirus "{ \"enabled\": $(jb "$AV"), \"upToDate\": $(jb "$AV_CUR"), \"products\": [${PRODUCTS}], \"note\": \"Antivirus is optional on Linux; not flagged\" }"
fi

# --- Screen lock and auto-login ---------------------------------------------
as_user() {
  # Read desktop settings as the logged-in user, even when run with sudo
  if [ "$(id -u)" = 0 ] && [ -n "${SUDO_USER:-}" ] && has sudo; then
    sudo -u "$SUDO_USER" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u "$SUDO_USER")/bus" "$@" 2>/dev/null
  else "$@" 2>/dev/null; fi
}
if on screenlock; then
  ran screenlock
  LOCK=""; LOCK_MIN=""; LOCK_SRC="No desktop session found"
  if [ -z "$DESKTOP" ]; then
    :   # Headless/server: nothing to lock, so nothing to flag
  elif [ "$DESKTOP" = gnome-shell ] || [ "$DESKTOP" = cinnamon ] || [ "$DESKTOP" = budgie-wm ]; then
    if has gsettings && as_user gsettings get org.gnome.desktop.screensaver lock-enabled >/dev/null; then
    LE=$(as_user gsettings get org.gnome.desktop.screensaver lock-enabled)
    IDLE=$(as_user gsettings get org.gnome.desktop.session idle-delay | awk '{print $NF}')
    LD=$(as_user gsettings get org.gnome.desktop.screensaver lock-delay | awk '{print $NF}')
    if [ "$LE" = "true" ] && [ -n "$IDLE" ] && [ "$IDLE" -gt 0 ] 2>/dev/null; then
      LOCK=1; LOCK_MIN=$(( (IDLE + ${LD:-0} + 59) / 60 )); LOCK_SRC="GNOME screen lock"
    else LOCK=0; LOCK_SRC="GNOME screen lock off"; fi
    fi
  elif [ "$DESKTOP" = plasmashell ] && { has kreadconfig5 || has kreadconfig6; }; then
    KR=$(command -v kreadconfig6 || command -v kreadconfig5)
    AUTOLOCK=$(as_user "$KR" --file kscreenlockerrc --group Daemon --key Autolock)
    TIMEOUT=$(as_user "$KR" --file kscreenlockerrc --group Daemon --key Timeout)
    if [ "$AUTOLOCK" != "false" ]; then LOCK=1; LOCK_MIN="${TIMEOUT:-5}"; LOCK_SRC="KDE screen locker"
    else LOCK=0; LOCK_SRC="KDE screen locker off"; fi
  else
    LOCK_SRC="Desktop ($DESKTOP) not supported yet"
  fi
  sec screenLock "{ \"enabled\": $(jb "$LOCK"), \"timeoutMinutes\": $(jn "$LOCK_MIN"), \"source\": $(js "$LOCK_SRC") }"

  AUTO=0
  for f in /etc/gdm3/custom.conf /etc/gdm/custom.conf; do
    [ -r "$f" ] && grep -Eiq '^\s*AutomaticLoginEnable\s*=\s*true' "$f" && AUTO=1
  done
  for f in /etc/lightdm/lightdm.conf /etc/lightdm/lightdm.conf.d/*.conf; do
    [ -r "$f" ] && grep -Eq '^\s*autologin-user\s*=\s*\S' "$f" && AUTO=1
  done
  for f in /etc/sddm.conf /etc/sddm.conf.d/*.conf; do
    [ -r "$f" ] && awk '/^\[Autologin\]/{a=1;next} /^\[/{a=0} a && /^User=.+/' "$f" | grep -q . && AUTO=1
  done
  sec autoLogin "{ \"enabled\": $(jb "$AUTO") }"
  [ "$LOCK" = 0 ] && add_flag NO_SCREEN_LOCK
  [ "$LOCK" = 1 ] && [ -n "$LOCK_MIN" ] && [ "$LOCK_MIN" -gt "$CFG_max_lock_minutes" ] && add_flag SCREEN_LOCK_SLOW
  [ "$AUTO" = 1 ] && add_flag AUTO_LOGIN
fi

[ -n "$SECURITY" ] && section security "{ $SECURITY }"

# --- Updates ----------------------------------------------------------------
if on updates; then
  ran updates
  PENDING=""; LAST_TS=""
  if has apt; then
    PENDING=$(apt list --upgradable 2>/dev/null | grep -c 'upgradable from')
    for f in /var/log/apt/history.log /var/log/dpkg.log /var/lib/dpkg/status; do [ -r "$f" ] && LAST_TS=$(stat -c %Y "$f") && break; done
  elif has dnf; then
    PENDING=$(dnf -q check-update 2>/dev/null | grep -cE '^[A-Za-z0-9_.+-]+\.(x86_64|aarch64|noarch|i686)\s')
    LAST_TS=$(rpm -qa --last 2>/dev/null | head -1 | sed 's/^[^ ]* *//' | xargs -I{} date -d "{}" +%s 2>/dev/null)
  elif has pacman; then
    if has checkupdates; then PENDING=$(checkupdates 2>/dev/null | wc -l | tr -d ' '); fi
    [ -r /var/log/pacman.log ] && LAST_TS=$(stat -c %Y /var/log/pacman.log)
  elif has zypper; then
    PENDING=$(zypper -q lu 2>/dev/null | grep -c '^v ')
    [ -r /var/log/zypp/history ] && LAST_TS=$(stat -c %Y /var/log/zypp/history)
  fi
  LAST_DATE=""; SINCE=""
  if [ -n "$LAST_TS" ]; then LAST_DATE=$(date -d "@$LAST_TS" +%Y-%m-%d); SINCE=$(( (NOW_EPOCH - LAST_TS) / 86400 )); fi
  section updates "{ \"pendingCount\": $(jn "$PENDING"), \"lastInstalled\": $(js "$LAST_DATE"), \"daysSinceUpdate\": $(jn "$SINCE") }"
  [ -n "$PENDING" ] && [ "$PENDING" -gt "$CFG_max_pending_updates" ] && add_flag UPDATES_PENDING
  [ -n "$SINCE" ] && [ "$SINCE" -gt "$CFG_max_days_since_update" ] && add_flag UPDATES_STALE
fi

# --- Admin accounts (sudo / wheel / admin groups) ---------------------------
if on admins; then
  ran admins
  NAMES=$(for g in sudo wheel admin; do getent group "$g" 2>/dev/null | cut -d: -f4 | tr ',' '\n'; done | grep -v '^$' | sort -u)
  ACCTS=""; COUNT=0
  for u in $NAMES; do COUNT=$((COUNT + 1)); ACCTS="${ACCTS:+$ACCTS, }$(js "$u")"; done
  section admins "{ \"count\": $COUNT, \"accounts\": [${ACCTS}] }"
  [ "$COUNT" -gt "$CFG_max_admins" ] && add_flag TOO_MANY_ADMINS
fi

# --- Top apps ---------------------------------------------------------------
if on apps; then
  ran apps
  APPS=""; METHOD=""
  USER_HOME=$(getent passwd "$DESKTOP_USER" | cut -d: -f6)
  STATE="${USER_HOME:-$HOME}/.local/share/gnome-shell/application_state"
  if [ -r "$STATE" ]; then
    # GNOME keeps a usage score per app: <application id="firefox.desktop" score="123" last-seen="1700000000"/>
    METHOD="GNOME usage scores"
    while IFS="$(printf '\t')" read -r SCORE SEEN ID; do
      [ -z "$ID" ] && continue
      NAME=""
      for d in /usr/share/applications /var/lib/flatpak/exports/share/applications "$USER_HOME/.local/share/applications" /var/lib/snapd/desktop/applications; do
        [ -r "$d/$ID" ] && NAME=$(sed -n 's/^Name=//p' "$d/$ID" | head -1) && break
      done
      [ -z "$NAME" ] && NAME="${ID%.desktop}"
      LAST=""; [ -n "$SEEN" ] && [ "$SEEN" -gt 0 ] 2>/dev/null && LAST=$(date -d "@$SEEN" +%Y-%m-%d)
      APPS="${APPS:+$APPS, }{ \"name\": $(js "$NAME"), \"uses\": $(jn "$SCORE"), \"lastUsed\": $(js "$LAST") }"
    done < <(grep -o '<application [^>]*>' "$STATE" \
      | sed -n 's/.*id="\([^"]*\)".*score="\([0-9]*\)".*last-seen="\([0-9]*\)".*/\2\t\3\t\1/p' \
      | sort -t "$(printf '\t')" -k1,1nr | head -n "$CFG_top_apps")
  fi
  if [ -z "$APPS" ] && [ -z "$DESKTOP" ]; then
    METHOD="Unavailable (no desktop session)"
  elif [ -z "$APPS" ] && [ "$DESKTOP_USER" = root ]; then
    METHOD="Unavailable (run as the desktop user, not root)"
  elif [ -z "$APPS" ]; then
    # Fallback: the desktop user's running programs, ranked by CPU time
    METHOD="Running programs by CPU time (no usage history on this desktop)"
    while read -r SECS NAME; do
      [ -z "$NAME" ] && continue
      APPS="${APPS:+$APPS, }{ \"name\": $(js "$NAME"), \"uses\": null, \"cpuMinutes\": $(jn "$((SECS / 60))"), \"lastUsed\": null }"
    done < <(ps -u "$DESKTOP_USER" -o times=,comm= 2>/dev/null \
      | awk '$2 !~ /^(systemd|dbus|pipewire|wireplumber|pulseaudio|gvfs|at-spi|xdg-|gnome-keyring|ibus|ps|awk|sort|head|bash|zsh|sh|sshd|health-check|ksmserver|kded)/ { t[$2]+=$1 } END { for (n in t) printf "%d %s\n", t[n], n }' \
      | sort -k1,1nr | head -n "$CFG_top_apps")
  fi
  section topApps "{ \"method\": $(js "$METHOD"), \"apps\": [${APPS}] }"
fi

# --- Write ------------------------------------------------------------------
mkdir -p "$OUTPUT_DIR"
SAFE_NAME=$(printf '%s' "$HOSTNAME_VAL" | sed 's/[^A-Za-z0-9._-]/_/g')
OUT_FILE="$OUTPUT_DIR/$SAFE_NAME${DEVICE_ID:+-$DEVICE_ID}.json"
TMP_OUT="$OUT_FILE.tmp.$$"
{
  printf '{\n  "schema": 1,\n  "collector": { "name": "it-health-kit", "version": "%s", "platform": "linux" },\n' "$VERSION"
  printf '  "collectedAt": %s,\n  "checksRun": [%s]' "$(js "$(iso)")" "$CHECKS"
  printf '%s,\n  "flags": [%s]\n}\n' "$SECTIONS" "$FLAGS"
} > "$TMP_OUT" && mv "$TMP_OUT" "$OUT_FILE"

if [ "$QUIET" = 0 ]; then
  echo ""
  echo "IT Health Check: $HOSTNAME_VAL"
  echo "  $VENDOR $MODEL  |  S/N ${SERIAL:-Unknown}"
  echo "  $OS_NAME $OS_VERSION (kernel $OS_BUILD)  |  $RAM_GB GB RAM"
  echo "  Checks run: $(printf '%s' "$CHECKS" | tr -d '"' | sed 's/,/, /g')"
  if [ -n "$FLAGS" ]; then echo "  Flags: $(printf '%s' "$FLAGS" | tr -d '"' | sed 's/,/, /g')"; else echo "  Flags: none"; fi
  echo "  Saved to: $OUT_FILE"
  echo ""
fi

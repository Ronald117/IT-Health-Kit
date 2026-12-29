#!/bin/bash
# Runs the macOS collector on a non-Mac machine by faking macOS commands.
# Usage: tests/mock-mac.sh healthy|problems OUTPUT_DIR [extra collector args]
set -u
SCENARIO="${1:-healthy}"; OUT="${2:-./health-data}"; shift 2 || true
HERE="$(cd "$(dirname "$0")" && pwd)"
MOCK=$(mktemp -d)
trap 'rm -rf "$MOCK"' EXIT
BAD=0; [ "$SCENARIO" = problems ] && BAD=1

mk() { printf '#!/bin/bash\n%s\n' "$2" > "$MOCK/$1"; chmod +x "$MOCK/$1"; }

mk uname 'echo Darwin'
if [ $BAD = 1 ]; then
  mk scutil 'echo "Conference iMac"'
  HWMODEL='iMac'; HWID='iMac19,1'; HWCPU='      Processor Name: 6-Core Intel Core i5'; HWMEM='8 GB'; OSV='13.7.4'
else
  mk scutil 'echo "Design MacBook"'
  HWMODEL='MacBook Pro'; HWID='Mac15,6'; HWCPU='      Chip: Apple M3 Pro'; HWMEM='18 GB'; OSV='26.2'
fi
mk system_profiler "if [ \"\$1\" = SPHardwareDataType ]; then cat <<'X'
Hardware:
    Hardware Overview:
      Model Name: $HWMODEL
      Model Identifier: $HWID
$HWCPU
      Total Number of Cores: 11 (5 performance and 6 efficiency)
      Memory: $HWMEM
      Serial Number (system): EXAMPLE003
      Hardware UUID: ${MOCK_UUID:-00000000-0000-0000-0000-000000000003}
X
elif [ $BAD = 0 ]; then printf 'Power:\n      Health Information:\n          Cycle Count: 212\n          Condition: Normal\n          Maximum Capacity: 91%%\n'
else echo 'Power:'; fi"
mk sw_vers "case \"\$1\" in -productName) echo macOS;; -productVersion) echo $OSV;; -buildVersion) echo 25C56;; esac"
mk diskutil "printf '   Solid State:  Yes\n   SMART Status:  Verified\n'"
mk df "printf 'Filesystem 1024-blocks Used Available Capacity Mounted\n/dev/disk3s5 1000000000 $( [ $BAD = 1 ] && echo '890000000 110000000' || echo '400000000 600000000') 40%% /\n'"
mk fdesetup "$( [ $BAD = 1 ] && echo 'echo "FileVault is Off."' || echo 'echo "FileVault is On."')"
mk sysctl "echo \"{ sec = \$(( \$(/bin/date +%s) - 86400*$( [ $BAD = 1 ] && echo 49 || echo 7) )), usec = 0 } Mon Jan  1 00:00:00 2026\""
# BSD-style date: -r EPOCH, and -j -u -f FORMAT VALUE +OUT
mk date 'if [ "$1" = -j ]; then exec /bin/date -u -d "$5" "$6"; fi; if [ "$1" = -r ]; then shift; e=$1; shift; exec /bin/date -d "@$e" "$@"; fi; exec /bin/date "$@"'
mk route 'echo "  interface: en0"'
mk ipconfig 'echo 10.0.0.44'
mk ifconfig 'echo "	ether a1:b2:c3:d4:e5:f6"'
# Install history: one OS update, then a newer app and a newer background data file
OS_UPD=$(/bin/date -u -d "$( [ $BAD = 1 ] && echo 90 || echo 5) days ago" +%Y-%m-%dT%H:%M:%SZ); TODAY=$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)
hist() { printf '<dict>\n\t<key>date</key>\n\t<date>%s</date>\n\t<key>displayName</key>\n\t<string>%s</string>\n\t<key>packageIdentifiers</key>\n\t<array>\n\t\t<string>x</string>\n\t</array>\n</dict>\n' "$1" "$2"; }
{ hist "$OS_UPD" "macOS $OSV"; hist "$TODAY" "Slack"; hist "$TODAY" "XProtectPlistConfigData"; } > "$MOCK/history.xml"
mk plutil "cat '$MOCK/history.xml'"
# XProtect: the old copy is always out of date; the new one is current unless the scenario is "problems"
mk stat "if [ \"\$1\" = -f%Su ]; then echo alee; elif [ \"\$2\" = %m ]; then case \"\$3\" in /mock-new/*) d=$( [ $BAD = 1 ] && echo 90 || echo 5);; *) d=200;; esac; echo \$(( \$(/bin/date +%s) - 86400*d )); fi"
mk socketfilterfw "$( [ $BAD = 1 ] && echo 'echo "Firewall is disabled. (State = 0)"' || echo 'echo "Firewall is enabled. (State = 1)"')"
mk defaults "case \"\$*\" in *XProtect*) echo 5300;; *screensaver*) echo 600;; *autoLoginUser*) $( [ $BAD = 1 ] && echo 'echo conference' || echo 'exit 1');; *) exit 1;; esac"
mk spctl 'echo "assessments enabled"'
mk sysadminctl "$( [ $BAD = 1 ] && echo 'echo "screenLock is off" >&2' || echo 'echo "screenLock delay is 5 seconds" >&2')"
mk pmset "printf ' displaysleep         10\n sleep                1\n'"
mk softwareupdate "$( [ $BAD = 1 ] && echo 'printf "Software Update Tool\n* Label: macOS Ventura 13.7.5\n* Label: Safari 18.3\n"' || echo 'echo "No new software available."')"
mk dscl "echo 'GroupMembership: root alee $( [ $BAD = 1 ] && echo 'conference intern bob')'"
mk mdls 'case "$*" in *UseCount*Safari*) echo 340;; *UseCount*Slack*) echo 290;; *UseCount*Photoshop*) echo 120;; *UseCount*Mail*) echo 80;; *UseCount*) echo "(null)";; *LastUsed*Safari*|*LastUsed*Slack*) echo "2026-12-19 14:02:11 +0000";; *LastUsed*Mail*) echo "2026-12-01 09:00:00 +0000";; *) echo "(null)";; esac'

APPDIR="$MOCK/Applications"; mkdir -p "$APPDIR/Safari.app" "$APPDIR/Slack.app" "$APPDIR/Adobe Photoshop 2026.app" "$APPDIR/Mail.app" "$APPDIR/Chess.app" "$APPDIR/Malwarebytes.app"

PATH="$MOCK:$PATH" IHK_XPROTECT_NEW=/mock-new/XProtect.bundle IHK_SOCKETFILTERFW="$MOCK/socketfilterfw" IHK_APP_DIRS="$APPDIR" IHK_APP_ROOT="$APPDIR" \
  bash "$HERE/../collectors/mac/health-check.sh" -o "$OUT" "$@"

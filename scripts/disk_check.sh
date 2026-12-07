#!/usr/bin/env bash
#
# disk_check.sh - monitor disk space and inode usage with warning/critical
#                 thresholds. Exit codes follow the Nagios convention, so the
#                 script can be used from cron, CI or a monitoring system.
#
#   exit 0 = OK, 1 = WARNING, 2 = CRITICAL

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$SCRIPT_DIR/../lib/common.sh"

readonly VERSION="1.0.0"

WARN=80
CRIT=90
CHECK_INODES=1
QUIET=0
TOP_PATH=""
TOP_N=5
CHECK_PATHS=()
EXCLUDE_TYPES=(tmpfs devtmpfs squashfs overlay efivarfs)
STATUS=0

usage() {
    cat <<EOF
Usage: ${0##*/} [options]

Options:
  -w, --warn PCT       Warning threshold in percent (default: 80)
  -c, --crit PCT       Critical threshold in percent (default: 90)
  -p, --path PATH      Check only the filesystem containing PATH (repeatable)
  -x, --exclude TYPE   Additional filesystem type to ignore (repeatable)
  -I, --no-inodes      Do not check inode usage
  -d, --top-dirs PATH  Also list the largest entries inside PATH
  -n, --top-n N        Number of entries for --top-dirs (default: 5)
  -q, --quiet          Print only filesystems that are not OK
  -h, --help           Show this help
  -V, --version        Show version

Examples:
  ${0##*/}
  ${0##*/} -w 70 -c 85 -d /var
  ${0##*/} -q -p / -p /home || echo "disk problem!"

Exit codes: 0 OK, 1 WARNING, 2 CRITICAL, 64 usage error.
EOF
}

parse_args() {
    while (( $# )); do
        case "$1" in
            -w|--warn)     need_arg "$1" "$#"; WARN="$2";    shift 2 ;;
            -c|--crit)     need_arg "$1" "$#"; CRIT="$2";    shift 2 ;;
            -p|--path)     need_arg "$1" "$#"; CHECK_PATHS+=("$2"); shift 2 ;;
            -x|--exclude)  need_arg "$1" "$#"; EXCLUDE_TYPES+=("$2"); shift 2 ;;
            -d|--top-dirs) need_arg "$1" "$#"; TOP_PATH="$2"; shift 2 ;;
            -n|--top-n)    need_arg "$1" "$#"; TOP_N="$2";   shift 2 ;;
            -I|--no-inodes) CHECK_INODES=0; shift ;;
            -q|--quiet)    QUIET=1; shift ;;
            -h|--help)     usage; exit 0 ;;
            -V|--version)  echo "$VERSION"; exit 0 ;;
            *)             usage >&2; die "Unknown option: $1" 64 ;;
        esac
    done

    if ! is_uint "$WARN" || ! is_uint "$CRIT" || (( WARN > CRIT || CRIT > 100 )); then
        die "Thresholds must be integers with 0 <= warn <= crit <= 100" 64
    fi
    if ! is_uint "$TOP_N" || (( TOP_N < 1 )); then die "--top-n must be a positive integer" 64; fi
}

# level_for PCT -> 0 (OK), 1 (WARN), 2 (CRIT)
level_for() {
    local pct=$1
    if   (( pct >= CRIT )); then echo 2
    elif (( pct >= WARN )); then echo 1
    else echo 0
    fi
}

raise_status() { if (( $1 > STATUS )); then STATUS=$1; fi; }

colored_label() {
    local text color
    case $1 in
        2) text='CRIT'; color=$C_RED ;;
        1) text='WARN'; color=$C_YELLOW ;;
        *) text='OK  '; color=$C_GREEN ;;
    esac
    printf '%s%s%s' "$color" "$text" "$C_RESET"
}

# make_bar PCT -> [#######-------------]
make_bar() {
    local pct=$1 width=20 filled bar pad
    filled=$(( pct * width / 100 ))
    if (( filled > width )); then filled=$width; fi
    printf -v bar '%*s' "$filled" ''; bar=${bar// /#}
    printf -v pad '%*s' "$(( width - filled ))" ''; pad=${pad// /-}
    printf '[%s%s]' "$bar" "$pad"
}

report_space() {
    local args=(-h "--output=source,fstype,size,used,avail,pcent,target")
    local t
    if (( ${#CHECK_PATHS[@]} )); then
        args+=(-- "${CHECK_PATHS[@]}")
    else
        for t in "${EXCLUDE_TYPES[@]}"; do args+=(-x "$t"); done
    fi

    (( QUIET )) || {
        printf '%s%-26s %-7s %6s %6s %6s %5s  %-22s %-5s %s%s\n' "$C_BOLD" \
            Filesystem Type Size Used Avail 'Use%' Usage Stat 'Mounted on' "$C_RESET"
    }

    local src fstype size used avail pcent target pct lvl
    while read -r src fstype size used avail pcent target; do
        [[ $pcent == *% ]] || continue
        pct=${pcent%\%}
        lvl=$(level_for "$pct")
        raise_status "$lvl"
        (( QUIET && lvl == 0 )) && continue
        printf '%-26s %-7s %6s %6s %6s %5s  %-22s %s %s\n' \
            "${src:0:26}" "$fstype" "$size" "$used" "$avail" "$pcent" \
            "$(make_bar "$pct")" "$(colored_label "$lvl")" "$target"
    done < <(df "${args[@]}" 2>/dev/null | tail -n +2)
}

report_inodes() {
    local args=("--output=source,ipcent,target")
    local t
    if (( ${#CHECK_PATHS[@]} )); then
        args+=(-- "${CHECK_PATHS[@]}")
    else
        for t in "${EXCLUDE_TYPES[@]}"; do args+=(-x "$t"); done
    fi

    local printed=0 src ipcent target pct lvl
    while read -r src ipcent target; do
        [[ $ipcent == *% ]] || continue      # some filesystems report "-"
        pct=${ipcent%\%}
        lvl=$(level_for "$pct")
        raise_status "$lvl"
        (( QUIET && lvl == 0 )) && continue
        if (( ! printed )); then
            printf '\n%sInode usage%s\n' "$C_BOLD" "$C_RESET"
            printed=1
        fi
        printf '  %-26s %5s  %s %s\n' "${src:0:26}" "$ipcent" "$(colored_label "$lvl")" "$target"
    done < <(df "${args[@]}" 2>/dev/null | tail -n +2)
}

report_top_dirs() {
    [[ -d $TOP_PATH ]] || die "Not a directory: $TOP_PATH" 64
    printf '\n%sLargest entries in %s%s\n' "$C_BOLD" "$TOP_PATH" "$C_RESET"
    # du may return non-zero on permission errors; that is fine here.
    du -xh --max-depth=1 -- "$TOP_PATH" 2>/dev/null | sort -rh \
        | awk -F'\t' -v n="$((TOP_N + 1))" 'NR <= n { printf "  %8s  %s\n", $1, $2 }' || true
}

main() {
    parse_args "$@"
    require_cmd df du sort awk tail
    df --output=source / >/dev/null 2>&1 || die "GNU coreutils df (with --output) is required"

    report_space
    (( CHECK_INODES )) && report_inodes
    [[ -n $TOP_PATH ]] && report_top_dirs

    case $STATUS in
        0) (( QUIET )) || printf '\nResult: %sOK%s (warn >= %d%%, crit >= %d%%)\n' "$C_GREEN" "$C_RESET" "$WARN" "$CRIT" ;;
        1) printf '\nResult: %sWARNING%s - at least one filesystem is above %d%%\n' "$C_YELLOW" "$C_RESET" "$WARN" ;;
        2) printf '\nResult: %sCRITICAL%s - at least one filesystem is above %d%%\n' "$C_RED" "$C_RESET" "$CRIT" ;;
    esac
    exit "$STATUS"
}

main "$@"

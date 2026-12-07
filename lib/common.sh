#!/usr/bin/env bash
# lib/common.sh - helpers shared by all scripts. Source it, don't execute it.

# Colors are enabled only when stdout and stderr are terminals
# and the NO_COLOR convention (https://no-color.org) is not in effect.
# shellcheck disable=SC2034  # variables are used by the scripts that source this file
if [[ -t 1 && -t 2 && -z "${NO_COLOR:-}" ]]; then
    C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
    C_BLUE=$'\033[34m'; C_BOLD=$'\033[1m'; C_RESET=$'\033[0m'
else
    C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_BOLD=''; C_RESET=''
fi

_ts() { date '+%Y-%m-%d %H:%M:%S'; }

# Logging goes to stderr so that stdout stays clean for data / reports.
log_info()  { printf '%s %s[INFO ]%s %s\n'  "$(_ts)" "$C_GREEN"  "$C_RESET" "$*" >&2; }
log_warn()  { printf '%s %s[WARN ]%s %s\n'  "$(_ts)" "$C_YELLOW" "$C_RESET" "$*" >&2; }
log_error() { printf '%s %s[ERROR]%s %s\n'  "$(_ts)" "$C_RED"    "$C_RESET" "$*" >&2; }

# die MESSAGE [EXIT_CODE]  - print an error and exit (default code 1).
# Exit code 64 is used for usage errors (sysexits.h EX_USAGE).
die() { log_error "$1"; exit "${2:-1}"; }

# require_cmd CMD...  - abort if any command is missing.
require_cmd() {
    local cmd
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || die "Required command not found: $cmd" 127
    done
}

# need_arg OPTION ARGC  - verify that an option has a value (call as: need_arg "$1" "$#").
need_arg() { [[ $2 -ge 2 ]] || die "Option $1 requires an argument" 64; }

# is_uint VALUE  - true if VALUE is a non-negative integer.
is_uint() { [[ $1 =~ ^[0-9]+$ ]]; }

# human_bytes BYTES  - 1536 -> "1.5 KiB"
human_bytes() {
    awk -v b="${1:-0}" 'BEGIN {
        split("B KiB MiB GiB TiB", u, " "); i = 1
        while (b >= 1024 && i < 5) { b /= 1024; i++ }
        fmt = (i == 1) ? "%d %s" : "%.1f %s"
        printf fmt, b, u[i]
    }'
}

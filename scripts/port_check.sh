#!/usr/bin/env bash
#
# port_check.sh - inspect local listening ports and probe remote TCP ports.
#
#   listen   show what is listening on this machine (and whether it is exposed
#            to the network or bound to localhost only); optionally verify that
#            an expected set of ports is up
#   check    test TCP connectivity to HOST:PORT(s) in parallel, no nmap/nc needed
#            (uses bash's built-in /dev/tcp)

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$SCRIPT_DIR/../lib/common.sh"

readonly VERSION="1.0.0"
TMPDIR_PC=""
TIMEOUT=2

usage() {
    cat <<EOF
Usage:
  ${0##*/} listen [-x PORTS] [-t]
  ${0##*/} check HOST PORTS [-t SEC] [-j JOBS] [-o]

Commands:
  listen               List listening sockets (TCP + UDP) with exposure and process
      -x, --expect P   Verify that these TCP ports are listening (exit 2 if not)
      -t, --tcp-only   Hide UDP sockets

  check HOST PORTS     Probe TCP ports on HOST
      -t, --timeout S  Connect timeout in seconds (default: 2)
      -j, --jobs N     Parallel probes (default: 50)
      -o, --open-only  Print only open ports and always exit 0 (scan mode)

PORTS is a comma-separated list of ports and ranges: 22,80,443  or  8000-8010,22

Examples:
  ${0##*/} listen
  ${0##*/} listen --expect 22,80,443
  ${0##*/} check example.com 80,443
  ${0##*/} check 192.168.1.10 1-1024 -o

Exit codes: 0 ok, 2 expected port missing / probed port closed, 64 usage error.
EOF
}

cleanup() { [[ -n $TMPDIR_PC ]] && rm -rf -- "$TMPDIR_PC"; return 0; }
trap cleanup EXIT

# expand_ports "22,80,8000-8002" -> one port per line (validated 1..65535)
expand_ports() {
    local spec="$1" part start end p
    local IFS=,
    [[ -n $spec ]] || die "Empty port list" 64
    for part in $spec; do
        if [[ $part =~ ^([0-9]+)-([0-9]+)$ ]]; then
            start=$((10#${BASH_REMATCH[1]})); end=$((10#${BASH_REMATCH[2]}))
        elif [[ $part =~ ^[0-9]+$ ]]; then
            start=$((10#$part)); end=$start
        else
            die "Invalid port specification: '$part'" 64
        fi
        if (( start < 1 || end > 65535 || start > end )); then
            die "Port out of range or reversed: '$part' (valid: 1-65535)" 64
        fi
        for (( p = start; p <= end; p++ )); do echo "$p"; done
    done
}

service_name() {
    local name
    name=$(getent services "$1/tcp" 2>/dev/null | awk '{ print $1 }' || true)
    echo "${name:--}"
}

# probe HOST PORT  - succeeds if a TCP connection can be established.
# Host and port are passed as positional parameters (never interpolated into
# the command string), so odd input cannot inject code.
probe() {
    # shellcheck disable=SC2016  # $0/$1 must expand in the child shell, not here
    timeout "$TIMEOUT" bash -c 'exec 3<>"/dev/tcp/$0/$1"' "$1" "$2" 2>/dev/null
}

cmd_listen() {
    local expect="" tcp_only=0
    while (( $# )); do
        case "$1" in
            -x|--expect)   need_arg "$1" "$#"; expect="$2"; shift 2 ;;
            -t|--tcp-only) tcp_only=1; shift ;;
            -h|--help)     usage; exit 0 ;;
            *)             usage >&2; die "Unknown option: $1" 64 ;;
        esac
    done
    require_cmd ss

    local ss_args=(-lnp)
    if (( tcp_only )); then ss_args+=(-t); else ss_args+=(-tu); fi

    declare -A listening=()
    printf '%s%-6s %-30s %-7s %-10s %s%s\n' "$C_BOLD" PROTO ADDRESS PORT EXPOSURE PROCESS "$C_RESET"

    local proto state rq sq laddr peer proc addr port exposure pname
    # shellcheck disable=SC2034  # ss columns we do not need
    while read -r proto state rq sq laddr peer proc; do
        port=${laddr##*:}
        addr=${laddr%:*}
        case "$addr" in
            127.*|'[::1]'|::1) exposure="${C_GREEN}local${C_RESET}     " ;;
            *)                 exposure="${C_YELLOW}network${C_RESET}   " ;;
        esac
        pname="-"
        if [[ $proc =~ \"([^\"]+)\" ]]; then pname=${BASH_REMATCH[1]}; fi
        [[ $proto == tcp ]] && listening["$port"]=1
        printf '%-6s %-30s %-7s %s %s\n' "$proto" "$addr" "$port" "$exposure" "$pname"
    done < <(ss "${ss_args[@]}" | tail -n +2)

    if (( EUID != 0 )); then
        printf '\n(run as root to see process names of all sockets)\n'
    fi

    local rc=0
    if [[ -n $expect ]]; then
        local ports p
        ports=$(expand_ports "$expect")
        printf '\n%sExpected TCP ports%s\n' "$C_BOLD" "$C_RESET"
        while read -r p; do
            if [[ -n ${listening[$p]:-} ]]; then
                printf '  %-6s %sOK%s\n' "$p" "$C_GREEN" "$C_RESET"
            else
                printf '  %-6s %sNOT LISTENING%s\n' "$p" "$C_RED" "$C_RESET"
                rc=2
            fi
        done <<< "$ports"
    fi
    return "$rc"
}

cmd_check() {
    local open_only=0 jobs=50 positional=()
    while (( $# )); do
        case "$1" in
            -t|--timeout)   need_arg "$1" "$#"; TIMEOUT="$2"; shift 2 ;;
            -j|--jobs)      need_arg "$1" "$#"; jobs="$2";    shift 2 ;;
            -o|--open-only) open_only=1; shift ;;
            -h|--help)      usage; exit 0 ;;
            -*)             usage >&2; die "Unknown option: $1" 64 ;;
            *)              positional+=("$1"); shift ;;
        esac
    done
    (( ${#positional[@]} == 2 )) || { usage >&2; die "check needs HOST and PORTS" 64; }
    [[ $TIMEOUT =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "--timeout must be a number" 64
    if ! is_uint "$jobs" || (( jobs < 1 )); then die "--jobs must be a positive integer" 64; fi
    require_cmd timeout getent

    local host="${positional[0]}" ports_text ip
    ports_text=$(expand_ports "${positional[1]}")
    local ports=()
    mapfile -t ports <<< "$ports_text"

    ip=$(getent ahosts "$host" 2>/dev/null | awk 'NR == 1 { print $1 }' || true)
    [[ -n $ip ]] || die "Cannot resolve host: $host" 1

    TMPDIR_PC=$(mktemp -d)
    local p running=0
    for p in "${ports[@]}"; do
        (
            if probe "$host" "$p"; then echo open; else echo closed; fi > "$TMPDIR_PC/$p"
        ) &
        running=$((running + 1))
        if (( running >= jobs )); then
            wait -n || true
            running=$((running - 1))
        fi
    done
    wait

    printf '%sHost:%s %s (%s)   timeout: %ss\n' "$C_BOLD" "$C_RESET" "$host" "$ip" "$TIMEOUT"
    printf '%s%-7s %-8s %s%s\n' "$C_BOLD" PORT STATE SERVICE "$C_RESET"

    local n_open=0 n_closed=0 state
    for p in "${ports[@]}"; do
        state=$(<"$TMPDIR_PC/$p")
        if [[ $state == open ]]; then
            n_open=$((n_open + 1))
            printf '%-7s %s%-8s%s %s\n' "$p" "$C_GREEN" open "$C_RESET" "$(service_name "$p")"
        else
            n_closed=$((n_closed + 1))
            (( open_only )) || printf '%-7s %s%-8s%s %s\n' "$p" "$C_RED" closed "$C_RESET" "$(service_name "$p")"
        fi
    done
    printf '\n%d open, %d closed/filtered\n' "$n_open" "$n_closed"

    if (( open_only || n_closed == 0 )); then return 0; fi
    return 2
}

main() {
    local cmd="${1:-}"
    case "$cmd" in
        listen)           shift; cmd_listen "$@" ;;
        check)            shift; cmd_check "$@" ;;
        -h|--help)        usage ;;
        -V|--version)     echo "$VERSION" ;;
        '')               usage >&2; exit 64 ;;
        *)                usage >&2; die "Unknown command: $cmd" 64 ;;
    esac
}

main "$@"

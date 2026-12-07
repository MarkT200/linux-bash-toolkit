#!/usr/bin/env bash
#
# log_analyzer.sh - quick statistics from web-server and SSH logs.
#
#   access mode: nginx / Apache "combined" format
#                totals, status codes, top IPs / URLs / 404s / 5xx / user agents,
#                requests per hour
#   auth mode:   OpenSSH messages from auth.log / secure
#                failed logins per IP and user, successful logins,
#                brute-force suspects (exit code 2 if any are found)
#
# Reads plain files, .gz files, or stdin ("-").

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$SCRIPT_DIR/../lib/common.sh"

readonly VERSION="1.0.0"

TYPE="access"
TOP=10
THRESHOLD=5
FILES=()
RAW=""
CLEAN=""

usage() {
    cat <<EOF
Usage: ${0##*/} [options] FILE [FILE ...]
       cat access.log | ${0##*/} [options] -

Options:
  -t, --type TYPE      Log type: access (default) or auth
  -n, --top N          Length of "top" lists (default: 10)
  -T, --threshold N    auth mode: failures per IP that mark a brute-force suspect (default: 5)
  -h, --help           Show this help
  -V, --version        Show version

Examples:
  ${0##*/} /var/log/nginx/access.log
  ${0##*/} -n 5 access.log.1 access.log.2.gz
  sudo ${0##*/} -t auth -T 10 /var/log/auth.log

Exit codes: 0 ok, 2 brute-force suspects found (auth mode), 64 usage error.
EOF
}

cleanup() { rm -f -- "$RAW" "$CLEAN"; }
trap cleanup EXIT

parse_args() {
    while (( $# )); do
        case "$1" in
            -t|--type)      need_arg "$1" "$#"; TYPE="$2";      shift 2 ;;
            -n|--top)       need_arg "$1" "$#"; TOP="$2";       shift 2 ;;
            -T|--threshold) need_arg "$1" "$#"; THRESHOLD="$2"; shift 2 ;;
            -h|--help)      usage; exit 0 ;;
            -V|--version)   echo "$VERSION"; exit 0 ;;
            -)              FILES+=("-"); shift ;;
            -*)             usage >&2; die "Unknown option: $1" 64 ;;
            *)              FILES+=("$1"); shift ;;
        esac
    done

    case "$TYPE" in access|auth) ;; *) die "--type must be 'access' or 'auth'" 64 ;; esac
    if ! is_uint "$TOP" || (( TOP < 1 )); then die "--top must be a positive integer" 64; fi
    if ! is_uint "$THRESHOLD" || (( THRESHOLD < 1 )); then die "--threshold must be a positive integer" 64; fi

    if (( ${#FILES[@]} == 0 )); then
        usage >&2
        die "No input files given (use '-' to read from stdin)" 64
    fi
}

# Concatenate all inputs, transparently decompressing *.gz.
read_logs() {
    local f
    for f in "$@"; do
        case "$f" in
            -)    cat ;;
            *.gz) gzip -dc -- "$f" ;;
            *)    cat -- "$f" ;;
        esac
    done
}

section() { printf '\n%s== %s ==%s\n' "$C_BOLD" "$1" "$C_RESET"; }

# fmt_counts [N]  - format `uniq -c` output, optionally limited to N rows.
fmt_counts() {
    awk -v n="${1:-0}" 'n == 0 || NR <= n { c = $1; sub(/^ *[0-9]+ /, ""); printf "  %8d  %s\n", c, $0 }'
}

# top_list [N]  - stdin: one item per line -> most frequent N items.
# (awk instead of head: head closing the pipe early would trip `pipefail`.)
top_list() { sort | uniq -c | sort -rn | fmt_counts "${1:-$TOP}"; }

# show  - print stdin, or "(none)" when it is empty.
show() {
    local out
    out=$(cat)
    if [[ -n $out ]]; then printf '%s\n' "$out"; else echo "  (none)"; fi
}

analyze_access() {
    # Keep only lines that look like the combined format (status code in field 9).
    awk 'NF >= 9 && $9 ~ /^[0-9][0-9][0-9]$/' "$RAW" > "$CLEAN"
    local all valid
    all=$(wc -l < "$RAW")
    valid=$(wc -l < "$CLEAN")
    (( valid > 0 )) || die "No lines in nginx/Apache combined format found - is this really an access log?"

    local total unique bytes c4 c5
    read -r total unique bytes c4 c5 < <(awk '
        { total++; ips[$1]++
          if ($10 ~ /^[0-9]+$/) bytes += $10
          c = substr($9, 1, 1)
          if (c == "4") c4++; else if (c == "5") c5++ }
        END { for (i in ips) u++; printf "%d %d %d %d %d\n", total, u, bytes, c4, c5 }' "$CLEAN")

    section "Summary"
    printf '  %-22s %s\n' "Total requests:"   "$total"
    printf '  %-22s %s\n' "Unique IPs:"       "$unique"
    printf '  %-22s %s\n' "Traffic sent:"     "$(human_bytes "$bytes")"
    printf '  %-22s %s (%s%%)\n' "Client errors (4xx):" "$c4" "$(awk -v a="$c4" -v t="$total" 'BEGIN{printf "%.1f", a*100/t}')"
    printf '  %-22s %s (%s%%)\n' "Server errors (5xx):" "$c5" "$(awk -v a="$c5" -v t="$total" 'BEGIN{printf "%.1f", a*100/t}')"
    (( all > valid )) && printf '  %-22s %s\n' "Skipped lines:" "$((all - valid))"

    section "Status codes"
    awk '{ print $9 }' "$CLEAN" | sort | uniq -c | fmt_counts

    section "Top $TOP client IPs"
    awk '{ print $1 }' "$CLEAN" | top_list

    section "Top $TOP requested URLs (query string removed)"
    awk '{ split($7, a, "?"); print a[1] }' "$CLEAN" | top_list

    section "Top $TOP URLs returning 404"
    awk '$9 == 404 { split($7, a, "?"); print a[1] }' "$CLEAN" | top_list | show

    section "Top $TOP URLs returning 5xx"
    awk '$9 ~ /^5/ { split($7, a, "?"); print a[1] }' "$CLEAN" | top_list | show

    section "Top 5 user agents"
    awk -F'"' 'NF >= 6 { print $6 }' "$CLEAN" | top_list 5 | cut -c1-100

    section "Requests per hour"
    awk '
        { h = substr($4, 14, 2); if (h !~ /^[0-9][0-9]$/) next
          cnt[h]++; if (cnt[h] > max) max = cnt[h] }
        END {
            for (h in cnt) {
                w = int(cnt[h] * 40 / max); if (w < 1) w = 1
                bar = ""; for (i = 0; i < w; i++) bar = bar "#"
                printf "  %s:00  %6d  %s\n", h, cnt[h], bar | "sort"
            }
        }' "$CLEAN"
}

analyze_auth() {
    local rc=0
    awk -v TOP="$TOP" -v THR="$THRESHOLD" '
        function top(arr, title,    k, cmd, n) {
            printf "\n== %s ==\n", title
            fflush()
            cmd = "sort -rn | head -n " TOP
            n = 0
            for (k in arr) { printf "  %8d  %s\n", arr[k], k | cmd; n++ }
            close(cmd)
            if (n == 0) print "  (none)"
        }
        /Failed password/ {
            ip = ""; u = ""
            for (i = 1; i <= NF; i++) {
                if ($i == "from") ip = $(i + 1)
                if ($i == "for")  { u = $(i + 1); if (u == "invalid") u = $(i + 3) }
            }
            if (ip != "") { fail[ip]++; user[u]++; nfail++ }
        }
        /Accepted (password|publickey)/ {
            ip = ""; u = ""
            for (i = 1; i <= NF; i++) {
                if ($i == "from") ip = $(i + 1)
                if ($i == "for")  u = $(i + 1)
            }
            if (ip != "") { ok[ip]++; okc[u " from " ip]++; nok++ }
        }
        END {
            for (i in fail) uf++
            printf "\n== Summary ==\n"
            printf "  %-26s %d\n", "Failed password attempts:", nfail
            printf "  %-26s %d\n", "Unique attacking IPs:", uf
            printf "  %-26s %d\n", "Successful logins:", nok
            top(fail, "Top " TOP " source IPs of failed logins")
            top(user, "Top " TOP " targeted usernames")
            top(okc,  "Successful logins")

            printf "\n== Brute-force suspects (>= %d failures) ==\n", THR
            fflush()
            for (ip in fail) if (fail[ip] >= THR) {
                sus++
                note = (ip in ok) ? "  <-- ALSO HAS A SUCCESSFUL LOGIN, investigate!" : ""
                printf "  %-39s %6d%s\n", ip, fail[ip], note | "sort -k2 -rn"
            }
            close("sort -k2 -rn")
            if (sus == 0) print "  (none)"
            if (sus > 0) exit 2
        }' "$RAW" || rc=$?
    return "$rc"
}

main() {
    parse_args "$@"
    require_cmd awk sort uniq gzip mktemp

    local f
    for f in "${FILES[@]}"; do
        [[ $f == - || -r $f ]] || die "Cannot read file: $f" 66
    done

    RAW=$(mktemp)
    CLEAN=$(mktemp)
    read_logs "${FILES[@]}" > "$RAW"
    [[ -s $RAW ]] || die "Input is empty" 66

    printf '%sLog report%s (%s) - %s\n' "$C_BOLD" "$C_RESET" "$TYPE" "${FILES[*]}"

    case "$TYPE" in
        access) analyze_access ;;
        auth)   analyze_auth ;;
    esac
}

main "$@"

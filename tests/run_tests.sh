#!/usr/bin/env bash
#
# tests/run_tests.sh - dependency-free test suite (plain bash, no bats needed).
# Usage: bash tests/run_tests.sh

# shellcheck disable=SC2012,SC2015  # ls/wc and `cmd && ok || bad` are fine in tests
set -uo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
S="$ROOT/scripts"
WORK=$(mktemp -d)
PASS=0; FAIL=0; SKIP=0
SERVER_PID=""

cleanup() {
    [[ -n $SERVER_PID ]] && kill "$SERVER_PID" 2>/dev/null
    rm -rf -- "$WORK"
}
trap cleanup EXIT

export NO_COLOR=1

ok()   { PASS=$((PASS + 1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
skip() { SKIP=$((SKIP + 1)); printf '  SKIP %s\n' "$1"; }

# assert_eq DESC EXPECTED ACTUAL
assert_eq() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1 (expected '$2', got '$3')"; fi; }
# assert_contains DESC HAYSTACK NEEDLE
assert_contains() { if [[ $2 == *"$3"* ]]; then ok "$1"; else bad "$1 (missing '$3')"; fi; }

echo "backup.sh"
SRC="$WORK/src"; DST="$WORK/dst"
mkdir -p "$SRC/sub"; echo hello > "$SRC/a.txt"; echo world > "$SRC/sub/b.txt"; echo junk > "$SRC/skip.tmp"

"$S/backup.sh" -s "$SRC" -d "$DST" -e '*.tmp' >/dev/null 2>&1
assert_eq "exit code 0 on success" 0 $?
archive=$(ls "$DST"/backup_src_*.tar.gz 2>/dev/null | head -n1)
[[ -f $archive ]] && ok "archive created" || bad "archive created"
listing=$(tar -tzf "$archive" 2>/dev/null)
assert_contains "contains regular files" "$listing" "src/sub/b.txt"
[[ $listing != *skip.tmp* ]] && ok "exclude pattern respected" || bad "exclude pattern respected"
(cd "$DST" && sha256sum -c "${archive##*/}.sha256" >/dev/null 2>&1) && ok "checksum file valid" || bad "checksum file valid"

for _ in 1 2 3; do sleep 1; "$S/backup.sh" -s "$SRC" -d "$DST" -k 2 >/dev/null 2>&1; done
count=$(ls "$DST"/backup_src_*.tar.gz | wc -l)
assert_eq "rotation keeps newest 2" 2 "$count"
assert_eq "rotation removes old checksums" 2 "$(ls "$DST"/*.sha256 | wc -l)"

"$S/backup.sh" -s "$SRC" -d "$WORK/never" -n >/dev/null 2>&1
[[ ! -e $WORK/never ]] && ok "dry-run creates nothing" || bad "dry-run creates nothing"
"$S/backup.sh" -s "$WORK/missing" -d "$DST" >/dev/null 2>&1
assert_eq "missing source -> exit 64" 64 $?
"$S/backup.sh" -s "$SRC" -d "$SRC/inner" >/dev/null 2>&1
assert_eq "destination inside source rejected" 64 $?
"$S/backup.sh" -s "$SRC" -d "$DST" -k 0 >/dev/null 2>&1
assert_eq "invalid --keep rejected" 64 $?

echo "log_analyzer.sh"
out=$("$S/log_analyzer.sh" "$ROOT/examples/sample_access.log")
assert_eq "access: exit code 0" 0 $?
assert_contains "access: total requests" "$out" "Total requests:        400"
assert_contains "access: skips garbage line" "$out" "Skipped lines:         1"
assert_contains "access: top IP" "$out" "203.0.113.5"
gzip -c "$ROOT/examples/sample_access.log" > "$WORK/a.log.gz"
out_gz=$("$S/log_analyzer.sh" "$WORK/a.log.gz")
assert_contains "access: reads .gz" "$out_gz" "Total requests:        400"
out_stdin=$("$S/log_analyzer.sh" - < "$ROOT/examples/sample_access.log")
assert_contains "access: reads stdin" "$out_stdin" "Total requests:        400"

out=$("$S/log_analyzer.sh" -t auth "$ROOT/examples/sample_auth.log"); rc=$?
assert_eq "auth: exit 2 when suspects exist" 2 $rc
assert_contains "auth: flags IP with later success" "$out" "ALSO HAS A SUCCESSFUL LOGIN"
"$S/log_analyzer.sh" -t auth -T 1000 "$ROOT/examples/sample_auth.log" >/dev/null; assert_eq "auth: high threshold -> exit 0" 0 $?
"$S/log_analyzer.sh" -t bogus "$ROOT/examples/sample_auth.log" >/dev/null 2>&1; assert_eq "bad --type -> exit 64" 64 $?
"$S/log_analyzer.sh" /nonexistent >/dev/null 2>&1; assert_eq "unreadable file -> exit 66" 66 $?

echo "disk_check.sh"
"$S/disk_check.sh" -p / -w 100 -c 100 >/dev/null 2>&1; assert_eq "everything below 100% -> OK" 0 $?
"$S/disk_check.sh" -p / -w 0 -c 0 >/dev/null 2>&1;     assert_eq "threshold 0 -> CRITICAL (2)" 2 $?
"$S/disk_check.sh" -p / -w 0 -c 100 >/dev/null 2>&1;   assert_eq "warn only -> WARNING (1)" 1 $?
"$S/disk_check.sh" -w 90 -c 80 >/dev/null 2>&1;        assert_eq "warn > crit rejected" 64 $?
out=$("$S/disk_check.sh" -p / -d /tmp -n 2)
assert_contains "top-dirs section printed" "$out" "Largest entries in /tmp"

echo "port_check.sh"
if command -v python3 >/dev/null; then
    PORT=$((20000 + RANDOM % 20000))
    python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1 &
    SERVER_PID=$!
    sleep 1
    "$S/port_check.sh" check 127.0.0.1 "$PORT" >/dev/null 2>&1;            assert_eq "open port -> exit 0" 0 $?
    "$S/port_check.sh" check 127.0.0.1 "$PORT,$((PORT + 1))" >/dev/null 2>&1; assert_eq "closed port -> exit 2" 2 $?
    out=$("$S/port_check.sh" check 127.0.0.1 "$((PORT - 2))-$((PORT + 2))" -o)
    assert_contains "scan mode lists open port" "$out" "$PORT"
else
    skip "python3 not available for the listener tests"
fi
"$S/port_check.sh" check 127.0.0.1 70000 >/dev/null 2>&1; assert_eq "invalid port -> exit 64" 64 $?
"$S/port_check.sh" check 127.0.0.1 "80;rm" >/dev/null 2>&1; assert_eq "garbage port spec rejected" 64 $?
if command -v ss >/dev/null; then
    "$S/port_check.sh" listen >/dev/null 2>&1; assert_eq "listen runs" 0 $?
else
    skip "ss (iproute2) not installed"
fi

echo
printf 'Passed: %d  Failed: %d  Skipped: %d\n' "$PASS" "$FAIL" "$SKIP"
(( FAIL == 0 ))

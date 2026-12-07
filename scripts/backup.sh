#!/usr/bin/env bash
#
# backup.sh - create compressed, verified and rotated backups of directories.
#
# Features:
#   * timestamped tar.gz archives (one per source directory)
#   * SHA-256 checksum file next to every archive
#   * integrity test of the archive before it is "published"
#   * exclude patterns, rotation (keep N newest), dry-run mode
#   * flock-based lock to prevent concurrent runs
#   * partial files are removed on error or Ctrl+C

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$SCRIPT_DIR/../lib/common.sh"

readonly VERSION="1.0.0"

DEST=""
KEEP=7
DRY_RUN=0
SOURCES=()
EXCLUDES=()
TMP_FILES=()

usage() {
    cat <<EOF
Usage: ${0##*/} -s DIR [-s DIR ...] -d DEST [options]

Create a timestamped, verified .tar.gz backup of one or more directories.

Required:
  -s, --source DIR     Directory to back up (repeatable)
  -d, --dest DIR       Directory where archives are stored

Options:
  -k, --keep N         Keep the N newest backups per source (default: 7)
  -e, --exclude PAT    Exclude files matching a tar pattern, e.g. '*.log' (repeatable)
  -n, --dry-run        Show what would be done, change nothing
  -h, --help           Show this help
  -V, --version        Show version

Examples:
  ${0##*/} -s /etc -d /var/backups
  ${0##*/} -s ~/projects -s ~/Documents -d /mnt/usb -k 14 -e node_modules -e '*.tmp'

Exit codes: 0 success, 1 at least one backup failed, 64 usage error.
EOF
}

cleanup() {
    local f
    for f in "${TMP_FILES[@]+"${TMP_FILES[@]}"}"; do
        rm -f -- "$f"
    done
}
trap cleanup EXIT
trap 'log_warn "Interrupted"; exit 130' INT TERM

parse_args() {
    while (( $# )); do
        case "$1" in
            -s|--source)  need_arg "$1" "$#"; SOURCES+=("$2");  shift 2 ;;
            -d|--dest)    need_arg "$1" "$#"; DEST="$2";        shift 2 ;;
            -k|--keep)    need_arg "$1" "$#"; KEEP="$2";        shift 2 ;;
            -e|--exclude) need_arg "$1" "$#"; EXCLUDES+=("$2"); shift 2 ;;
            -n|--dry-run) DRY_RUN=1; shift ;;
            -h|--help)    usage; exit 0 ;;
            -V|--version) echo "$VERSION"; exit 0 ;;
            *)            usage >&2; die "Unknown option: $1" 64 ;;
        esac
    done

    (( ${#SOURCES[@]} > 0 )) || { usage >&2; die "At least one --source is required" 64; }
    [[ -n $DEST ]]           || { usage >&2; die "--dest is required" 64; }
    if ! is_uint "$KEEP" || (( KEEP < 1 )); then
        die "--keep must be a positive integer" 64
    fi
}

# Warn if the destination probably cannot hold the backup.
check_free_space() {
    local src="$1" src_kb avail_kb
    src_kb=$(du -sk -- "$src" 2>/dev/null | cut -f1 || true)
    avail_kb=$(df -Pk -- "$DEST" 2>/dev/null | awk 'NR==2 {print $4}' || true)
    if is_uint "${src_kb:-x}" && is_uint "${avail_kb:-x}" && (( avail_kb < src_kb )); then
        log_warn "Free space at destination ($(human_bytes $((avail_kb * 1024)))) is smaller than the uncompressed source ($(human_bytes $((src_kb * 1024))))"
    fi
}

# Delete old archives of one source, keeping the newest $KEEP.
# Timestamps in names sort lexicographically == chronologically.
rotate() {
    local name="$1" files=() total i
    shopt -s nullglob
    files=("$DEST"/backup_"${name}"_[0-9]*.tar.gz)
    shopt -u nullglob
    total=${#files[@]}
    (( total > KEEP )) || return 0
    for (( i = 0; i < total - KEEP; i++ )); do
        log_info "Rotation: removing ${files[i]##*/}"
        rm -f -- "${files[i]}" "${files[i]}.sha256"
    done
}

backup_one() {
    local src name stamp archive tmp pat rc=0
    src=$(realpath -- "$1")
    name=$(basename -- "$src")
    stamp=$(date +%Y%m%d_%H%M%S)
    archive="$DEST/backup_${name}_${stamp}.tar.gz"
    tmp="${archive}.part"

    if (( DRY_RUN )); then
        log_info "[dry-run] would archive $src -> $archive (keep $KEEP)"
        return 0
    fi
    [[ -e $archive ]] && { log_error "Archive already exists: $archive"; return 1; }

    check_free_space "$src"
    log_info "Archiving $src"
    TMP_FILES+=("$tmp")

    local tar_args=(-czf "$tmp")
    for pat in "${EXCLUDES[@]+"${EXCLUDES[@]}"}"; do
        tar_args+=("--exclude=$pat")
    done
    tar_args+=(-C "$(dirname -- "$src")" -- "$name")

    # tar exit code 1 = "some files changed while being read": usable, but warn.
    tar "${tar_args[@]}" || rc=$?
    if (( rc == 1 )); then
        log_warn "tar reported that some files changed during archiving"
    elif (( rc > 1 )); then
        log_error "tar failed with exit code $rc for $src"
        return 1
    fi

    log_info "Verifying archive integrity"
    if ! tar -tzf "$tmp" >/dev/null 2>&1; then
        log_error "Integrity check failed for $tmp"
        return 1
    fi

    mv -- "$tmp" "$archive"
    (cd -- "$DEST" && sha256sum -- "${archive##*/}" > "${archive##*/}.sha256")
    log_info "Created ${archive##*/} ($(du -h -- "$archive" | cut -f1)), checksum saved"

    rotate "$name"
}

main() {
    parse_args "$@"
    require_cmd tar gzip sha256sum realpath du df awk

    DEST=$(realpath -m -- "$DEST")
    local src failures=0

    for src in "${SOURCES[@]}"; do
        [[ -d $src ]] || die "Source is not a directory: $src" 64
        [[ -r $src ]] || die "Source is not readable: $src" 64
        src=$(realpath -- "$src")
        [[ $src != / ]] || die "Refusing to back up /" 64
        if [[ $DEST == "$src" || $DEST == "$src"/* ]]; then
            die "Destination must not be inside the source ($src)" 64
        fi
    done

    if (( ! DRY_RUN )); then
        mkdir -p -- "$DEST"
        if command -v flock >/dev/null 2>&1; then
            exec 9>"$DEST/.backup.lock"
            flock -n 9 || die "Another backup is already running (lock: $DEST/.backup.lock)"
        fi
    fi

    for src in "${SOURCES[@]}"; do
        if ! backup_one "$src"; then
            failures=$((failures + 1))
        fi
    done

    if (( failures > 0 )); then
        log_error "$failures backup(s) failed"
        exit 1
    fi
    log_info "All backups finished successfully"
}

main "$@"

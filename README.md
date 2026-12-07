# Linux Bash Toolkit

[![CI](https://github.com/MarkT200/linux-bash-toolkit/actions/workflows/ci.yml/badge.svg)](https://github.com/MarkT200/linux-bash-toolkit/actions)
![Bash](https://img.shields.io/badge/bash-4.4%2B-4EAA25?logo=gnubash&logoColor=white)
![License](https://img.shields.io/badge/license-MIT-blue)

Four small, production-style Bash tools for everyday Linux administration:
**backups, log analysis, disk monitoring and port checking.**
No dependencies beyond standard GNU/Linux utilities. Each script has `--help`,
meaningful exit codes, input validation and automated tests.

> 🇷🇺 Русская версия: [README.ru.md](README.ru.md)

| Script | What it does |
|---|---|
| [`backup.sh`](scripts/backup.sh) | Timestamped `tar.gz` backups with SHA-256 checksums, integrity check, excludes, rotation, dry-run, lock file |
| [`log_analyzer.sh`](scripts/log_analyzer.sh) | nginx/Apache access-log statistics and SSH brute-force detection from `auth.log` (plain, `.gz` or stdin) |
| [`disk_check.sh`](scripts/disk_check.sh) | Disk space + inode usage with warn/crit thresholds, Nagios-style exit codes, largest-directories report |
| [`port_check.sh`](scripts/port_check.sh) | List listening ports with exposure info, verify expected ports, parallel TCP probe without `nmap`/`nc` |

## Quick start

```bash
git clone https://github.com/MarkT200/linux-bash-toolkit.git
cd linux-bash-toolkit
./scripts/backup.sh --help
```

Requirements: Bash ≥ 4.4, GNU coreutils, `tar`, `gzip`, `awk`, `iproute2` (`ss`, only for `port_check.sh listen`), `flock` (optional).

## Usage

### backup.sh

```bash
# back up /etc into /var/backups, keep the 7 newest archives
./scripts/backup.sh -s /etc -d /var/backups

# several sources, excludes, keep 14, see what would happen first
./scripts/backup.sh -s ~/projects -s ~/Documents -d /mnt/usb \
                    -k 14 -e node_modules -e '*.tmp' --dry-run
```

```text
2026-12-07 00:28:26 [INFO ] Archiving /tmp/demo/docs
2026-12-07 00:28:26 [INFO ] Verifying archive integrity
2026-12-07 00:28:26 [INFO ] Created backup_docs_20261207_002826.tar.gz (4.0K), checksum saved
2026-12-07 00:28:26 [INFO ] All backups finished successfully
```

Verify later: `cd /var/backups && sha256sum -c backup_etc_*.tar.gz.sha256`

### log_analyzer.sh

```bash
./scripts/log_analyzer.sh /var/log/nginx/access.log
./scripts/log_analyzer.sh -n 5 access.log.1 access.log.2.gz
sudo ./scripts/log_analyzer.sh -t auth -T 10 /var/log/auth.log
```

```text
== Summary ==
  Total requests:        400
  Unique IPs:            8
  Traffic sent:          2.5 MiB
  Client errors (4xx):   100 (25.0%)
  Server errors (5xx):   8 (2.0%)

== Top 5 URLs returning 404 ==
        81  /wp-login.php
         9  /.env

== Requests per hour ==
  14:00      44  #####################################
  15:00      47  ########################################
  ...
```

Auth mode (exit code **2** when suspects are found, so it can gate a CI job or cron alert):

```text
== Brute-force suspects (>= 5 failures) ==
  203.0.113.5                                 40
  198.51.100.23                               21
  192.0.2.44                                   7  <-- ALSO HAS A SUCCESSFUL LOGIN, investigate!
```

Try it with the bundled sample data: `./scripts/log_analyzer.sh examples/sample_access.log`

### disk_check.sh

```bash
./scripts/disk_check.sh                       # all real filesystems, 80% / 90%
./scripts/disk_check.sh -w 70 -c 85 -d /var   # custom thresholds + biggest dirs in /var
./scripts/disk_check.sh -q || echo "disk problem!"
```

```text
Filesystem                 Type      Size   Used  Avail  Use%  Usage                  Stat  Mounted on
/dev/vda                   ext4      252G   6.2G    10G   39%  [#######-------------] OK    /

Inode usage
  /dev/vda                      1%  OK   /

Result: OK (warn >= 80%, crit >= 90%)
```

Exit codes: `0` OK · `1` WARNING · `2` CRITICAL.

### port_check.sh

```bash
./scripts/port_check.sh listen                      # what is open on this host?
./scripts/port_check.sh listen --expect 22,80,443   # fail (exit 2) if one is missing
./scripts/port_check.sh check example.com 80,443
./scripts/port_check.sh check 192.168.1.10 1-1024 -o   # scan, show open ports only
```

```text
PROTO  ADDRESS                        PORT    EXPOSURE   PROCESS
tcp    0.0.0.0                        22      network    sshd
tcp    127.0.0.1                      5432    local      -

Expected TCP ports
  22     OK
  443    NOT LISTENING
```

```text
Host: 127.0.0.1 (127.0.0.1)   timeout: 2s
PORT    STATE    SERVICE
18080   open     -
22      closed   ssh

1 open, 1 closed/filtered
```

## Automate with cron

```cron
# every night at 02:30 - backup, keep 14
30 2 * * *  /opt/toolkit/scripts/backup.sh -s /etc -s /home -d /var/backups -k 14 >> /var/log/backup.log 2>&1
# every 15 minutes - mail me only when there is a problem
*/15 * * * * /opt/toolkit/scripts/disk_check.sh -q >/dev/null || echo "Disk alert on $(hostname)" | mail -s "disk" me@example.com
# daily SSH brute-force report
0 7 * * *   /opt/toolkit/scripts/log_analyzer.sh -t auth /var/log/auth.log | mail -s "SSH report" me@example.com
```

## Project layout

```text
.
├── lib/common.sh            # shared helpers: logging, die(), require_cmd(), colors
├── scripts/
│   ├── backup.sh
│   ├── log_analyzer.sh
│   ├── disk_check.sh
│   └── port_check.sh
├── examples/                # sample access.log / auth.log for experimenting
├── tests/run_tests.sh       # dependency-free test suite (32 checks)
├── .github/workflows/ci.yml # ShellCheck + tests on every push
└── Makefile                 # make lint / make test
```

## What this project demonstrates

- **Safe Bash**: `set -Eeuo pipefail`, quoted expansions, arrays instead of string splitting, `mktemp`, `trap` cleanup, no `eval`, no parsing of `ls`.
- **Robust CLI design**: long and short options, `--help`/`--version`, validation of every argument, sysexits-style code `64` for usage errors, Nagios-style codes for monitoring.
- **Real admin techniques**: `flock` against concurrent runs, atomic archive publishing (`.part` → `mv`), checksums + integrity test, log rotation logic, `/dev/tcp` probes with `timeout`, parallel jobs via `wait -n`.
- **Text processing**: single-pass `awk` aggregation, `sort | uniq -c`, handling `.gz` and stdin; avoiding the `head`/`pipefail` SIGPIPE trap.
- **Safety**: host/port are passed as positional parameters (no command injection), refuses `/` as backup source and a destination inside the source.
- **Engineering hygiene**: shared library, automated tests, ShellCheck in CI, English/Russian docs.

## Development

```bash
make test    # run the test suite
make lint    # ShellCheck (install: apt install shellcheck)
```

## License

MIT - see [LICENSE](LICENSE) `<MarkT200>` `gosthbash` 

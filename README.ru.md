# Linux Bash Toolkit

Набор из четырёх небольших Bash-инструментов для повседневного администрирования Linux:
**бэкапы, анализ логов, проверка дисков и портов.**
Нужны только стандартные утилиты GNU/Linux. У каждого скрипта есть `--help`,
осмысленные коды возврата, валидация аргументов и автотесты.

| Скрипт | Что делает |
|---|---|
| [`backup.sh`](scripts/backup.sh) | Бэкапы `tar.gz` с датой в имени, SHA-256, проверкой целостности, исключениями, ротацией, dry-run и блокировкой |
| [`log_analyzer.sh`](scripts/log_analyzer.sh) | Статистика access-логов nginx/Apache и поиск SSH-брутфорса в `auth.log` (файл, `.gz` или stdin) |
| [`disk_check.sh`](scripts/disk_check.sh) | Место и inode с порогами warn/crit, коды возврата как в Nagios, отчёт о самых больших каталогах |
| [`port_check.sh`](scripts/port_check.sh) | Список слушающих портов с оценкой «наружу/локально», проверка ожидаемых портов, параллельная проверка TCP без `nmap`/`nc` |

## Быстрый старт

```bash
git clone https://github.com/MarkT200/linux-bash-toolkit.git
cd linux-bash-toolkit
./scripts/backup.sh --help
```

Требования: Bash ≥ 4.4, GNU coreutils, `tar`, `gzip`, `awk`, `iproute2` (`ss`, только для `port_check.sh listen`), `flock` (по желанию).

## Примеры

```bash
# Бэкап /etc в /var/backups, хранить 7 последних архивов
./scripts/backup.sh -s /etc -d /var/backups

# Несколько источников, исключения, хранить 14, сначала проверить в режиме dry-run
./scripts/backup.sh -s ~/projects -s ~/Documents -d /mnt/usb -k 14 -e node_modules -e '*.tmp' -n

# Анализ логов
./scripts/log_analyzer.sh /var/log/nginx/access.log
sudo ./scripts/log_analyzer.sh -t auth -T 10 /var/log/auth.log   # код 2, если найден брутфорс

# Диски: пороги 70/85, плюс крупнейшие каталоги в /var
./scripts/disk_check.sh -w 70 -c 85 -d /var

# Порты
./scripts/port_check.sh listen --expect 22,80,443
./scripts/port_check.sh check example.com 80,443
./scripts/port_check.sh check 192.168.1.10 1-1024 -o
```

Для экспериментов есть тестовые логи: `./scripts/log_analyzer.sh examples/sample_access.log`

Коды возврата: `0` — всё хорошо; `1` — WARNING (`disk_check`); `2` — CRITICAL / найден брутфорс / порт недоступен; `64` — ошибка в аргументах.

## Автоматизация через cron

```cron
30 2 * * *   /opt/toolkit/scripts/backup.sh -s /etc -s /home -d /var/backups -k 14 >> /var/log/backup.log 2>&1
*/15 * * * * /opt/toolkit/scripts/disk_check.sh -q >/dev/null || echo "Disk alert on $(hostname)" | mail -s disk me@example.com
```

## Что демонстрирует проект

- **Безопасный Bash**: `set -Eeuo pipefail`, кавычки, массивы вместо разбиения строк, `mktemp`, `trap` для очистки, без `eval`.
- **Продуманный CLI**: длинные и короткие опции, `--help`, проверка всех аргументов, коды возврата по sysexits и Nagios.
- **Приёмы администрирования**: `flock`, атомарная публикация архива (`.part` → `mv`), контрольные суммы и проверка архива, ротация, `/dev/tcp` с `timeout`, параллельные задачи через `wait -n`.
- **Обработка текста**: агрегация в один проход `awk`, `sort | uniq -c`, поддержка `.gz` и stdin.
- **Безопасность**: хост и порт передаются как позиционные параметры (нет инъекции команд), нельзя бэкапить `/` и класть архив внутрь источника.
- **Инженерная культура**: общая библиотека, автотесты (`make test`), ShellCheck в CI, документация на двух языках.

## Разработка

```bash
make test   # тесты
make lint   # ShellCheck (apt install shellcheck)
```

## Лицензия

MIT, см. [LICENSE](LICENSE).  `MarkT200`

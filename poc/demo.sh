#!/usr/bin/env bash
# Локальний демо-запуск «Поруч»: backend + збірка + встановлення на iPhone + Mac-застосунок.
# Прапорці: --no-build (не збирати), --no-install (не ставити на iPhone), --stop (зупинити backend).
set -euo pipefail

POC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL="$POC/backend/.local"
PIDFILE="$LOCAL/dev-backend.pid"
LOGFILE="$LOCAL/dev-backend.log"
BUILD_DIR="${PORUCH_DEMO_BUILD_DIR:-/tmp/poruch-demo}"
HELPER_NAME="${PORUCH_HELPER_NAME:-Юрій}"
RECIPIENT_NAME="${PORUCH_RECIPIENT_NAME:-Олена}"

NO_BUILD=0; NO_INSTALL=0; STOP=0
for arg in "$@"; do
  case "$arg" in
    --no-build) NO_BUILD=1 ;;
    --no-install) NO_INSTALL=1 ;;
    --stop) STOP=1 ;;
    *) echo "Невідомий прапорець: $arg (є --no-build, --no-install, --stop)"; exit 2 ;;
  esac
done

say() { printf '\n==> %s\n' "$*"; }

stop_backend() {
  if [[ -f "$PIDFILE" ]]; then
    local pid; pid="$(cat "$PIDFILE")"
    if kill -0 "$pid" 2>/dev/null; then
      # tsx запускає дочірній node: зупиняємо весь ланцюжок.
      local kids; kids="$(pgrep -P "$pid" 2>/dev/null || true)"
      kill $pid $kids 2>/dev/null || true
      for _ in $(seq 1 30); do kill -0 "$pid" $kids 2>/dev/null || break; sleep 0.2; done
      kill -9 $pid $kids 2>/dev/null || true
      echo "Backend зупинено (pid $pid)."
    else
      echo "Backend уже не працює."
    fi
    rm -f "$PIDFILE"
  else
    echo "Файлу pid немає: backend, запущений цим скриптом, не знайдено."
  fi
  # Після аварійного завершення lock може лишитися.
  [[ -d "$LOCAL/dev.lock" ]] && rmdir "$LOCAL/dev.lock" 2>/dev/null || true
}

if (( STOP )); then
  say "Зупиняємо демо"
  stop_backend
  pkill -x PoruchHelper 2>/dev/null && echo "Mac-застосунок закрито." || true
  exit 0
fi

# 1. IP-адреса Mac
say "1/6 Визначаємо IP-адресу Mac"
IP="$(ipconfig getifaddr en0 2>/dev/null || true)"
if [[ -z "$IP" ]]; then
  IP="$(ifconfig | awk '/inet /{print $2}' | grep -E '^(192\.168\.|10\.|172\.(1[6-9]|2[0-9]|3[01])\.)' | head -1 || true)"
fi
if [[ -z "$IP" ]]; then
  echo "Не знайдено приватну IPv4-адресу. Підключіть Mac до Wi-Fi і запустіть знову."; exit 1
fi
echo "Mac: $IP (iPhone має бути в тій самій Wi-Fi мережі)"

# 2. Backend
say "2/6 Запускаємо backend (PGlite + TLS з перевіркою сертифіката)"
mkdir -p "$LOCAL"
stop_backend >/dev/null
[[ -d "$POC/backend/node_modules" ]] || npm --prefix "$POC/backend" install --no-audit --no-fund
: > "$LOGFILE"
(cd "$POC/backend" && nohup node --import tsx src/dev.ts "$IP" --enroll "$HELPER_NAME" "$RECIPIENT_NAME" >>"$LOGFILE" 2>&1 & echo $! >"$PIDFILE")
for _ in $(seq 1 60); do
  grep -q "готовий на" "$LOGFILE" 2>/dev/null && break
  kill -0 "$(cat "$PIDFILE")" 2>/dev/null || { echo "Backend не запустився:"; cat "$LOGFILE"; exit 1; }
  sleep 1
done
grep -q "готовий на" "$LOGFILE" || { echo "Backend не відповів за 60 с. Лог: $LOGFILE"; exit 1; }
sed -n '$p' "$LOGFILE"
echo "Коди підключення діють 10 хвилин."

# 3. Збірка
HELPER_APP="$BUILD_DIR/Build/Products/Debug/PoruchHelper.app"
PHONE_APP="$BUILD_DIR/Build/Products/Debug-iphoneos/PoruchRecipient.app"
UDID=""
if (( ! NO_INSTALL )); then
  JSON="$(mktemp -t poruch-devices).json"
  if xcrun devicectl list devices --json-output "$JSON" >/dev/null 2>&1; then
    UDID="$(python3 - "$JSON" <<'PY' || true
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    if d["hardwareProperties"].get("reality") == "physical" and d["hardwareProperties"].get("platform") == "iOS" \
       and d["connectionProperties"].get("tunnelState") == "connected":
        print(d["hardwareProperties"]["udid"]); break
PY
)"
  fi
  rm -f "$JSON"
fi

if (( ! NO_BUILD )); then
  say "3/6 Генеруємо проєкт і збираємо Mac-застосунок"
  (cd "$POC/apple" && xcodegen generate --spec project.yml >/dev/null)
  xcodebuild -project "$POC/apple/Poruch.xcodeproj" -scheme PoruchHelper -destination 'platform=macOS' \
    -derivedDataPath "$BUILD_DIR" -allowProvisioningUpdates build -quiet
  if [[ -n "$UDID" ]]; then
    say "4/6 Збираємо застосунок для iPhone ($UDID)"
    xcodebuild -project "$POC/apple/Poruch.xcodeproj" -scheme PoruchRecipient -destination "id=$UDID" \
      -derivedDataPath "$BUILD_DIR" -allowProvisioningUpdates build -quiet
  else
    say "4/6 iPhone для збірки не потрібен"
    echo "Збірку для iPhone пропущено."
  fi
else
  say "3/6 Збірку пропущено (--no-build)"
fi

# 4. Встановлення
if (( NO_INSTALL )); then
  say "5/6 Встановлення пропущено (--no-install)"
elif [[ -z "$UDID" ]]; then
  say "5/6 iPhone не підключено"
  echo "Підключіть розблокований iPhone кабелем, довіртеся Mac і запустіть скрипт знову (або з --no-build)."
elif [[ -d "$PHONE_APP" ]]; then
  say "5/6 Встановлюємо «Поруч» на iPhone"
  xcrun devicectl device install app --device "$UDID" "$PHONE_APP"
else
  say "5/6 Немає зібраного застосунку для iPhone"
  echo "Запустіть без --no-build."
fi

# 5. Mac-застосунок
say "6/6 Відкриваємо Mac-застосунок"
[[ -d "$HELPER_APP" ]] || { echo "Немає $HELPER_APP. Запустіть без --no-build."; exit 1; }
pkill -x PoruchHelper 2>/dev/null || true
sleep 1
open --env "PORUCH_ENROLL_DIR=$LOCAL" "$HELPER_APP"

cat <<MSG

Готово. Що далі:
 1. На Mac «Поруч» сам підключиться як помічник і покаже QR «Підключити iPhone».
 2. Наведіть камеру iPhone на QR, відкрийте «Поруч» і підтвердьте підключення до сервера $IP.
 3. На Mac створіть сімейне коло та запрошення, на iPhone відкрийте запрошення й підтвердіть.
 4. На iPhone натисніть «Попросити допомогу» — на Mac з’явиться дзвінок; «Відповісти» починає розмову.
 5. Для демо з віртуальною помічницею Марією створіть запрошення на iPhone в меню «Мої помічники».
    У другому терміналі з кореня проєкту виконайте npm --prefix poc/backend run bot -- join '<посилання або токен>' і підтвердьте Марію на iPhone.
    Попросіть допомогу ще раз та виконайте npm --prefix poc/backend run bot -- accept раніше, ніж відповість помічник на Mac.
    Команди status, decline та end доступні через npm --prefix poc/backend run bot -- <команда>.
 6. Зупинити backend: bash poc/demo.sh --stop
Лог backend: $LOGFILE
MSG

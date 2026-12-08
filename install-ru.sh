#!/usr/bin/env bash
set -euo pipefail

# Скрипт для применения русского перевода к установленной программе autobrr/qui.
# Поскольку qui вшивает веб-интерфейс в Go-бинарник (//go:embed all:dist),
# скрипт скачивает исходники, добавляет русскую локализацию, собирает проект
# и заменяет установленный бинарник (с созданием резервной копии).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCALES_SRC="${SCRIPT_DIR}/locales/ru"
REPO_URL="https://github.com/autobrr/qui.git"

TARGET_BIN=""
GIT_REF=""
SOURCE_DIR=""
NO_RESTART=0
DRY_RUN=0
GLOSSARY_TMP=""

usage() {
  cat <<'EOF'
Использование: ./install-ru.sh [параметры]

Параметры:
  --bin <путь>         Путь к установленному бинарнику qui (по умолчанию ищется автоматически)
  --ref <тег/ветка>    Версия/тег/ветка GitHub-репозитория (по умолчанию берётся из версии qui или develop)
  --source <каталог>   Использовать уже скачанный каталог исходников qui вместо git clone
  --no-restart         Не перезапускать systemd-сервис qui после обновления бинарника
  --dry-run            Только проверить зависимости, пути и версию без сборки и замены файлов
  -h, --help           Показать эту справку
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bin)
      TARGET_BIN="$2"
      shift 2
      ;;
    --ref)
      GIT_REF="$2"
      shift 2
      ;;
    --source)
      SOURCE_DIR="$2"
      shift 2
      ;;
    --no-restart)
      NO_RESTART=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Неизвестный параметр: $1" >&2
      usage
      exit 1
      ;;
  esac
done

log() { echo "[qui-ru] $*"; }
err() { echo "[qui-ru] ОШИБКА: $*" >&2; exit 1; }

if [[ ! -d "${LOCALES_SRC}" ]]; then
  err "Не найдена папка с русским переводом: ${LOCALES_SRC}"
fi

# 1. Поиск установленного бинарника qui
if [[ -z "${TARGET_BIN}" ]]; then
  if command -v qui >/dev/null 2>&1; then
    TARGET_BIN="$(command -v qui)"
  else
    for p in /usr/local/bin/qui /usr/bin/qui "$HOME/.local/bin/qui"; do
      if [[ -x "$p" ]]; then
        TARGET_BIN="$p"
        break
      fi
    done
  fi
fi

if [[ -z "${TARGET_BIN}" || ! -x "${TARGET_BIN}" ]]; then
  err "Не удалось найти установленный бинарник qui. Укажите путь вручную через --bin /путь/к/qui"
fi
log "Найден установленный бинарник: ${TARGET_BIN}"

# 2. Определение версии установленного qui (если --ref не задан)
if [[ -z "${GIT_REF}" ]]; then
  RAW_VER="$("${TARGET_BIN}" --version 2>/dev/null || "${TARGET_BIN}" version 2>/dev/null || true)"
  # Ищем semver вида v1.2.3 или 1.2.3
  if [[ "${RAW_VER}" =~ (v?[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.]+)?) ]]; then
    DETECTED_VER="${BASH_REMATCH[1]}"
    [[ "${DETECTED_VER}" != v* ]] && DETECTED_VER="v${DETECTED_VER}"
    if git ls-remote --tags "${REPO_URL}" "refs/tags/${DETECTED_VER}" 2>/dev/null | grep -q "${DETECTED_VER}"; then
      GIT_REF="${DETECTED_VER}"
      log "Определена версия установленного qui: ${GIT_REF}"
    fi
  fi
  if [[ -z "${GIT_REF}" ]]; then
    GIT_REF="develop"
    log "Точный тег версии не определён, будет использована ветка: ${GIT_REF}"
  fi
fi

# 3. Проверка инструментов сборки
for cmd in git go node python3 curl; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    err "Не найден обязательный инструмент: ${cmd}. Нужны Go 1.27.3+, Node.js 24+, pnpm 12.23+, git, curl и python3."
  fi
done

PNPM_CMD="pnpm"
if ! command -v pnpm >/dev/null 2>&1; then
  if command -v corepack >/dev/null 2>&1; then
    log "pnpm не найден, пробуем включить через corepack..."
    corepack enable >/dev/null 2>&1 || true
  fi
  if ! command -v pnpm >/dev/null 2>&1; then
    if command -v npx >/dev/null 2>&1; then
      PNPM_CMD="npx --yes pnpm"
    else
      err "Не найден pnpm. Установите его: npm install -g pnpm"
    fi
  fi
fi

if [[ "${DRY_RUN}" -eq 1 ]]; then
  log "Режим --dry-run: проверки пройдены."
  log "  Бинарник: ${TARGET_BIN}"
  log "  Версия/ветка: ${GIT_REF}"
  log "  Файлы перевода: ${LOCALES_SRC}"
  exit 0
fi

# 4. Получение исходников
WORK_TMP=""
cleanup() {
  if [[ -n "${WORK_TMP}" && -d "${WORK_TMP}" ]]; then
    rm -rf "${WORK_TMP}"
  fi
  if [[ -n "${GLOSSARY_TMP}" && -d "${GLOSSARY_TMP}" ]]; then
    rm -rf "${GLOSSARY_TMP}"
  fi
}
trap cleanup EXIT

if [[ -z "${SOURCE_DIR}" ]]; then
  WORK_TMP="$(mktemp -d -t qui-ru-XXXXXX)"
  SOURCE_DIR="${WORK_TMP}/qui"
  log "Клонирование ${REPO_URL} (${GIT_REF})..."
  git clone --depth 1 --branch "${GIT_REF}" "${REPO_URL}" "${SOURCE_DIR}"
else
  [[ -d "${SOURCE_DIR}/web/src/i18n" ]] || err "Указанный каталог не похож на исходники qui: ${SOURCE_DIR}"
  log "Используются локальные исходники: ${SOURCE_DIR}"
fi

# 5. Синхронизация переводов с upstream и терминами qBittorrent
GLOSSARY_TMP="$(mktemp -d -t qui-ru-glossary-XXXXXX)"
curl --fail --location --silent --show-error --connect-timeout 10 --max-time 60 \
  https://raw.githubusercontent.com/qbittorrent/qBittorrent/master/src/lang/qbittorrent_ru.ts \
  --output "${GLOSSARY_TMP}/qbittorrent_ru.ts"
python3 "${SCRIPT_DIR}/scripts/sync-locales.py" "${SOURCE_DIR}" \
  --qbt-locale "${GLOSSARY_TMP}/qbittorrent_ru.ts"
python3 "${SCRIPT_DIR}/scripts/register-locale.py" "${SOURCE_DIR}"
python3 "${SCRIPT_DIR}/scripts/validate-locales.py" "${SOURCE_DIR}"
log "Язык 'ru' зарегистрирован в web/src/i18n/index.ts"

# 6. Сборка фронтенда
log "Сборка веб-интерфейса (pnpm install && pnpm build)..."
(
  cd "${SOURCE_DIR}/web"
  ${PNPM_CMD} install --frozen-lockfile || ${PNPM_CMD} install
  ${PNPM_CMD} build
)
rm -rf "${SOURCE_DIR}/internal/web/dist"
cp -r "${SOURCE_DIR}/web/dist" "${SOURCE_DIR}/internal/web/dist"

# 7. Сборка Go-бинарника
log "Сборка бинарника qui..."
BUILD_OUT="${SOURCE_DIR}/qui-ru-bin"
(
  cd "${SOURCE_DIR}"
  VERSION_STR="$(git describe --tags --always --dirty 2>/dev/null || echo "${GIT_REF}")"
  COMMIT_STR="$(git rev-parse HEAD 2>/dev/null || echo "unknown")"
  DATE_STR="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
  LDFLAGS="-s -w -X github.com/autobrr/qui/internal/buildinfo.Version=${VERSION_STR} -X github.com/autobrr/qui/internal/buildinfo.Commit=${COMMIT_STR} -X github.com/autobrr/qui/internal/buildinfo.Date=${DATE_STR}"
  go build -ldflags "${LDFLAGS}" -o "${BUILD_OUT}" ./cmd/qui
)

# 8. Бэкап и замена установленного бинарника
BACKUP_BIN="${TARGET_BIN}.bak.$(date +%Y%m%d%H%M%S)"
SUDO=""
if [[ ! -w "$(dirname "${TARGET_BIN}")" || ! -w "${TARGET_BIN}" ]]; then
  if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  else
    err "Нет прав на запись в ${TARGET_BIN} и не найден sudo."
  fi
fi

# Определяем активные systemd-сервисы qui (если есть)
ACTIVE_SERVICES=()
if [[ "${NO_RESTART}" -eq 0 ]] && command -v systemctl >/dev/null 2>&1; then
  while IFS= read -r svc; do
    [[ -n "${svc}" ]] && ACTIVE_SERVICES+=("${svc}")
  done < <(systemctl list-units --type=service --state=active --no-legend 'qui*' 2>/dev/null | awk '{print $1}')
fi

for svc in "${ACTIVE_SERVICES[@]}"; do
  log "Остановка сервиса ${svc}..."
  ${SUDO} systemctl stop "${svc}"
done

log "Создание резервной копии: ${BACKUP_BIN}"
${SUDO} cp -a "${TARGET_BIN}" "${BACKUP_BIN}"

log "Установка нового бинарника в ${TARGET_BIN}..."
${SUDO} install -m 0755 "${BUILD_OUT}" "${TARGET_BIN}"

for svc in "${ACTIVE_SERVICES[@]}"; do
  log "Запуск сервиса ${svc}..."
  ${SUDO} systemctl start "${svc}"
done

log "Готово! Русский язык установлен. Выберите 'Русский' в настройках интерфейса или меню выбора языка."
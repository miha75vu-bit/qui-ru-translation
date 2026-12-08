#!/bin/sh

set -u

REPO="miha75vu-bit/qui-ru-translation"
API_URL="https://api.github.com/repos/$REPO/releases/latest"
QUI_BIN="/opt/bin/qui"
QUI_INIT="/opt/etc/init.d/S99qui"
WORK_DIR="/tmp/qui-ru-install.$$"

err() {
    printf 'Ошибка: %s\n' "$*" >&2
}

cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT HUP INT TERM

case "$(uname -m 2>/dev/null)" in
    aarch64|arm64) ASSET_ARCH="arm64" ;;
    armv7*|armv6*) ASSET_ARCH="armv7" ;;
    x86_64|amd64) ASSET_ARCH="x86_64" ;;
    *)
        err "Для архитектуры $(uname -m 2>/dev/null) нет готовой сборки QUI. Поддерживаются ARM64, ARMv7 и x86_64."
        exit 1
        ;;
esac

[ -x "$QUI_BIN" ] || {
    err "QUI не найден в $QUI_BIN. Сначала установите его из меню Flashkeen."
    exit 1
}
command -v curl >/dev/null 2>&1 || {
    err "Не найден curl. Установите curl в Entware и повторите."
    exit 1
}
command -v sha256sum >/dev/null 2>&1 || {
    if command -v opkg >/dev/null 2>&1; then
        opkg update && opkg install coreutils-sha256sum || {
            err "Не удалось установить sha256sum."
            exit 1
        }
    else
        err "Не найден sha256sum."
        exit 1
    fi
}
command -v tar >/dev/null 2>&1 || {
    err "Не найден tar."
    exit 1
}

mkdir -p "$WORK_DIR" || {
    err "Не удалось создать временную папку."
    exit 1
}
release_json="$WORK_DIR/release.json"
if ! curl -fsSL --connect-timeout 10 --max-time 60 "$API_URL" -o "$release_json"; then
    err "Не удалось получить релиз русификации с GitHub. Проверьте соединение и при необходимости добавьте GitHub в обход."
    exit 1
fi

asset="qui_linux_${ASSET_ARCH}.tar.gz"
version=$(awk -F '"' '/"tag_name"[[:space:]]*:/ { print $4; exit }' "$release_json")
asset_url=$(awk -v asset="$asset" '
    /"browser_download_url"[[:space:]]*:/ {
        line = $0
        if (index(line, asset)) {
            sub(/.*"browser_download_url"[[:space:]]*:[[:space:]]*"/, "", line)
            sub(/".*/, "", line)
            print line
            exit
        }
    }
' "$release_json")
[ -n "$version" ] && [ -n "$asset_url" ] || {
    err "В релизе русификации не найден бинарник для linux_${ASSET_ARCH}."
    exit 1
}

archive="$WORK_DIR/$asset"
checksums="$WORK_DIR/checksums.txt"
if ! curl -fL --connect-timeout 10 --max-time 300 "$asset_url" -o "$archive"; then
    err "Не удалось скачать локализованный QUI."
    exit 1
fi
if ! curl -fL --connect-timeout 10 --max-time 30 "${asset_url%/*}/checksums.txt" -o "$checksums"; then
    err "Не удалось скачать контрольные суммы."
    exit 1
fi
expected=$(awk -v asset="$asset" '$2 == asset || $2 == "*" asset { print $1; exit }' "$checksums")
actual=$(sha256sum "$archive" | awk '{ print $1 }')
[ -n "$expected" ] && [ "$expected" = "$actual" ] || {
    err "Контрольная сумма QUI не совпала; установленный бинарник не изменён."
    exit 1
}

mkdir -p "$WORK_DIR/unpacked" || exit 1
tar -xzf "$archive" -C "$WORK_DIR/unpacked" || {
    err "Не удалось распаковать архив."
    exit 1
}
new_bin="$WORK_DIR/unpacked/qui"
[ -s "$new_bin" ] || {
    err "В архиве отсутствует бинарник qui."
    exit 1
}

printf 'Установить русифицированный QUI %s? [y/N]: ' "$version" > /dev/tty
IFS= read -r answer < /dev/tty || exit 1
case "$answer" in
    y|Y|д|Д) ;;
    *) echo "Отменено."; exit 0 ;;
esac

if [ -f "$QUI_INIT" ]; then
    "$QUI_INIT" stop || {
        err "Не удалось остановить QUI; бинарник не изменён."
        exit 1
    }
fi

backup="${QUI_BIN}.bak.$(date +%Y%m%d%H%M%S)"
cp -p "$QUI_BIN" "$backup" || {
    err "Не удалось создать резервную копию."
    [ -f "$QUI_INIT" ] && "$QUI_INIT" start || true
    exit 1
}
new_tmp="${QUI_BIN}.new.$$"
if ! cp "$new_bin" "$new_tmp" || ! chmod 755 "$new_tmp" || ! mv -f "$new_tmp" "$QUI_BIN"; then
    rm -f "$new_tmp"
    [ -f "$QUI_INIT" ] && "$QUI_INIT" start || true
    err "Не удалось заменить бинарник; предыдущая версия сохранена в $backup."
    exit 1
fi

if [ -f "$QUI_INIT" ] && ! "$QUI_INIT" start; then
    cp -p "$backup" "$QUI_BIN" || {
        err "Запуск не удался, и откат бинарника тоже не удался. Резервная копия: $backup"
        exit 1
    }
    "$QUI_INIT" start || true
    err "Локализованный QUI не запустился; восстановлен предыдущий бинарник."
    exit 1
fi

echo "QUI $version установлен. Выберите «Русский» в настройках языка."
echo "Резервная копия: $backup"

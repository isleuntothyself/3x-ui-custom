#!/bin/bash
set -Eeuo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
self=$(readlink -f -- "$0")
umask 077
fail() { echo "Ошибка — $*" >&2; exit 1; }
expected=609c21e52f1d8d9c5bdaac1a0684b149b0907953454f6bec42ccbbfa09391401
digest() { sha256sum "$1" | cut -d' ' -f1; }
extract() {
    local line
    line=$(awk '/^__BINARY__$/ {print NR+1; exit}' "$self")
    [[ -n "$line" ]] || fail "Нужен полный файл установщика .run"
    tail -n +"$line" "$self" | gzip -dc > "$1"
    [[ $(digest "$1") == "$expected" ]] || fail "Повреждён файл сборки"
    chmod 755 "$1"
}
if [[ ${1:-} == --verify ]]; then
    tmp=$(mktemp)
    trap 'rm -f -- "$tmp"' EXIT
    extract "$tmp"
    echo "SHA-256 сборки проверен"
    exit 0
fi
[[ $EUID == 0 ]] || fail "Запустите через sudo bash"
[[ $(uname -m) == x86_64 ]] || fail "Нужен сервер x86_64"
app=/usr/local/x-ui/x-ui
db=/etc/x-ui
unit=x-ui.service
[[ -f $app && ! -L $app && -s $db/x-ui.db && ! -L $db/x-ui.db ]] || fail "Нужна стандартная установка 3x-ui с SQLite"
exec 9>/run/lock/3x-ui-balancer.lock
flock -n 9 || fail "Установка уже выполняется"
cd /usr/local/x-ui
systemctl is-active --quiet "$unit" || fail "Служба x-ui не запущена"
pid=$(systemctl show -p MainPID --value "$unit")
[[ $pid =~ ^[1-9][0-9]*$ && /proc/$pid/exe -ef $app ]] || fail "Служба запущена из другого файла"
envfile=/proc/$pid/environ
[[ -r $envfile ]] || fail "Не удаётся определить настройки базы"
while IFS= read -r -d '' item; do
    case "$item" in
      XUI_DB_FOLDER=|XUI_DB_FOLDER=/etc/x-ui|XUI_DB_FOLDER=/etc/x-ui/|XUI_DB_TYPE=|XUI_DB_TYPE=sqlite) ;;
      XUI_DB_FOLDER=*|XUI_DB_TYPE=*) fail "Нестандартная база данных" ;;
    esac
done < "$envfile"
if [[ $(digest "$app") == "$expected" ]]; then echo "Эта сборка уже установлена"; exit 0; fi
version=$("$app" -v)
[[ $version == 3.11.0 || $version == v3.11.0 ]] || fail "Установлена версия $version. Нужна 3.11.0"
work=$(mktemp -d /usr/local/x-ui/.balancer.XXXXXXXX)
restart=0
replace=0
cleanup() {
    local status=$?
    trap - EXIT
    trap '' INT TERM HUP
    set +e
    if ((restart)); then
        echo "Возвращаю прежнюю версию панели" >&2
        if ((replace)); then
            systemctl stop "$unit"
            mv -fT "$work/old" "$app" || { echo "Ошибка отката. Резервная копия в $backup" >&2; exit 1; }
        fi
        systemctl reset-failed "$unit" 2>/dev/null
        systemctl start "$unit" || echo "Проверьте journalctl -u x-ui" >&2
    fi
    rm -f -- "$work/new" "$work/old"
    rmdir "$work"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
extract "$work/new"
[[ $("$work/new" -v) == 3.11.0 ]] || fail "Сборка несовместима с системой"
backup=$(mktemp -d /var/backups/3x-ui-balancer.XXXXXXXX)
echo "Резервная копия в $backup"
cp -a "$app" "$backup/x-ui"
ln "$app" "$work/old"
echo "Останавливаю службу x-ui…"
restart=1
systemctl stop "$unit"
echo "Копирую базу и настройки…"
cp -a "$db" "$backup/etc-x-ui"
echo "Устанавливаю сборку 3.11.0 с описанием в JSON и клиентским балансировщиком v4…"
replace=1
mv -fT "$work/new" "$app"
systemctl start "$unit"
newpid=$(systemctl show -p MainPID --value "$unit")
echo "Проверяю службу в течение 10 секунд…"
for attempt in {1..10}; do
    sleep 1
    systemctl is-active --quiet "$unit" || fail "Служба остановилась"
    [[ $newpid == "$(systemctl show -p MainPID --value "$unit")" && /proc/$newpid/exe -ef $app ]] || fail "Служба перезапустилась"
done
restart=0
echo "Готово. Обновите страницу /panel/settings#subscription-balancers"
exit 0
__BINARY__

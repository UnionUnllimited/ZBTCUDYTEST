#!/bin/sh
# ═══════════════════════════════════════════════════════════════════
#  Titan Router — всё, что делается при загрузке
#
#  Вынесено сюда из /etc/rc.local, и вот почему это принципиально.
#
#  /etc/rc.local перечислен в /lib/upgrade/keep.d — то есть sysupgrade
#  его сохраняет. Значит на любом уже прошитом роутере он остаётся тем,
#  с которым устройство прошили ПЕРВЫЙ раз, и никакая последующая
#  прошивка его не меняет. Все наши правки в нём за всё время до
#  работающих роутеров не доехали.
#
#  Вскрылось 31.08.2026: нашёлся роутер, который стучался на
#  origin.all-streams-24.ru — адрес, заменённый на pandora361.online
#  задолго до того. Прошивки он получал, а rc.local — нет.
#
#  /usr/bin в keep.d не входит и целиком приезжает из образа. Поэтому
#  здесь может лежать что угодно и меняться сколько угодно, а rc.local
#  сводится к одной строке вызова и больше правок не требует никогда.
# ═══════════════════════════════════════════════════════════════════

LOG_TAG="titan_boot"

# confdir из /etc/config/dhcp обязан существовать, иначе dnsmasq не
# стартует вообще и валится в crash loop. Каталог держится на одном
# файле atlanta.conf — если тот пропал, каталог исчезает вместе с ним.
mkdir -p /etc/dnsmasq.d

MAC=$(cat /sys/class/net/br-lan/address 2>/dev/null | tr -d ':' | tr 'A-F' 'a-f')
if [ -z "$MAC" ]; then
    logger -t "$LOG_TAG" "нет MAC br-lan — пароль и FRP не настроены"
    exit 0
fi

# ── SSH: the fleet key only ──────────────────────────────────────
# The root password used to be derived from the MAC with a salt kept in
# this public repository, and the tunnel let anyone reach port 22: anyone
# could log in as root. Now the support key is the only way in: password
# logins are off and the root password is random (that closes LuCI too).
KEY="$(cat /usr/share/titan/support.pub 2>/dev/null)"
if [ -n "$KEY" ]; then
    mkdir -p /etc/dropbear
    touch /etc/dropbear/authorized_keys
    chmod 600 /etc/dropbear/authorized_keys
    grep -qF "$KEY" /etc/dropbear/authorized_keys || echo "$KEY" >> /etc/dropbear/authorized_keys
    if [ ! -f /etc/titan/.root_random ]; then
        P=$(od -An -tx1 -N12 /dev/urandom 2>/dev/null | tr -d ' \n')
        if [ "${#P}" -ge 24 ] && printf '%s\n%s\n' "$P" "$P" | passwd root >/dev/null 2>&1; then
            mkdir -p /etc/titan && touch /etc/titan/.root_random
        else
            logger -t "$LOG_TAG" "не удалось задать случайный пароль root"
        fi
        P=""
    fi
    CHANGED=0
    for S in $(uci -q show dropbear | sed -n 's/^\(dropbear\.[^.=]*\)=dropbear$/\1/p'); do
        [ "$(uci -q get "$S.PasswordAuth")" = off ] || { uci set "$S.PasswordAuth=off"; CHANGED=1; }
        [ "$(uci -q get "$S.RootPasswordAuth")" = off ] || { uci set "$S.RootPasswordAuth=off"; CHANGED=1; }
    done
    if [ "$CHANGED" = 1 ]; then
        uci commit dropbear
        /etc/init.d/dropbear restart
    fi
    rm -f /tmp/root_pass.txt
else
    logger -t "$LOG_TAG" "нет ключа поддержки — вход по паролю оставлен"
fi

# ── FRP ──────────────────────────────────────────────────────────
# Конфиг собирает titan_frpc_conf.sh, туда же ходит frpc_watchdog.sh.
/usr/bin/titan_frpc_conf.sh --force
/etc/init.d/frpc restart

# Проверку таблицы nftables здесь не делаем.
# Пробовали — фоновый блок с sleep не переживает завершения rc.local,
# procd прибивает группу процессов. Сторож живёт в cron:
# usr/bin/titan_pw_check.sh, раз в минуту.

exit 0

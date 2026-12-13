"""Run with python3 tests/firmware.py. Requires Node.js and Bash (Git Bash on Windows).
Only selected functions are exercised. Commands that touch devices are mocked.
"""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

here = Path(__file__).resolve().parent
files = here.parent / 'files-common'
bash = os.environ.get('TITAN_TEST_BASH') or (
    r'C:\Program Files\Git\bin\bash.exe' if os.name == 'nt' else shutil.which('bash'))


def read(name):
    return (files / name).read_text('utf-8')


def section(src, first, after):
    start = src.index(first)
    return src[start:src.index(after, start)] + '\n'


def functions(src, names):
    blocks = []
    for name in names.split():
        start = re.search(r'^' + name + r'\(\)\s*\{', src, re.M).start()
        line = src[start:src.index('\n', start)]
        end = src.index('\n', start) if line.endswith('}') else src.index('\n}', start) + 2
        blocks.append(src[start:end] + '\n')
    return ''.join(blocks)


titan = read('usr/bin/titan')
panel = read('www/cgi-bin/panel')
ota = read('usr/bin/titan_ota.sh')
install = read('etc/uci-defaults/60_atlanta_panel')
radio = read('etc/uci-defaults/62_titan_wifi_reg')
migrate = read('etc/uci-defaults/70_titan')
passed = 0

INIT = r'''
set -u
ETC=./etc/titan
ACT=$ETC/active
LISTS=$ETC/lists
RUN=./run
STG=$RUN/stage
SHARE=./share
mkdir -p "$RUN" "$ACT" "$LISTS" "$SHARE" ./etc/config ./etc/dropbear ./tmp
echo config > "$ACT/config.json"
echo list > "$LISTS/ru-blocked.txt"
log(){ echo "$*" >> "$RUN/log"; }
logger(){ :; }
lock_take(){ return 0; }
lock_free(){ :; }
curl(){ return 1; }
now(){ echo 10000; }
uci(){ return 0; }
rm(){
    case "$1" in -rf) [ "$2" = "$STG" ] || exit 80; return 0;; -f) shift;; *) exit 81;; esac
    for target in "$@"; do
        case "$target" in ./run/*|./etc/titan/*|./tmp/*) if [ -f "$target" ]; then unlink "$target"; fi;; *) exit 82;; esac
    done
}
flag(){ if [ -f "$1" ]; then printf 1; else printf 0; fi; }
check(){
    if [ "$2" != "$3" ]; then echo "FAIL $1: got [$2] expected [$3]" >&2; exit 1; fi
    echo "ok $1"
}
'''


def run(body):
    global passed
    env = {k:v for k,v in os.environ.items() if k.upper() in
           {'SYSTEMROOT','WINDIR','TEMP','TMP','PATH','COMSPEC','LANG'}}
    env['LC_ALL'] = 'C.UTF-8'
    with tempfile.TemporaryDirectory(prefix='titan-', dir=here) as tmp:
        result = subprocess.run([bash, '--noprofile', '--norc', '-s'], cwd=tmp, env=env,
                                input=(INIT + '\n' + body + '\n').encode(), capture_output=True, timeout=60)
    lines = result.stdout.decode().splitlines()
    if result.returncode or result.stderr or not lines or any(not s.startswith('ok ') for s in lines):
        raise RuntimeError((lines[-4:], result.returncode, result.stderr.decode(errors='replace')))
    passed += len(lines)


# Exercise both CGI entry points at the UCI write boundary.
run(functions(panel, 'strip_newlines trim_spaces is_ascii is_ascii_nospace len_ge_8 wifi_prefix stage_wifi') + r'''
redir(){ echo rejected; exit 0; }
uci(){
    if [ "$2" = get ] && [ "$3" = wireless.default_radio0.ssid ]; then echo "$old"; fi
    if [ "$2" = set ]; then case "$3" in
      *.ssid=*) echo "$3" | cut -d= -f2-;;
      *) echo "$3" >> "$RUN/writes";;
    esac; fi
    return 0
}
FORM_key_24=example01
FORM_key_5=example01
old=Titan-Home
FORM_ssid_24=One
FORM_ssid_5=Two
check coupled "$(stage_wifi sheet)" "$(printf 'Titan-One\nTitan-Two')"
old=Home
check custom "$(stage_wifi sheet)" "$(printf 'One\nTwo')"
FORM_ssid_24=''
check skipped "$(stage_wifi wizard)" ''
old=Titan-Home
for n in 23 24 25; do
    FORM_ssid_24=$(printf "%0*d" "$n" 1)
    FORM_ssid_5="$FORM_ssid_24-5G"
    for mode in wizard sheet; do
        : > "$RUN/writes"
        result=$(stage_wifi "$mode")
        if [ "$n" = 23 ]; then
            check "$mode/$n" "$(echo "$result" | tail -n 1)" "Titan-$FORM_ssid_5"
        else
            check "$mode/$n" "$result" rejected
            check "no partial write/$mode/$n" "$(cat "$RUN/writes")" ''
        fi
    done
done
''')

# Keep WAN independent of the VPN switch, and missing probes distinct from failures.
watch = functions(titan, 'cmd_watch node_states sub_id sub_url sub_pending is_unpaid')
watch = watch.replace('/etc/init.d/titan restart', 'mock_restart')
run(watch + r'''
enabled=1; server=auto; wan=up; dns=up; verdict=none; METRICS=fixture
cfg(){ case "$1" in enabled) echo "$enabled";; server) echo "$server";; sub_url) echo "$source";; esac; }
source=one
echo "source=$(sub_id one)" > "$ETC/sub.info"
wan_ok(){ [ "$wan" = up ]; }
dns_ok(){ [ "$dns" = up ]; }
pidof(){ return 0; }
uptime_s(){ echo 360; }
settle_mark(){ :; }
net_down(){ echo down >> "$RUN/net"; }
net_up(){ echo up >> "$RUN/net"; }
net_check(){ :; }
devices_sync(){ :; }
mock_restart(){ :; }
apply_overrides(){ :; }
nfqws_cmdline(){ :; }
nfqws_running(){ return 1; }
svc_mode(){ echo vpn; }
update_every(){ echo "$1" > "$RUN/retry"; }
curl(){ [ "$verdict" != none ] && echo fixture; }
jsonfilter(){
    if [ "$1" = -i ]; then printf 'p-1\np-2\n'; return; fi
    case "$2" in
        *p-2*outbound_tag*) [ "$verdict" != partial ] && echo p-2;;
        *outbound_tag*) echo p-1;;
        *p-1*alive*) [ "$verdict" = first ] && echo true;;
        *p-2*alive*) [ "$verdict" = second ] && echo true;;
    esac
}
sample(){
    cmd_watch
    printf '%s%s' "$(flag "$RUN/all_dead")" "$(flag "$RUN/nodes_unknown")"
}
check unprobed "$(sample)" 01
verdict=partial; check partial "$(sample)" 01
verdict=dead; check outage "$(sample)" 10
verdict=none; check missing "$(sample)" 11
check no-false-recovery "$(grep -c 'nodes answer again' "$RUN/log")" 0
server=p-1; verdict=second; check recovered "$(sample)" 00
check one-recovery "$(grep -c 'nodes answer again' "$RUN/log")" 1
check fallback "$(flag "$RUN/server_fallback")" 1
verdict=first; cmd_watch
check restored "$(flag "$RUN/server_fallback")" 0
wan=down; cmd_watch; check down "$(flag "$RUN/wan_down")" 1
enabled=0; wan=up; cmd_watch; check recovered-while-off "$(flag "$RUN/wan_down")" 0
enabled=1; wan=down; cmd_watch; wan=up; cmd_watch
check recovered-while-on "$(flag "$RUN/wan_down")" 0
dns=down; cmd_watch; check first-dns-failure "$(flag "$RUN/failopen")" 0
cmd_watch; check second-dns-failure "$(flag "$RUN/failopen")" 1
dns=up; cmd_watch; check dns-restored "$(flag "$RUN/failopen")" 0
check network-transitions "$(cat "$RUN/net")" "$(printf 'down\nup')"
echo none > "$RUN/retry"; cmd_watch; check idle "$(cat "$RUN/retry")" none
source=two; cmd_watch; check changed-while-busy "$(cat "$RUN/retry")" 300
source=one; echo none > "$RUN/retry"; echo download > "$ETC/last_error"; cmd_watch
check retry-download "$(cat "$RUN/retry")" 300
echo regen > "$ETC/last_error"; echo none > "$RUN/retry"; cmd_watch
check retry-generation "$(cat "$RUN/retry")" 300
cmd_update(){ echo "$1" > "$RUN/bootstrap"; }
: > "$ACT/config.json"
wan=down; enabled=0; cmd_watch
check disabled-bootstrap "$(flag "$RUN/bootstrap")" 0
enabled=1; cmd_watch
check first-boot "$(cat "$RUN/bootstrap")" sub
check wan-probe-independent "$(flag "$RUN/wan_down")" 1
''')

# Test the update path through actual fetch_sub, generation and publication.
# Only downloads, list fetching, ucode, Xray and UCI are simulated.
run(functions(titan, 'cmd_update fetch_policy fetch_sub sub_url sub_id sub_pending hdr '
              'policy_file regen publish_candidate expired_by_header') + r'''
source=one; server=p-1; POLICY_NEW=''; REGEN_CHANGED=0
cfg(){ case "$1" in server) echo "$server";; sub_url) echo "$source";; policy_url) echo policy;; esac; }
uci(){ if [ "$1" = set ]; then server=$(echo "$2" | cut -d= -f2); fi; return 0; }
download=ok; policy=v2; XRAY=validate; accepted=yes; remap=p-2
body='synthetic subscription data A'
echo "$body" > "$ETC/sub.raw"
echo v1 > "$ETC/policy.json"
echo v1 > "$ACT/config.json"
fetch(){
    if [ "$1" = policy ]; then echo "$policy" > "$2"; return; fi
    [ "$download" = ok ] || return 1
    echo "$body" > "$2"
    echo 'subscription-userinfo: expire=0' > "$3"
}
update_lists(){ :; }
set_unpaid(){ :; }
service_restart(){ echo restart >> "$RUN/services"; }
build_proxy4(){ echo test > "$1"; }
load_proxy4(){ :; }
validate(){ [ "$accepted" = yes ]; }
jsonfilter(){
    case "$4" in
      *@.version*) echo 1;;
      *server_map*) echo "$remap";;
    esac
}
ucode(){
    cp "$3" "$STG/config.json.new"
    echo nodes > "$STG/nodes.json.new"
    echo '{}' > "$STG/gen.json"
    : > "$STG/youtube.hosts.new"
    : > "$STG/discord.hosts.new"
    echo gen >> "$RUN/gens"
}
download=bad
cmd_update sub force && exit 2
check fetch-failure "$(cat "$ETC/last_error")" download
check keep-config "$(cat "$ACT/config.json")" v1
download=ok; accepted=no
cmd_update sub && exit 3
check rejected-policy "$(cat "$ETC/policy.json")" v1
check rejected-config "$(cat "$ACT/config.json")" v1
check rejected-pin "$server" p-1
accepted=yes
cmd_update sub || exit 4
check apply-policy-only "$(cat "$ACT/config.json")" v2
check publish-policy "$(cat "$ETC/policy.json")" v2
check manual-pin "$server" p-2
check remove-error "$(flag "$ETC/last_error")" 0
check restarts "$(grep -c restart "$RUN/services")" 1
sub_pending && exit 5
cmd_update sub || exit 6
check same-body-no-generation "$(grep -c gen "$RUN/gens")" 2
remap=auto; body='synthetic subscription data B'; policy=v3
cmd_update sub || exit 7
check removed-node "$server" auto
check changed-body "$(cat "$ACT/config.json")" v3
cmd_update full || exit 8
check full-regenerates "$(grep -c gen "$RUN/gens")" 4
''')

# Exercise the original fresh-install decision, handoff and radio script.
detect = section(install, 'MARKER="/etc/titan_installed"', '# Per-router credentials')
handoff = section(install, 'rm -f /tmp/titan_wifi_fresh', '# ── Финальный')
channels = section(radio, 'WIFI_CHANGED=0', 'exit 0')
def localize(s):
    return s.replace('/etc/', './etc/').replace('/tmp/', './tmp/')


run(r'''
uci(){
    case "$2" in
      show) printf 'wireless.radio0=wifi-device\nwireless.radio1=wifi-device\n';;
      get) case "$3" in
         *.country) echo RU;; *.pass) echo admin;;
         *radio0.band) echo 2g;; *radio1.band) echo 5g;;
         *radio0.channel) echo 1;; *radio1.channel) echo 36;; esac;;
      set) echo "$3";;
    esac
}
setup(){
''' + localize(detect + handoff) + '}\nchannels(){\n' + localize(channels) + r'''
}
check no-handoff "$(channels)" ''
setup
check fresh "$(channels)" "$(printf 'wireless.radio0.channel=auto\nwireless.radio1.channel=149')"
check single-use "$(channels)" ''
setup
check upgrade "$(channels)" ''
unlink ./etc/titan_installed
echo existing > ./etc/config/passwall
setup
check legacy-upgrade "$(channels)" ''
''')

run('TAG=setup\nmigrate(){\n' + section(migrate, 'if [ "$(uci -q get titan.main.migrated)', '# ── PassWall leftovers') + r'''
}
uci(){
    case "$2" in
      get) case "$3" in
         titan.main.migrated) echo "$migrated";;
         *.url) echo fixture;;
         *.filter_keep_list) echo 'first second';;
         *.user_agent) echo device;;
      esac;;
      set) echo "$3";;
    esac
}
migrated=0; check migration "$(migrate | head -n1)" titan.main.sub_url=fixture
migrated=1; check migrated "$(migrate)" ''
''')

# Run the actual first-boot decision together with the protected settings.
# With any single sign of a previous installation, none of those fields may change.
password = section(install, 'if [ "$FRESH" = 1 ] && [ "$PANEL_PASS"', '# ── Адрес манифеста')
network = section(install, 'if [ "$FRESH" = 0 ]; then\nstep "[6/8]', 'rm -f /www/cgi-bin/atl_netstatus')
wizard = section(install, 'if [ "$FRESH" = 0 ] && [ -z "$(uci -q get atl_panel.main.setup_done', '# ── Маркер установки')
run(r'''
step(){ :; }
info(){ :; }
ok(){ :; }
uci(){
    case "$2" in
      get) case "$3" in
         atl_panel.main.ota_url) if [ "$sign" = ota ]; then echo configured; fi;;
         atl_panel.main.pass) if [ "$sign" = password ]; then echo custom; else echo admin; fi;;
         network.lan.ipaddr) echo 192.0.2.45;;
         atl_panel.main.setup_done) printf '%s' "$done_flag";;
         wireless.radio1.type) echo mac80211;;
         wireless.default_radio*) return 1;;
      esac;;
      set) echo "$3";;
    esac
}
configure(){
    PANEL_PASS=example01; WIFI_KEY=example02; WIFI_SSID_24=Titan-TEST; WIFI_SSID_5=Titan-TEST-5G
    LAN_IP=192.0.2.1; LAN_MASK=255.255.255.0
''' + localize(detect + password + network + wizard) + r'''
}
sign=new; done_flag=''
new_settings="$(configure)"
for setting in atl_panel.main.pass=example01 wireless.default_radio0.ssid=Titan-TEST \
        wireless.default_radio1.ssid=Titan-TEST-5G wireless.default_radio0.key=example02 \
        wireless.default_radio1.key=example02 network.lan.ipaddr=192.0.2.1; do
    check "first-boot-$setting" "$(printf '%s\n' "$new_settings" | grep -Fxc "$setting")" 1
done
check wizard-needed "$(printf '%s\n' "$new_settings" | grep -c 'setup_done')" 0
for sign in ota password marker legacy hostkey; do
    case "$sign" in
      marker) echo yes > ./etc/titan_installed;;
      legacy) echo legacy > ./etc/config/passwall;;
      hostkey) echo fixture > ./etc/dropbear/dropbear_mock_host_key;;
    esac
    done_flag=''
    check "preserve-$sign" "$(configure)" 'atl_panel.main.setup_done=1'
    for done_flag in 0 1; do
        check "keep-wizard-$sign-$done_flag" "$(configure)" ''
    done
    case "$sign" in
      marker) unlink ./etc/titan_installed;;
      legacy) unlink ./etc/config/passwall;;
      hostkey) unlink ./etc/dropbear/dropbear_mock_host_key;;
    esac
done
''')

# The message a user sees must reflect the most pressing issue.
hero = section(panel, 'HERO_CLASS="ok"; HERO_TITLE=', 'ES_VPN_SHORT=')
run(r'''
status(){
    WAN_HAS_IP=$1; LINE_DOWN=$2; SUB_UNPAID=$3; FAIL_OPEN=$4; NODES_UNKNOWN=$5; NODES_DOWN=$6
    BYPASS_DOT=$7; YT_DOT=$8; DC_DOT=$9; SUB_EXPIRE_TXT=''
''' + hero + r'''
    echo "$HERO_CLASS $HERO_TITLE"
}
check cable-first "$(status 0 0 1 1 1 1 ok warn warn)" 'bad Нет интернета'
check line-first "$(status 1 1 1 1 1 1 ok warn warn)" 'bad Нет интернета'
check unpaid "$(status 1 0 1 1 1 1 ok warn warn)" 'bad Подписка не оплачена'
check recovering "$(status 1 0 0 1 1 1 ok warn warn)" 'warn VPN временно не работает'
check measurements-pending "$(status 1 0 0 0 1 1 ok warn warn)" 'warn Проверяем серверы VPN'
check unreachable "$(status 1 0 0 0 0 1 ok warn warn)" 'warn Серверы VPN не отвечают'
check disabled "$(status 1 0 0 0 1 1 off warn warn)" 'warn VPN выключен'
check youtube "$(status 1 0 0 0 0 0 ok warn ok)" 'warn Настраиваем YouTube и Discord'
check discord "$(status 1 0 0 0 0 0 ok ok warn)" 'warn Настраиваем YouTube и Discord'
check online "$(status 1 0 0 0 0 0 ok ok ok)" 'ok Всё работает'
''')

# Stop at the branch boundary, before any reset operations. A press alone does nothing.
button = read('etc/hotplug.d/button/00-atlanta')
decision = section(button, '[ "$BUTTON" = "reset"', 'logger -t titan "СБРОС')
run(r'''
sleep(){ :; }
reboot(){ echo restart; }
press(){
    BUTTON=$1; ACTION=$2; SEEN=$3
''' + decision + r'''
    echo reset
}
check other-key "$(press wps released 5)" ''
check held "$(press reset pressed 5)" ''
check short-press "$(press reset released 0)" restart
check two-seconds "$(press reset released 2)" restart
check three-seconds "$(press reset released 3)" reset
check long-press "$(press reset released 10)" reset
''')

# The wrapper distinguishes a saved subscription awaiting retry from a save error.
wrapper = read('usr/bin/apply_sub.sh').replace('/usr/bin/titan sub', 'fake_sub')
run(r'''
fake_sub(){ echo "$1"; return "$result"; }
apply(){
''' + wrapper + r'''
}
report(){ (apply "$1"); echo "rc=$?"; }
link='https://example.invalid/fixture'
result=0
check missing-url "$(report '')" "$(printf 'ERROR: no URL\nrc=1')"
check applied "$(report "$link")" "$(printf 'OK\nrc=0')"
result=1
check pending "$(report "$link")" "$(printf 'SAVED, waiting for retry\nrc=1')"
result=2
check write-failure "$(report "$link")" "$(printf 'ERROR: could not save subscription\nrc=1')"
''')

# Execute the version and integrity gates without running any updater.
control = section(ota, 'NEW_VER="$(jget', '# ── Место под образ')
control = control.replace('/tmp/sysinfo/board_name', './board').replace('/sys/class/net/br-lan/address', './address')
verify = section(ota, 'GOT="$(sha256sum', '# ── Установка')
run(functions(ota, 'die') + r'''
STATE_FILE="$ETC/state"; VERSION_FILE="$ETC/version"
echo 256 > "$VERSION_FILE"
echo fixture > ./board
echo 010203040506 > ./address
jget(){
    case "$2" in
       version) echo "$ver";;
       rollout) echo "$share";;
       url|sha256|size) if [ "$image" = yes ]; then echo fixture; fi;;
    esac
}
set_status(){ echo "$1"; }
say(){ :; }
cleanup(){ :; }
gate(){
''' + control + r'''
    echo next
}
ver=256; MODE=auto; share=100; image=yes
check current "$(gate)" no_update
ver=255; check downgrade "$(gate)" no_update
ver=257; image=no; check missing-image "$(gate)" no_image
image=yes; share=0; check rollout "$(gate)" not_in_rollout
share=100; MODE=check; check available "$(gate)" update_available
MODE=auto; echo '257 2' > "$STATE_FILE"; check third "$(gate)" next
echo '257 3' > "$STATE_FILE"; check fourth "$(gate)" attempt_limit
IMG=./image; echo fixture > "$IMG"
sysupgrade(){ [ "$1" = -T ] && [ "$compatible" = yes ]; }
preflight(){
''' + verify + r'''
    echo ready
}
SHA=bad; compatible=yes; check checksum "$(preflight)" sha_mismatch
SHA=$(sha256sum "$IMG" | cut -d' ' -f1); compatible=no
check incompatible "$(preflight)" flash_failed
compatible=yes; check accepted "$(preflight)" ready
''')
print('Firmware checks passed:', passed, flush=True)
subprocess.run(['node', str(here/'panel.cjs')], check=True)

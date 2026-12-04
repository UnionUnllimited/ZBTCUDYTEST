#!/bin/sh
# ═══════════════════════════════════════════════════════════════════
#  Remote control of the tunnel for the server and the bot.
#
#  Same commands and the same one-line JSON as in the PassWall days,
#  so callers need no changes:
#    list        state, changes nothing
#    use <id>    make a node active ("auto" = balancer)
#    on | off    tunnel on/off
#
#  Node switching is live through the xray API: no restart, open
#  connections survive. The balancer keeps its old name, TitanSwitch,
#  because callers label "Auto" by it.
# ═══════════════════════════════════════════════════════════════════

set -u

NODES=/etc/titan/active/nodes.json

json_escape() {
	printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/[[:cntrl:]]/ /g'
}

fail() {
	printf '{"ok":false,"error":"%s"}\n' "$1"
	exit 1
}

node_ids() {
	[ -s "$NODES" ] && jsonfilter -i "$NODES" -e '@[*].tag' 2>/dev/null
}

state_json() {
	_cur="$(uci -q get titan.main.server)"; [ -n "$_cur" ] || _cur=auto
	if [ "$(uci -q get titan.main.enabled)" = 1 ]; then _en=true; else _en=false; fi
	printf '{"ok":true,"enabled":%s,"current":"%s","nodes":[{"id":"auto","name":"TitanSwitch"}' \
		"$_en" "$(json_escape "$_cur")"
	_i=0
	for _id in $(node_ids); do
		_nm="$(jsonfilter -i "$NODES" -e "@[$_i].name" 2>/dev/null)"
		[ -n "$_nm" ] || _nm="$_id"
		printf ',{"id":"%s","name":"%s"}' "$(json_escape "$_id")" "$(json_escape "$_nm")"
		_i=$((_i + 1))
	done
	printf ']}\n'
}

CMD="${1:-}"
case "$CMD" in
list)
	[ -n "$(node_ids)" ] || fail "no_nodes"
	state_json
	;;
use)
	WANT="${2:-}"
	[ -n "$WANT" ] || fail "bad_usage"
	[ -n "$(node_ids)" ] || fail "no_nodes"
	if [ "$WANT" != auto ] && ! node_ids | grep -qx "$WANT"; then
		logger -t access_ctl "use $WANT: no such node"
		fail "unknown_node"
	fi
	/usr/bin/titan server "$WANT" >/dev/null 2>&1 || fail "commit_failed"
	logger -t access_ctl "use $WANT: applied"
	state_json
	;;
on|off)
	# The restart takes a few seconds; answer first, apply in the background.
	if command -v setsid >/dev/null 2>&1; then
		setsid /usr/bin/titan "$CMD" >/dev/null 2>&1 &
	else
		/usr/bin/titan "$CMD" >/dev/null 2>&1 &
	fi
	[ "$CMD" = on ] && uci -q set titan.main.enabled=1 || uci -q set titan.main.enabled=0
	logger -t access_ctl "$CMD: applied"
	state_json
	;;
*)
	printf 'usage: %s list | use <id> | on | off\n' "$0" >&2
	fail "bad_usage"
	;;
esac

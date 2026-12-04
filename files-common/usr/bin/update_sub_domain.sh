#!/bin/sh
# Kept for the bot and support tooling: move the subscription to a new
# domain while keeping the token, or set a full new URL.
# Usage: update_sub_domain.sh <new-domain | https://full/url>
NEW="$1"
[ -z "$NEW" ] && echo "ERROR: give a new domain or a full URL" && exit 1
CURRENT_URL="$(uci -q get titan.main.sub_url)"
case "$NEW" in
	http://*|https://*) NEW_URL="$NEW" ;;
	*)
		case "$CURRENT_URL" in ""|__*) echo "ERROR: no current subscription URL"; exit 1 ;; esac
		TAIL="$(echo "$CURRENT_URL" | sed 's|https\{0,1\}://[^/]*||')"
		NEW_URL="https://${NEW}${TAIL}" ;;
esac
echo "Current URL: $CURRENT_URL"
echo "New URL:     $NEW_URL"
exec /usr/bin/apply_sub.sh "$NEW_URL"

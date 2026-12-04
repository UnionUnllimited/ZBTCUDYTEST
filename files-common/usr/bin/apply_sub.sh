#!/bin/sh
# Kept for the bot and support tooling: set this router's subscription.
# Usage: apply_sub.sh <url>
SUB_URL="$1"
[ -z "$SUB_URL" ] && echo "ERROR: no URL" && exit 1
if /usr/bin/titan sub "$SUB_URL" >/dev/null 2>&1; then
	echo "OK: $SUB_URL"
else
	# The URL is saved either way; the update is retried by `titan watch`.
	echo "SAVED, update failed for now: $SUB_URL"
	exit 1
fi

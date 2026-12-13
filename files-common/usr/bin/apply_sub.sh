#!/bin/sh
# Kept for the bot and support tooling: set this router's subscription.
# Usage: apply_sub.sh <url>
SUB_URL="$1"
[ -z "$SUB_URL" ] && echo "ERROR: no URL" && exit 1
/usr/bin/titan sub "$SUB_URL" >/dev/null 2>&1
case "$?" in
	0) echo "OK" ;;
	2) echo "ERROR: could not save subscription"; exit 1 ;;
	*) echo "SAVED, waiting for retry"; exit 1 ;;
esac

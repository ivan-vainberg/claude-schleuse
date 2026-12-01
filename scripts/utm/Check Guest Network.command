#!/bin/sh
set -eu
stage=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
/bin/sh "$stage/check-guest.sh"
printf '\nPress Return to close this window.\n'
read -r _

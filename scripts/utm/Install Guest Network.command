#!/bin/sh
set -eu
stage=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sudo /bin/sh "$stage/setup-guest.sh"
printf '\nPress Return to close this window.\n'
read -r _

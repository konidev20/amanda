#!/usr/bin/env bash
# Install one fork build and test it in a fresh Debian runtime.
set -euo pipefail
guest=$(dirname "$(realpath "$0")")/guest
"$guest/install-debs.sh" fresh "$@"
AMANDA_SOURCE_SHA="$2" exec "$guest/sanity.sh" packaged

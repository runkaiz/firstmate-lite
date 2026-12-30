#!/usr/bin/env bash
# Usage: fm-dashboard.sh --json
# The install's config/dashboard-homes lists physical home paths, one per line.
# FM_HOME selects one of them. If unset, aggregate all listed homes on this host.
# No record-look, live forge queries, arbitrary paths or commands.
set -eu
[ "$#" = 1 ] && [ "$1" = --json ] || { echo 'usage: fm-dashboard.sh --json' >&2; exit 2; }
script_dir=$(cd "$(dirname "$0")" && pwd -P)
exec python3 -I "$script_dir/fm-dashboard.py"

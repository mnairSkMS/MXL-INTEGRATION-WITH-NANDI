#!/usr/bin/env bash
# Run any command as the one heavy job of this host: waits for the lock, runs it, releases the lock. For a build or a test
# run that has no script of its own, for example a cargo test or a hand-made docker run (which, started here, also gets the
# memory ceiling):
#
#   docker/with-heavy-lock.sh <name> <command...>
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/heavy.sh"
[ $# -ge 2 ] || { sed -n 2,8p "${BASH_SOURCE[0]}" >&2; exit 1; }
name="$1"; shift
heavy_lock "$name" || exit 1
"$@"

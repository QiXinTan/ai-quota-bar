#!/bin/sh
# The descendant inherits stdout and ignores SIGTERM, like a stalled CLI worker.
trap '' TERM
/bin/sleep 60 &
printf '%s %s\n' "$$" "$!" > "$0.pids"
wait

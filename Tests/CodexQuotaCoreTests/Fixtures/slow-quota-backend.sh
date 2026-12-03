#!/bin/sh
# Reproduce a valid quota response arriving after the former 15-second deadline.
/bin/sleep 16
exec "$(dirname "$0")/quota-backend.sh"

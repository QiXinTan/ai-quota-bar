#!/bin/sh
case " $* " in
    *' --log-file /dev/null '*) ;;
    *) exit 1 ;;
esac
case "$2" in
    /usage) printf '%s\n' '{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini","buckets":[{"name":"Weekly","window":"weekly","remaining_fraction":0.75,"reset_time":"2026-12-01T01:00:00Z"}]}]}}}' ;;
    /credits) printf '%s\n' '{"status":"SUCCESS","num_turns":0,"command":{"name":"credits","data":{"remaining_credits":120}}}' ;;
    *) exit 1 ;;
esac

#!/bin/sh
log_file=""
prev=""
for arg in "$@"; do
    if [ "$prev" = "--log-file" ]; then
        log_file="$arg"
        break
    fi
    prev="$arg"
done
[ -n "$log_file" ] || exit 1
if [ -n "${AGY_MOCK_EMAIL:-}" ] && [ "$log_file" != "/dev/null" ]; then
    printf 'I1220 12:00:00.000000 1 server_oauth.go:385] applyAuthResult: email=%s, authMethod=consumer, quotaProject=\n' "$AGY_MOCK_EMAIL" >> "$log_file"
fi
case " $* " in
    *' usage --json '*)
        printf '%s\n' '{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini","buckets":[{"name":"Weekly","window":"weekly","remaining_fraction":0.75,"reset_time":"2026-12-01T01:00:00Z"}]}]}}}'
        exit 0
        ;;
esac
case "$2" in
    /usage) printf '%s\n' '{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini","buckets":[{"name":"Weekly","window":"weekly","remaining_fraction":0.75,"reset_time":"2026-12-01T01:00:00Z"}]}]}}}' ;;
    /credits) printf '%s\n' '{"status":"SUCCESS","num_turns":0,"command":{"name":"credits","data":{"remaining_credits":120}}}' ;;
    *) exit 1 ;;
esac

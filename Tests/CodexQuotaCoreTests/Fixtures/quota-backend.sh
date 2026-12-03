#!/bin/sh
while IFS= read -r request; do
    case "$request" in
        *'"id":1'*) printf '%s\n' '{"id":1,"result":{}}' ;;
        *'"id":2'*) printf '%s\n' '{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":43,"windowDurationMins":10080,"resetsAt":1791948552}}}}' ;;
    esac
done

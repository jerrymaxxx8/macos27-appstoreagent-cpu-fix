#!/bin/zsh
# Read-only check for the macOS 27.0 App Store weekly-reset loop.
# It reads one preference, the last five minutes of logs and the process list. It changes nothing.
set -u

print "macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion))"

raw=$(defaults read com.apple.appstored ArcadePayoutResetDate 2>/dev/null)
if [[ -z $raw ]]; then
    print "ArcadePayoutResetDate: not set"
else
    epoch=$(date -j -f '%Y-%m-%d %H:%M:%S %z' "$raw" +%s)
    print "ArcadePayoutResetDate: $(date -r $epoch '+%Y-%m-%d %H:%M %Z, %a') (stored as $raw)"
    if (( epoch < $(date +%s) )); then
        print "  in the past: the weekly reset is due. Brief delays are normal; a date that stays in the past with a high count below is the loop."
    else
        print "  in the future: the next weekly reset is scheduled."
    fi
fi

count=$(log show --last 5m --style compact --info \
    --predicate 'process == "dasd" AND eventMessage CONTAINS "Submitted BGSystemTask" AND eventMessage CONTAINS "ArcadeResetPO"' \
    2>/dev/null | grep -c '^20')
print "ArcadeResetPO submissions in the last 5 minutes: $count (normal: 0 or 1; the loop resubmits it continuously)"

print "CPU now:"
ps -axo pcpu=,comm= | awk '$2 ~ /\/(dasd|appstoreagent|appstored|PerfPowerServices)$/ { n = split($2, p, "/"); printf "  %-18s %5.1f%%\n", p[n], $1 }'

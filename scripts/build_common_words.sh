#!/usr/bin/env bash
# Offline rebuild only: r50k_base (base64 token, merge rank), cracklib-small.
# The deployed engine embeds the checked-in vocabulary, not a host dictionary.
set -euo pipefail
export LC_ALL=C
[[ $# == 2 ]] || { echo "usage: $0 TOKENIZER_FILE WORDLIST" >&2; exit 2; }
extra=$(dirname "$0")/extra_words.txt
# A leading space distinguishes complete words. Decode the ranked vocabulary
# in one GNU base64 pass, separating tokens with a base64-encoded NUL.
{
    awk 'NF != 2 || $2 !~ /^[0-9]+$/ {exit 1} $2 < 20000 {print $1 "AA=="}' "$1" |
        base64 --decode |
        awk -v RS='\0' '/^ [a-z][a-z]+$/ {print substr($0,2)}' |
        awk 'NR == FNR {known[$1]=1; next} $1 in known' "$2" -
    awk '{for (i=1;i<=NF;i++) print $i}' "$extra"
} | sort -u | awk 'length(line)+1+length > 100 {print line; line=""}
    {line = line (line ? " " : "") $0} END {print line}'

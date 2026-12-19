#!/bin/sh
# Points Formula/fishc.rb at release <version>: each url names that version's tarball, and the sha256
# after it is the sum in that tarball's .sha256 file in <dir>, as the release publishes them.
#   sh scripts/formula.sh <version> <dir>
set -e
[ $# -eq 2 ] || { echo "usage: sh scripts/formula.sh <version> <dir>" >&2; exit 1; }
formula="$(dirname "$0")/../Formula/fishc.rb"
awk -v version="$1" -v dir="$2" '
  /^ *url "/ {
    sub(/download\/v[^\/]*\/fishc-[^-]*-/, "download/v" version "/fishc-" version "-")
    match($0, /fishc-[^"\/]*\.tar\.gz/)
    file = substr($0, RSTART, RLENGTH)
  }
  /^ *sha256 "/ {
    sums = dir "/" file ".sha256"
    if (file == "" || (getline line < sums) <= 0) { print "formula: no " sums > "/dev/stderr"; exit 1 }
    split(line, field, " ")
    if (field[1] !~ /^[0-9a-f]+$/ || length(field[1]) != 64) { print "formula: " sums " holds no sha256" > "/dev/stderr"; exit 1 }
    sub(/"[0-9a-f]*"/, "\"" field[1] "\"")
    file = ""
  }
  { print }
' "$formula" > "$formula.new" || { rm -f "$formula.new"; exit 1; }
mv "$formula.new" "$formula"

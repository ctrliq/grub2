#!/bin/bash
# Build an SRPM from this dist-git checkout (lookaside sources come from Rocky
# staging) and optionally submit it to koji.
#
#   automation/build_srpm.sh -d DIST [-o OUTDIR] [-k TARGET [-s]]
#
#   -d DIST     dist tag (e.g. .el9_6_ciq)
#   -o OUTDIR   where the SRPM goes (default: ./out)
#   -k TARGET   koji build target (e.g. lts-9.6); -s = --scratch
set -euo pipefail

PACKAGE=grub2
LOOKASIDE=https://rocky-linux-sources-staging.a1.rockylinux.org

cd "$(dirname "$0")/.."
TOP=$PWD

dist="" out=$TOP/out target="" scratch=""
while getopts ":d:o:k:s" opt; do
	case $opt in
	d) dist=$OPTARG ;;
	o) out=$(realpath -m "$OPTARG") ;;
	k) target=$OPTARG ;;
	s) scratch=--scratch ;;
	*) sed -n '2,10p' "$0"; exit 1 ;;
	esac
done
[ -n "$dist" ] || { sed -n '2,10p' "$0"; exit 1; }

while read -r sum path; do
	[ -f "$path" ] || curl -fsSL -o "$path" "$LOOKASIDE/$sum"
	echo "$sum  $path" | sha256sum -c --quiet -
done < ".$PACKAGE.metadata"

mkdir -p "$out"
rpmbuild -bs --define "_topdir $TOP" --define "_sourcedir $TOP/SOURCES" \
	--define "_specdir $TOP/SPECS" --define "_srcrpmdir $out" \
	--define "dist $dist" "SPECS/$PACKAGE.spec"
srpm=$(ls -t "$out"/$PACKAGE-*.src.rpm | head -1)
echo "$srpm"

if [ -n "$target" ]; then
	${KOJI:-koji} build $scratch "$target" "$srpm"
fi

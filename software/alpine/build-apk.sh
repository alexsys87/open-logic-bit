#!/bin/sh
# Build the olb-server, olb-server-openrc and olb-la-test .apk packages from
# this repository's working tree, with abuild.
#
# Runs on Alpine of the target architecture (armv7 or armhf): the board, an
# ARM chroot under qemu-user (alpine_linux_manual, PACKAGING.md), or a
# container such as "docker run --platform linux/arm/v7 alpine:3.25".
# The user needs a working abuild setup (group abuild, signing key from
# abuild-keygen, sudo or doas for "abuild -r"): PACKAGING.md, section 3.
#
#   sh software/alpine/build-apk.sh [REPODEST]
#
# REPODEST (default ~/packages) receives <REPODEST>/olb/<arch>/*.apk and a
# signed APKINDEX.tar.gz: an apk repository to add to /etc/apk/repositories.
#
# SPDX-License-Identifier: Apache-2.0
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
REPODEST=${1:-$HOME/packages}
mkdir -p "$REPODEST"
REPODEST=$(cd "$REPODEST" && pwd)

pkgver=$(sed -n 's/^pkgver=//p' "$HERE/APKBUILD")
[ -n "$pkgver" ] || { echo "no pkgver in $HERE/APKBUILD" >&2; exit 1; }

# abuild names the repository after the directory above the APKBUILD:
# $WORK/olb/olb-server -> <REPODEST>/olb/<arch>
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PKG=$WORK/olb/olb-server
mkdir -p "$PKG"
cp "$HERE/APKBUILD" "$HERE/olb-server.initd" "$HERE/olb-server.confd" "$PKG/"

# Source tarball: only what the package builds and tests, no build output
TOP=open-logic-bit-$pkgver
S=$WORK/stage/$TOP
mkdir -p "$S/software/olb-server" "$S/software/la_test" "$S/software/tests"
cp -R "$REPO/software/olb-server/src" "$REPO/software/olb-server/Makefile" \
	"$S/software/olb-server/"
cp "$REPO/software/la_test/la_test.c" "$S/software/la_test/"
cp "$REPO/software/tests/pl_check.sh" "$REPO/software/tests/devmem_file_test.sh" \
	"$S/software/tests/"
cp "$REPO/LICENSE" "$S/"
tar -C "$WORK/stage" -czf "$PKG/$TOP.tar.gz" "$TOP"

cd "$PKG"
abuild checksum
REPODEST="$REPODEST" abuild -r

echo
echo "Packages:"
find "$REPODEST/olb" -name '*.apk' | sort

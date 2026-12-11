#!/bin/sh
# Build libsigrok (with the olb-zynq driver), libsigrokdecode and sigrok-cli.
#
#   software/libsigrok/build.sh <variant> <prefix> [all-drivers]
#
#   variant  master : libsigrok 0.6.0-git, sigrok-cli 0.8.0-git (pinned commits)
#            0.5.2  : libsigrok-0.5.2 / sigrok-cli-0.7.2 release stack, the one
#                     shipped by Debian, Ubuntu and the OpenWrt package feed.
#                     A libsigrok.so.4 built this way can replace the system
#                     library under the distribution's PulseView.
#   prefix   install directory
#   all-drivers  build every driver whose dependencies are present
#                (default: only olb-zynq and demo, which is faster)
#
# Sources are fetched into $SRC_DIR (default ./build-sigrok).
#
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu

here=$(cd "$(dirname "$0")" && pwd)
variant=${1:?usage: $0 <master|0.5.2> <prefix> [all-drivers]}
prefix=$(mkdir -p "$2" && cd "$2" && pwd)
drivers=${3:-minimal}
SRC_DIR=${SRC_DIR:-$PWD/build-sigrok}
JOBS=${JOBS:-$(nproc 2>/dev/null || echo 2)}

GH=https://github.com/sigrokproject

case "$variant" in
master)
	LSR_REF=0bc2487778e660f4d3116729b6f4aee2b1996bb0
	SRD_REF=71f451443029322d57376214c330b518efd84f88
	CLI_REF=f44dd91347e7ac797cefc23162b9fcf0b7329f1f
	;;
0.5.2)
	LSR_REF=libsigrok-0.5.2
	SRD_REF=libsigrokdecode-0.5.3
	CLI_REF=sigrok-cli-0.7.2
	;;
*)
	echo "unknown variant $variant" >&2
	exit 1
	;;
esac

fetch() { # repo ref dir
	if [ ! -d "$3/.git" ]; then
		git init -q "$3"
		git -C "$3" remote add origin "$GH/$1.git"
	fi
	git -C "$3" fetch -q --depth 1 origin "$2"
	git -C "$3" checkout -q -f FETCH_HEAD
	git -C "$3" clean -qfdx
}

mkdir -p "$SRC_DIR"
src=$SRC_DIR/$variant
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
export LD_LIBRARY_PATH="$prefix/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

#-----------------------------------------------------------------
echo "### libsigrok ($LSR_REF)"
fetch libsigrok "$LSR_REF" "$src/libsigrok"
sh "$here/integrate.sh" "$src/libsigrok"
(
	cd "$src/libsigrok"
	./autogen.sh > autogen.log 2>&1
	opts="--prefix=$prefix --disable-java --disable-ruby --disable-python"
	[ "$variant" = master ] || opts="$opts --disable-cxx"
	[ "$drivers" = all-drivers ] || opts="$opts --disable-all-drivers --enable-demo"
	./configure $opts --enable-olb-zynq > configure.log 2>&1 || { tail -40 configure.log; exit 1; }
	grep -E "^ - (olb-zynq|demo)" configure.log || true
	grep -q "olb-zynq\.* yes" configure.log || { echo "olb-zynq not enabled" >&2; exit 1; }
	make -j"$JOBS" > make.log 2>&1 || { grep -E "error|Error" make.log | head -40; exit 1; }
	# The driver itself must build without warnings
	if grep -E "olb-zynq/.*warning" make.log; then
		echo "warnings in the olb-zynq driver" >&2
		exit 1
	fi
	make install > /dev/null
)

#-----------------------------------------------------------------
# libsigrokdecode 0.5.3 predates current Python releases (it does not
# find/link the embedding library), so the release stack is built
# without protocol decoders. The driver does not need them.
cli_opts=""
if [ "$variant" = master ]; then
	echo "### libsigrokdecode ($SRD_REF)"
	fetch libsigrokdecode "$SRD_REF" "$src/libsigrokdecode"
	(
		cd "$src/libsigrokdecode"
		./autogen.sh > autogen.log 2>&1
		./configure --prefix="$prefix" > configure.log 2>&1 || { tail -40 configure.log; exit 1; }
		make -j"$JOBS" > make.log 2>&1 || { grep -E "error" make.log | head -40; exit 1; }
		make install > /dev/null
	)
else
	cli_opts="--without-libsigrokdecode"
fi

#-----------------------------------------------------------------
echo "### sigrok-cli ($CLI_REF)"
fetch sigrok-cli "$CLI_REF" "$src/sigrok-cli"
(
	cd "$src/sigrok-cli"
	./autogen.sh > autogen.log 2>&1
	./configure --prefix="$prefix" $cli_opts > configure.log 2>&1 || { tail -40 configure.log; exit 1; }
	make -j"$JOBS" > make.log 2>&1 || { grep -E "error" make.log | head -40; exit 1; }
	make install > /dev/null
)

"$prefix/bin/sigrok-cli" --version | head -3
"$prefix/bin/sigrok-cli" -L 2>/dev/null | grep -E "^  olb-zynq" ||
	{ echo "olb-zynq missing from sigrok-cli -L" >&2; exit 1; }
echo "### done: $prefix"

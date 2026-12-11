#!/bin/sh
# Add the olb-zynq driver to a libsigrok source tree.
#
#   software/libsigrok/integrate.sh /path/to/libsigrok
#
# Copies the driver to src/hardware/olb-zynq and registers it in
# configure.ac and Makefile.am. Safe to run more than once. Tested by CI
# against the libsigrok-0.5.2 release (Debian/Ubuntu, OpenWrt feed) and
# against git master at the commit in LIBSIGROK_COMMIT below.
#
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu

LIBSIGROK_COMMIT=0bc2487778e660f4d3116729b6f4aee2b1996bb0

here=$(cd "$(dirname "$0")" && pwd)
dst=${1:?usage: $0 <libsigrok source dir>}

[ -f "$dst/configure.ac" ] && [ -f "$dst/Makefile.am" ] || {
	echo "error: $dst does not look like a libsigrok source tree" >&2
	exit 1
}
grep -q "SR_DRIVER(\[IPDBG LA\]" "$dst/configure.ac" || {
	echo "error: libsigrok older than 0.5.1 is not supported" >&2
	exit 1
}

mkdir -p "$dst/src/hardware/olb-zynq"
cp "$here"/olb-zynq/api.c "$here"/olb-zynq/protocol.c "$here"/olb-zynq/protocol.h \
	"$dst/src/hardware/olb-zynq/"

# configure.ac: no external dependencies
if ! grep -q "\[olb-zynq\]" "$dst/configure.ac"; then
	awk '
		!done && /^SR_DRIVER\(\[IPDBG LA\]/ {
			print "SR_DRIVER([open-logic-bit Zynq], [olb-zynq])"
			done = 1
		}
		{ print }
		END { if (!done) exit 1 }
	' "$dst/configure.ac" > "$dst/configure.ac.tmp"
	mv "$dst/configure.ac.tmp" "$dst/configure.ac"
fi

# Makefile.am
if ! grep -q "HW_OLB_ZYNQ" "$dst/Makefile.am"; then
	awk '
		!done && /^if HW_IPDBG_LA$/ {
			print "if HW_OLB_ZYNQ"
			print "src_libdrivers_la_SOURCES += \\"
			print "\tsrc/hardware/olb-zynq/protocol.h \\"
			print "\tsrc/hardware/olb-zynq/protocol.c \\"
			print "\tsrc/hardware/olb-zynq/api.c"
			print "endif"
			done = 1
		}
		{ print }
		END { if (!done) exit 1 }
	' "$dst/Makefile.am" > "$dst/Makefile.am.tmp"
	mv "$dst/Makefile.am.tmp" "$dst/Makefile.am"
fi

echo "olb-zynq driver added to $dst (run ./autogen.sh && ./configure next)"

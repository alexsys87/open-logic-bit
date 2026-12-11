#!/bin/bash
# PulseView + sigrok-cli for Windows (x86_64) with the olb-zynq driver.
#
# Runs in an MSYS2 UCRT64 shell (CI: msys2/setup-msys2, see ci.yml for the
# package list). Builds libsigrok (C++ bindings, all drivers whose
# dependencies MSYS2 has), libsigrokdecode, sigrok-cli and PulseView from
# the same pinned commits as build.sh, then collects a self-contained
# folder that runs without MSYS2:
#
#   <out>/PulseView-olb/
#     bin/       pulseview.exe, sigrok-cli.exe, every DLL they load,
#                Qt plugins, qt.conf
#     lib/       python3.x standard library (protocol decoders run on it)
#     share/     libsigrokdecode/decoders (found by GLib relative to bin/)
#
#   software/libsigrok/build-windows.sh <out>
#
# The official Windows PulseView links libsigrok statically into
# pulseview.exe, so a driver cannot be added to it: hence this build.
#
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
out=$(mkdir -p "${1:?usage: $0 <out>}" && cd "$1" && pwd)
SRC_DIR=${SRC_DIR:-$PWD/build-win}
JOBS=${JOBS:-$(nproc)}
prefix=$SRC_DIR/prefix
GH=https://github.com/sigrokproject

LSR_REF=0bc2487778e660f4d3116729b6f4aee2b1996bb0
SRD_REF=71f451443029322d57376214c330b518efd84f88
CLI_REF=f44dd91347e7ac797cefc23162b9fcf0b7329f1f
PV_REF=af02198741b4e57c9f9b796bd5e6c0f2ae9f2f2b

[ -n "${MINGW_PREFIX:-}" ] || { echo "run this in an MSYS2 UCRT64 shell" >&2; exit 1; }

fetch() { # repo ref dir
	if [ ! -d "$3/.git" ]; then
		git init -q "$3"
		git -C "$3" remote add origin "$GH/$1.git"
	fi
	git -C "$3" fetch -q --depth 1 origin "$2"
	git -C "$3" checkout -q -f FETCH_HEAD
	git -C "$3" clean -qfdx
}

log_fail() { # log
	grep -E "error|Error" "$1" | head -60 || tail -60 "$1"
	exit 1
}

mkdir -p "$SRC_DIR" "$prefix"
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
export PATH="$prefix/bin:$PATH"

#-----------------------------------------------------------------
echo "### libsigrok ($LSR_REF)"
fetch libsigrok "$LSR_REF" "$SRC_DIR/libsigrok"
sh "$here/integrate.sh" "$SRC_DIR/libsigrok"
(
	cd "$SRC_DIR/libsigrok"
	./autogen.sh > autogen.log 2>&1
	./configure --prefix="$prefix" --disable-static \
		--disable-java --disable-ruby --disable-python --enable-cxx \
		--enable-olb-zynq > configure.log 2>&1 || { tail -60 configure.log; exit 1; }
	echo "drivers enabled: $(sed -n '/^Enabled hardware drivers/,/^$/p' configure.log | grep -c ' yes' || true)"
	grep -q "olb-zynq\.* yes" configure.log || { echo "olb-zynq not enabled" >&2; exit 1; }
	# PulseView needs libsigrokcxx
	grep -E "^ - C\+\+\.+ yes" configure.log ||
		{ grep -A3 "^Enabled language bindings" configure.log; exit 1; }
	make -j"$JOBS" > make.log 2>&1 || log_fail make.log
	if grep -E "olb-zynq/.*warning" make.log; then
		echo "warnings in the olb-zynq driver" >&2
		exit 1
	fi
	make install > /dev/null
)

#-----------------------------------------------------------------
echo "### libsigrokdecode ($SRD_REF)"
fetch libsigrokdecode "$SRD_REF" "$SRC_DIR/libsigrokdecode"
(
	cd "$SRC_DIR/libsigrokdecode"
	./autogen.sh > autogen.log 2>&1
	./configure --prefix="$prefix" --disable-static > configure.log 2>&1 ||
		{ tail -60 configure.log; exit 1; }
	make -j"$JOBS" > make.log 2>&1 || log_fail make.log
	make install > /dev/null
)

#-----------------------------------------------------------------
echo "### sigrok-cli ($CLI_REF)"
fetch sigrok-cli "$CLI_REF" "$SRC_DIR/sigrok-cli"
(
	cd "$SRC_DIR/sigrok-cli"
	./autogen.sh > autogen.log 2>&1
	./configure --prefix="$prefix" > configure.log 2>&1 || { tail -60 configure.log; exit 1; }
	make -j"$JOBS" > make.log 2>&1 || log_fail make.log
	make install > /dev/null
)

#-----------------------------------------------------------------
echo "### PulseView ($PV_REF)"
fetch pulseview "$PV_REF" "$SRC_DIR/pulseview"
(
	cd "$SRC_DIR/pulseview"
	# PulseView's Windows branch assumes the static MXE build: it forces
	# static pkg-config libraries and links the Qt platform and SVG
	# plugins into the executable. MSYS2 Qt is shared and loads them as
	# plugins at run time, so drop that branch.
	python3 - <<'PY'
import re
p = "CMakeLists.txt"
s = open(p).read()
a = "\t# On Windows/MinGW we need to statically link to libraries.\n\t# This option is user configurable, but enable it by default on win32.\n\tset(STATIC_PKGDEPS_LIBS TRUE)\n"
assert a in s, "STATIC_PKGDEPS_LIBS block not found"
s = s.replace(a, "\t# Shared MSYS2 build: no static pkg-config libraries\n")
b = "if(WIN32)\n\t# On Windows we need to statically link the libqsvg imageformat"
assert b in s, "static Qt plugin block not found"
s = s.replace(b, "if(WIN32 AND PV_STATIC_QT)\n\t# On Windows we need to statically link the libqsvg imageformat")
open(p, "w").write(s)
PY
	cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_INSTALL_PREFIX="$prefix" -DDISABLE_WERROR=TRUE \
		-DENABLE_TESTS=FALSE > cmake.log 2>&1 || { tail -60 cmake.log; exit 1; }
	grep -E "Qt version|libsigrokcxx|glibmm" cmake.log || true
	ninja -C build -j"$JOBS" > build.log 2>&1 || log_fail build.log
	ninja -C build install > /dev/null
)

#-----------------------------------------------------------------
echo "### bundle"
B=$out/PulseView-olb
rm -rf "$B"
mkdir -p "$B/bin" "$B/lib" "$B/share"
cp "$prefix/bin/pulseview.exe" "$prefix/bin/sigrok-cli.exe" "$B/bin/"
cp -R "$prefix/share/libsigrokdecode" "$B/share/"

# Qt plugins next to the executable; qt.conf points Qt there, so the
# bundle never falls back to the MSYS2 installation it was built in
QTP=$MINGW_PREFIX/share/qt5/plugins
for p in platforms/qwindows.dll platforms/qoffscreen.dll \
	imageformats/qsvg.dll iconengines/qsvgicon.dll \
	styles/qwindowsvistastyle.dll; do
	mkdir -p "$B/bin/$(dirname "$p")"
	cp "$QTP/$p" "$B/bin/$p"
done
printf '[Paths]\r\nPrefix = .\r\nPlugins = .\r\n' > "$B/bin/qt.conf"

# Python standard library for libsigrokdecode
pyver=$(python3 -c 'import sys; print("python%d.%d" % sys.version_info[:2])')
mkdir -p "$B/lib/$pyver"
( cd "$MINGW_PREFIX/lib/$pyver" &&
  tar --exclude=test --exclude=tests --exclude=site-packages \
      --exclude=idlelib --exclude=tkinter --exclude=turtledemo \
      --exclude=ensurepip --exclude=__pycache__ -cf - . ) |
	( cd "$B/lib/$pyver" && tar -xf - )

# Every DLL the executables, plugins and Python extension modules load,
# from our prefix or from MSYS2 (system DLLs stay out)
win_prefix=$(cygpath -m "$prefix" | tr 'A-Z' 'a-z')
win_mingw=$(cygpath -m "$MINGW_PREFIX" | tr 'A-Z' 'a-z')
deps() {
	ntldd -R "$@" 2>/dev/null | tr '\\' '/' | awk '{print $3}' |
		while read -r f; do
			lf=$(printf '%s' "$f" | tr 'A-Z' 'a-z')
			case "$lf" in
			"$win_prefix"/*|"$win_mingw"/*) printf '%s\n' "$f" ;;
			esac
		done
}
targets=$(find "$B/bin" -name '*.exe' -o -name '*.dll'; find "$B/lib/$pyver/lib-dynload" -name '*.pyd' 2>/dev/null)
# shellcheck disable=SC2086
for f in $(deps $targets | sort -u); do
	cp -n "$(cygpath -u "$f")" "$B/bin/"
done
# Second pass: dependencies of the DLLs just copied (ntldd -R is
# recursive, this only catches DLLs loaded through the plugins)
# shellcheck disable=SC2086
for f in $(deps "$B"/bin/*.dll | sort -u); do
	cp -n "$(cygpath -u "$f")" "$B/bin/"
done

cp "$here/COPYING" "$B/COPYING.txt"
cat > "$B/README.txt" <<EOF
PulseView and sigrok-cli with the olb-zynq driver (open-logic-bit on Zynq)

  bin\\pulseview.exe     Connect to Device -> "open-logic-bit on Zynq
                        (olb-server)" -> TCP/IP -> Raw TCP -> <board IP>,
                        port 7300 -> Scan for devices
  bin\\sigrok-cli.exe    sigrok-cli -d olb-zynq:conn=tcp/<board IP>/7300 --scan

Built from libsigrok $LSR_REF, libsigrokdecode $SRD_REF,
sigrok-cli $CLI_REF and PulseView $PV_REF with MSYS2 (UCRT64),
https://github.com/alexsys87/open-logic-bit (software/libsigrok).
sigrok is free software under the GNU GPL v3 or later, see COPYING.txt.
EOF

"$B/bin/sigrok-cli.exe" --version | head -4
"$B/bin/sigrok-cli.exe" -L | grep -E "^  olb-zynq" ||
	{ echo "olb-zynq missing from sigrok-cli -L" >&2; exit 1; }
du -sh "$B"
echo "### done: $B"

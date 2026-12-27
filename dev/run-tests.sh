#!/bin/sh
#
# dev/run-tests.sh -- run the rsnapshot regression suite without autotools.
#
# Upstream generates rsnapshot, t/*.pm, t/*/*.t and t/*/conf/*.conf from the
# .in templates with ./autogen.sh && ./configure && make test. This script does
# the same substitutions directly so the suite can be run on a machine without
# automake (or inside a sandbox).
#
# Usage: dev/run-tests.sh [test-name ...]     (no arguments = every test)

set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

# resolve a program to an absolute path (command -v answers "true" for shell
# builtins, which rsnapshot rejects: config entries must be absolute paths)
abs_prog() {
	path=$(command -v "$1" 2>/dev/null || true)
	case "$path" in
		/*) echo "$path"; return ;;
	esac
	for dir in /usr/bin /bin /usr/local/bin /opt/homebrew/bin; do
		if [ -x "$dir/$1" ]; then echo "$dir/$1"; return; fi
	done
	echo "$path"
}

PERL=${PERL:-$(abs_prog perl)}
SSH=${SSH:-$(abs_prog ssh)}
CP=${CP:-$(abs_prog cp)}
RSYNC=${RSYNC:-$(abs_prog rsync)}
TRUE=${TRUE:-$(abs_prog true)}
FALSE=${FALSE:-$(abs_prog false)}
VERSION=${VERSION:-$(git describe --tags --always --dirty 2>/dev/null || echo local)}
TEST_SSH_USER=${TEST_SSH_USER:-${USER:-root}}

subst() {
	template=$1
	output=$2
	sed \
		-e "s|@PERL@|$PERL|g" \
		-e "s|@CWD@|$ROOT/|g" \
		-e "s|@TEST@|$ROOT/t/|g" \
		-e "s|@SNAP@|$ROOT/t/support/snapshots|g" \
		-e "s|@TEMP@|$ROOT/t/support/files/template|g" \
		-e "s|@VERSION@|$VERSION|g" \
		-e "s|@TEST_SSH_USER@|$TEST_SSH_USER|g" \
		-e "s|@SSH@|$SSH|g" \
		-e "s|@CP@|$CP|g" \
		-e "s|@RSYNC@|$RSYNC|g" \
		-e "s|@TRUE@|$TRUE|g" \
		-e "s|@FALSE@|$FALSE|g" \
		"$template" > "$output"
}

# build the two executables and every generated test artefact
subst rsnapshot-program.pl rsnapshot
chmod +x rsnapshot
subst rsnapshot-diff.pl rsnapshot-diff
chmod +x rsnapshot-diff

find t -name '*.in' | while read -r template; do
	subst "$template" "${template%.in}"
done

# a testcase skeleton is copied into each test's working directory by its
# own script; make sure the shared snapshots directory exists
mkdir -p t/support/snapshots

if [ "$#" -gt 0 ]; then
	TESTS=""
	for name in "$@"; do
		TESTS="$TESTS t/$name/$name.t"
	done
else
	TESTS=$(ls t/*/*.t)
fi

$PERL -MTest::Harness -It -e 'runtests(@ARGV)' -- $TESTS

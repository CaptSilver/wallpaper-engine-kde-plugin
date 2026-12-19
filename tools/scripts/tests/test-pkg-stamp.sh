#!/usr/bin/env bash
# Self-test for the package-set stamp (tools/scripts/lib/pkg_stamp.sh).
#
# Gate build dirs are reused incrementally, and a system library upgrade does not
# bump header mtimes, so ninja misses it.  These cases pin when a dir is kept,
# wiped and re-stamped, using an injected package list; nothing here builds anything.
#
#   tools/scripts/tests/test-pkg-stamp.sh

set -uo pipefail

REAL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
LIB="$REAL_ROOT/tools/scripts/lib/pkg_stamp.sh"
PREFLIGHT="$REAL_ROOT/tools/scripts/preflight.sh"
PASS=0
FAIL=0
RED=$'\033[31m'; GREEN=$'\033[32m'; RESET=$'\033[0m'

SCRATCH_BASE="${XDG_CACHE_HOME:-$HOME/.cache}"
mkdir -p "$SCRATCH_BASE"
TMP="$(mktemp -d "$SCRATCH_BASE/wek-pkg-stamp.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

check() {  # check <name> <ok:0|1> [detail]
    if [[ "$2" == "1" ]]; then
        printf '  %sok%s   %s\n' "$GREEN" "$RESET" "$1"; PASS=$((PASS + 1))
    else
        printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$1"
        [[ -n "${3:-}" ]] && sed 's/^/        | /' <<<"$3"
        FAIL=$((FAIL + 1))
    fi
}
yes_if() { [[ "$1" == "$2" ]] && echo 1 || echo 0; }

echo "== package-set stamp self-test =="
if [[ ! -f "$LIB" ]]; then
    check "tools/scripts/lib/pkg_stamp.sh exists" 0 "missing: $LIB"
    printf '%s0 passed, %d failed%s\n' "$RED" "$FAIL" "$RESET"
    exit 1
fi
# shellcheck source=../lib/pkg_stamp.sh
source "$LIB"

hash_of() { WEK_PKGSET_CMD="$1" pkg_set_hash 2>/dev/null; }
mkbuild() {  # mkbuild <dir>: a configured build dir with a marker file
    mkdir -p "$1"; : >"$1/CMakeCache.txt"; : >"$1/marker"
}

H1="$(hash_of "printf 'kf6-kconfig-6.32\nqt6-base-6.10\n'")"
H2="$(hash_of "printf 'kf6-kconfig-6.33\nqt6-base-6.10\n'")"
H1b="$(hash_of "printf 'qt6-base-6.10\nkf6-kconfig-6.32\n'")"

check "hash is independent of package list order" "$(yes_if "$H1" "$H1b")"
check "hash changes when one package version changes" "$(yes_if "$([[ "$H1" != "$H2" ]] && echo y)" y)"

D="$TMP/fresh"
check "a dir that was never configured is kept" "$(yes_if "$(pkg_stamp_decision "$D" "$H1")" keep)"

D="$TMP/legacy"; mkbuild "$D"
check "a configured dir with no stamp is wiped" "$(yes_if "$(pkg_stamp_decision "$D" "$H1")" wipe)"
pkg_stamp_sync "$D" "$H1" 2>/dev/null
check "sync removes the unstamped dir" "$(yes_if "$([[ -e "$D/marker" ]] && echo present || echo gone)" gone)"

D="$TMP/same"; mkbuild "$D"; pkg_stamp_write "$D" "$H1"
pkg_stamp_sync "$D" "$H1" 2>/dev/null
check "unchanged package set keeps the dir" "$(yes_if "$([[ -e "$D/marker" ]] && echo kept || echo wiped)" kept)"

pkg_stamp_sync "$D" "$H2" 2>/dev/null
check "changed package set wipes the dir" "$(yes_if "$([[ -e "$D/marker" ]] && echo present || echo gone)" gone)"
pkg_stamp_write "$D" "$H2"
check "the new hash is recorded after the rebuild" "$(yes_if "$(<"$D/$PKG_STAMP_FILE")" "$H2")"

# No package manager: the dir must survive, loudly, with an explicit hash.
mkdir -p "$TMP/empty"
NOPM="$(PATH="$TMP/empty" WEK_PKGSET_CMD= "$BASH" -c "source '$LIB'; pkg_set_hash" 2>"$TMP/err")"
check "no package manager gives hash 'unknown'" "$(yes_if "$NOPM" unknown)"
grep -q 'no package manager' "$TMP/err"; rc=$?
check "no package manager warns on stderr" "$(yes_if "$rc" 0)"
D="$TMP/nopm"; mkbuild "$D"; : >"$D/$PKG_STAMP_FILE"
check "unknown hash never wipes a dir" "$(yes_if "$(pkg_stamp_decision "$D" unknown)" keep)"
pkg_stamp_write "$D" unknown
check "unknown hash is not written as a stamp" "$(yes_if "$([[ -s "$D/$PKG_STAMP_FILE" ]] && echo written || echo empty)" empty)"

# An interrupted or failed build must not cost the next run a cold rebuild:
# sync recreates the dir, the stamp is written before building, and a rerun
# with the same hash keeps whatever the failed build left behind.
D="$TMP/failed-build"; mkbuild "$D"
pkg_stamp_sync "$D" "$H1" 2>/dev/null
check "sync leaves a usable dir after wiping" "$(yes_if "$([[ -d "$D" ]] && echo y)" y)"
pkg_stamp_write "$D" "$H1"; : >"$D/CMakeCache.txt"; : >"$D/partial-object"
pkg_stamp_sync "$D" "$H1" 2>/dev/null
check "a dir whose build failed is kept on the next run" "$(yes_if "$([[ -e "$D/partial-object" ]] && echo kept || echo wiped)" kept)"

# An empty package list is as unusable as no package manager.
EMPTY="$(WEK_PKGSET_CMD=true pkg_set_hash 2>"$TMP/err2")"
check "an empty package list gives hash 'unknown'" "$(yes_if "$EMPTY" unknown)"
grep -q 'no package manager' "$TMP/err2"; rc=$?
check "an empty package list warns on stderr" "$(yes_if "$rc" 0)"

pkg_stamp_write "$TMP/missing" "$H1"; rc=$?
check "writing a stamp to a missing dir succeeds" "$(yes_if "$rc" 0)"
check "writing a stamp to a missing dir does not create it" "$(yes_if "$([[ -e "$TMP/missing" ]] && echo present || echo absent)" absent)"

# Deriving the hash from the box's command output.
GOOD="$(printf 'a%.0s' {1..64})"
check "a successful command's hash is accepted" "$(yes_if "$(pkg_hash_from_cmd echo "$GOOD" 2>/dev/null)" "$GOOD")"
check "profile noise before the hash is ignored" "$(yes_if "$(pkg_hash_from_cmd printf 'welcome\n%s\n' "$GOOD" 2>/dev/null)" "$GOOD")"
check "a failing command gives 'unknown'" "$(yes_if "$(pkg_hash_from_cmd false 2>/dev/null)" unknown)"
check "a failing command that printed a valid-looking hash gives 'unknown'" \
    "$(yes_if "$(pkg_hash_from_cmd bash -c "echo $GOOD; exit 3" 2>/dev/null)" unknown)"
check "empty output gives 'unknown'" "$(yes_if "$(pkg_hash_from_cmd true 2>/dev/null)" unknown)"
check "junk output gives 'unknown'" "$(yes_if "$(pkg_hash_from_cmd echo 'pkg_set_hash: command not found' 2>/dev/null)" unknown)"
pkg_hash_from_cmd false 2>"$TMP/err3" >/dev/null
grep -q 'hash command failed' "$TMP/err3"; rc=$?
check "a failing command warns on stderr" "$(yes_if "$rc" 0)"

check "a 64-hex run with a prefix gives 'unknown'" "$(yes_if "$(pkg_hash_from_cmd echo "x$GOOD" 2>/dev/null)" unknown)"
check "a 65-hex last line gives 'unknown'" "$(yes_if "$(pkg_hash_from_cmd echo "${GOOD}0" 2>/dev/null)" unknown)"
# The box prints its own warning on stderr, which is discarded; the wrapper must say it again.
U="$(pkg_hash_from_cmd bash -c 'echo warn >&2; echo unknown' 2>"$TMP/err4")"
check "a box that reports 'unknown' passes it through" "$(yes_if "$U" unknown)"
grep -q 'package list could not be read' "$TMP/err4"; rc=$?
check "a box that reports 'unknown' still warns on stderr" "$(yes_if "$rc" 0)"

pkg_stamp_sync "$TMP/nodir" unknown 2>/dev/null
check "syncing with an unknown hash does not create the dir" \
    "$(yes_if "$([[ -e "$TMP/nodir" ]] && echo present || echo absent)" absent)"

grep -q 'lib/pkg_stamp.sh' "$PREFLIGHT"; a=$?
check "preflight.sh sources the lib" "$(yes_if "$a" 0)"
grep -q 'PKGSET_HASH="$(pkg_hash_from_cmd dbox' "$PREFLIGHT"; a=$?
check "preflight.sh derives the hash through pkg_hash_from_cmd" "$(yes_if "$a" 0)"
for gd in build/sub build/tests build/werror-shippable build/viewer-gate build/asan-gate \
    build/impl-werror build/impl-tsan build/impl-asan build/impl-asan-main; do
    grep -q "pkg_stamp_sync $gd \"\$PKGSET_HASH\"" "$PREFLIGHT"; s1=$?
    grep -q "pkg_stamp_write $gd \"\$PKGSET_HASH\"" "$PREFLIGHT"; s2=$?
    check "preflight.sh syncs and stamps $gd" "$(yes_if "$s1$s2" 00)"
    # The sync must precede the dir's CMakeCache generator check and its configure,
    # or a wiped dir is reconfigured without -G Ninja / the stamp lands too late.
    sync_ln="$(grep -n "pkg_stamp_sync $gd " "$PREFLIGHT" | head -n1 | cut -d: -f1)"
    cfg_ln="$(grep -n "cmake -B $gd " "$PREFLIGHT" | head -n1 | cut -d: -f1)"
    cache_ln="$(grep -n "$gd/CMakeCache.txt" "$PREFLIGHT" | head -n1 | cut -d: -f1)"
    first="${cache_ln:-$cfg_ln}"
    [[ -n "$cfg_ln" && ( -z "$first" || "$cfg_ln" -lt "$first" ) ]] && first="$cfg_ln"
    ord=0
    [[ -n "$sync_ln" && -n "$first" && "$sync_ln" -lt "$first" ]] && ord=1
    check "preflight.sh syncs $gd before its generator check and configure" "$ord" \
        "sync line ${sync_ln:-none}, cache check line ${cache_ln:-none}, configure line ${cfg_ln:-none}"
done

echo
if [[ "$FAIL" -gt 0 ]]; then
    printf '%s%d passed, %d failed%s\n' "$RED" "$PASS" "$FAIL" "$RESET"; exit 1
fi
printf '%s%d passed%s\n' "$GREEN" "$PASS" "$RESET"

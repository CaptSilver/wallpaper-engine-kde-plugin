#!/usr/bin/env bash
# Self-test for build-packages.sh's Fedora RPM _topdir lifecycle.
#
# build_fedora() used to build in /tmp/rpmbuild (host tmpfs / RAM), clear only
# RPMS on startup (never SRPMS), pass an unguarded *.src.rpm glob to
# `rpmbuild --rebuild`, and remove _topdir only on the happy path.  A failed or
# interrupted build left 1-2 GB in RAM plus a stale SRPM that poisoned every
# subsequent run.
#
# Drives build-packages.sh against a tiny synthetic git repo in build/scratch/
# with stubbed distrobox, rpm, sudo, rpmbuild and make-srpm.sh executables on
# PATH.  Never enters a real container, never touches the user's HOME, and
# refuses any command referencing /tmp so host tmpfs is never written.
#
#   tools/scripts/tests/test-build-packages-rpm-topdir.sh
#
# Exits 0 when every case passes, 1 otherwise.

set -uo pipefail

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE WEK_RPM_RELEASE

REAL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCRIPT="$REAL_ROOT/tools/scripts/build-packages.sh"
PASS=0
FAIL=0

RED=$'\033[31m'; GREEN=$'\033[32m'; RESET=$'\033[0m'

# Scratch lives under build/, never /tmp (tmpfs is RAM).
mkdir -p "$REAL_ROOT/build/scratch"
scratch="$(mktemp -d "$REAL_ROOT/build/scratch/build-pkg-rpm-test.XXXX")"
trap 'rm -rf "$scratch"' EXIT

report() {  # report <name> <ok> [diagnostics]
    local name="$1" ok="$2" diag="${3:-}"
    if [[ "$ok" == "1" ]]; then
        printf '  %sok%s   %s\n' "$GREEN" "$RESET" "$name"
        PASS=$((PASS + 1))
    else
        printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$name"
        [[ -n "$diag" ]] && sed 's/^/        | /' <<<"$diag" | tail -20
        FAIL=$((FAIL + 1))
    fi
}

check() {  # check <name> <diag> <cmd...>
    local name="$1" diag="$2"; shift 2
    if "$@" >/dev/null 2>&1; then report "$name" 1; else report "$name" 0 "$diag"; fi
}

stubs="$scratch/stubs"
mkdir -p "$stubs"

# Stub distrobox: reports the fedora container as present and runs `enter`
# commands locally with $stubs pinned first on PATH (using `bash -c` rather than
# a login shell so /etc/profile cannot reorder PATH).  Refuses any command that
# references /tmp/ so host tmpfs is never touched even if a regression creeps in.
cat > "$stubs/distrobox" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
    list)
        echo "ID           | NAME   | STATUS | IMAGE"
        echo "000000000001 | fedora | Up     | registry.fedoraproject.org/fedora-toolbox:latest"
        exit 0
        ;;
    create)
        echo "stub distrobox: unexpected create $*" >&2
        exit 99
        ;;
    enter)
        shift # enter
        shift # box name
        [[ "${1:-}" == "--" ]] && shift
        if [[ "${1:-}" == "bash" && ( "${2:-}" == "-lc" || "${2:-}" == "-c" ) ]]; then
            cmd="$3"
            if [[ "$cmd" == *"/tmp/"* || "$cmd" == *"/tmp"* ]]; then
                echo "REFUSED_TMP: build_fedora referenced /tmp in container command" >&2
                exit 98
            fi
            exec bash -c "export PATH='$STUB_DIR':\"\$PATH\"; $cmd"
        fi
        exec "$@"
        ;;
    *)
        echo "stub distrobox: unexpected subcommand $*" >&2
        exit 99
        ;;
esac
STUB

# Stub rpm and sudo so bootstrap_fedora completes without touching the host.
cat > "$stubs/rpm" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB

cat > "$stubs/sudo" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB

# Stub rpmbuild: logs _topdir and the exact SRPM arguments passed to --rebuild,
# writes a marker file under _topdir/BUILD to verify teardown, and simulates
# success, build failure, missing binary RPM (copy failure), or mid-build wait.
cat > "$stubs/rpmbuild" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
topdir=""
srpms=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --define=*)
            val="${1#--define=}"
            [[ "$val" == _topdir\ * ]] && topdir="${val#_topdir }"
            shift ;;
        --define)
            val="${2:-}"
            [[ "$val" == _topdir\ * ]] && topdir="${val#_topdir }"
            shift 2 ;;
        --rebuild)
            shift ;;
        *.src.rpm)
            srpms+=("$1")
            shift ;;
        *)
            shift ;;
    esac
done

{
    echo "TOPDIR=$topdir"
    echo "SRPM_COUNT=${#srpms[@]}"
    for s in "${srpms[@]}"; do
        echo "SRPM=$s"
    done
} > "$STUB_RPMBUILD_LOG"

mkdir -p "$topdir/BUILD" "$topdir/RPMS/x86_64"
printf 'object bytes\n' > "$topdir/BUILD/leftover.o"

if [[ -n "${STUB_READY_FIFO:-}" ]]; then
    printf 'ready\n' > "$STUB_READY_FIFO"
    # Wait until signalled by the test harness (reproducing Ctrl-C mid-build).
    while :; do
        read -r _ < "$STUB_HOLD_FIFO" && break
    done
    exit 143
fi

if [[ "${STUB_RPMBUILD_FAIL:-0}" == "1" ]]; then
    echo "stub rpmbuild: simulated build failure" >&2
    exit 1
fi

if [[ "${STUB_RPMBUILD_NO_RPM:-0}" == "1" ]]; then
    exit 0
fi

for s in "${srpms[@]}"; do
    base="$(basename "$s" .src.rpm)"
    printf 'rpm payload for %s\n' "$base" \
        > "$topdir/RPMS/x86_64/${base}.fc44.x86_64.rpm"
done
STUB

chmod +x "$stubs/distrobox" "$stubs/rpm" "$stubs/sudo" "$stubs/rpmbuild"

n=0
newcase() {
    n=$((n + 1))
    repo="$scratch/case$n/repo"
    home_dir="$scratch/case$n/home"
    rpmbuild_log="$scratch/case$n/rpmbuild.log"
    out_log="$scratch/case$n/out.log"
    mkdir -p "$repo/src/backend_scene" "$repo/tools/scripts" "$home_dir"
    git init -q -b main "$repo"
    printf 'project(fake)\n' > "$repo/src/backend_scene/CMakeLists.txt"

    # Stub make-srpm.sh inside the synthetic repo: writes one (or two, when
    # STUB_DOUBLE_SRPM=1) synthetic .src.rpm files into --outdir.
    cat > "$repo/tools/scripts/make-srpm.sh" <<'SRPMSTUB'
#!/usr/bin/env bash
set -euo pipefail
outdir=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --outdir) outdir="$2"; shift 2 ;;
        --release) shift 2 ;;
        *) shift ;;
    esac
done
ver="${STUB_SRPM_VER:-1.0^20261228.1.g1111111-1}"
mkdir -p "$outdir"
printf 'srpm %s\n' "$ver" > "$outdir/wallpaper-engine-kde-plugin-qt6-${ver}.src.rpm"
if [[ "${STUB_DOUBLE_SRPM:-0}" == "1" ]]; then
    printf 'extra\n' > "$outdir/wallpaper-engine-kde-plugin-qt6-${ver}.extra.src.rpm"
fi
SRPMSTUB
    chmod +x "$repo/tools/scripts/make-srpm.sh"
}

run_rpm() {  # run_rpm [VAR=VAL ...] -> runs build-packages.sh rpm; sets $rc
    (
        cd "$repo"
        env -u WEK_RPM_RELEASE \
            HOME="$home_dir" \
            PATH="$stubs:$PATH" \
            STUB_DIR="$stubs" \
            STUB_RPMBUILD_LOG="$rpmbuild_log" \
            "$@" \
            "$SCRIPT" rpm
    ) >"$out_log" 2>&1
    rc=$?
}

echo "== build-packages.sh RPM _topdir self-test =="

# A. Happy path: _topdir lives under $repo/build/rpmbuild (not /tmp), exactly
#    one SRPM is rebuilt, one RPM lands in $HOME, and _topdir is cleaned up.
newcase
run_rpm STUB_SRPM_VER="1.0^20261228.1.g1111111-1"
check "A  build-packages.sh rpm succeeds without touching /tmp" "$(cat "$out_log")" \
    test "$rc" -eq 0
check "A  _topdir is under repo build/rpmbuild, not /tmp" "$(cat "$rpmbuild_log" 2>/dev/null; cat "$out_log")" \
    grep -qxF "TOPDIR=$repo/build/rpmbuild" "$rpmbuild_log"
check "A  rpmbuild --rebuild receives exactly one SRPM" "$(cat "$rpmbuild_log" 2>/dev/null)" \
    grep -qxF "SRPM_COUNT=1" "$rpmbuild_log"
check "A  RPM is copied to HOME" "$(ls -la "$home_dir")" \
    test -f "$home_dir/wallpaper-engine-kde-plugin-qt6-1.0^20261228.1.g1111111-1.fc44.x86_64.rpm"
check "A  build/rpmbuild is removed after success" "$(ls -la "$repo/build" 2>&1 || true)" \
    test ! -e "$repo/build/rpmbuild"

# B. Pre-seeded stale SRPM, stale binary RPM, and leftover BUILD files in
#    build/rpmbuild must be wiped before make-srpm.sh runs so only the new SRPM
#    is rebuilt and only the new RPM lands in $HOME.
newcase
mkdir -p "$repo/build/rpmbuild/SRPMS" "$repo/build/rpmbuild/RPMS/x86_64" "$repo/build/rpmbuild/BUILD"
printf 'old srpm\n' > "$repo/build/rpmbuild/SRPMS/wallpaper-engine-kde-plugin-qt6-0.9.stale-1.src.rpm"
printf 'old rpm\n'  > "$repo/build/rpmbuild/RPMS/x86_64/wallpaper-engine-kde-plugin-qt6-0.9.stale-1.fc44.x86_64.rpm"
printf 'old obj\n'  > "$repo/build/rpmbuild/BUILD/stale.o"
run_rpm STUB_SRPM_VER="1.0^20261228.2.g2222222-1"
check "B  rerun after leftover _topdir succeeds" "$(cat "$out_log")" \
    test "$rc" -eq 0
check "B  only the fresh SRPM is passed to rpmbuild --rebuild (stale SRPM cleared)" \
    "$(cat "$rpmbuild_log" 2>/dev/null)" \
    bash -c 'grep -qxF "SRPM_COUNT=1" "$1" && ! grep -q "0.9.stale" "$1"' _ "$rpmbuild_log"
check "B  only the fresh RPM is copied to HOME (no stale RPM)" "$(ls -la "$home_dir")" \
    bash -c 'test -f "$1/wallpaper-engine-kde-plugin-qt6-1.0^20261228.2.g2222222-1.fc44.x86_64.rpm" && ! ls "$1"/*0.9.stale* >/dev/null 2>&1' _ "$home_dir"
check "B  build/rpmbuild is removed after rerun" "$(ls -la "$repo/build" 2>&1 || true)" \
    test ! -e "$repo/build/rpmbuild"

# C. Forced rpmbuild failure: build-packages.sh exits non-zero AND removes
#    build/rpmbuild via its exit trap instead of leaving BUILD/SRPMS behind.
newcase
run_rpm STUB_RPMBUILD_FAIL=1
check "C  forced rpmbuild failure exits non-zero" "$(cat "$out_log")" \
    test "$rc" -ne 0
check "C  rpmbuild ran before failing (created _topdir)" "$(cat "$rpmbuild_log" 2>/dev/null; cat "$out_log")" \
    grep -qxF "TOPDIR=$repo/build/rpmbuild" "$rpmbuild_log"
check "C  build/rpmbuild is cleaned up when rpmbuild fails" "$(ls -la "$repo/build" 2>&1 || true)" \
    test ! -e "$repo/build/rpmbuild"

# D. Forced RPM copy failure: rpmbuild produces no binary RPM so cp fails;
#    build/rpmbuild is still cleaned up on exit.
newcase
run_rpm STUB_RPMBUILD_NO_RPM=1
check "D  missing binary RPM fails the copy step" "$(cat "$out_log")" \
    test "$rc" -ne 0
check "D  rpmbuild ran before copy failed" "$(cat "$rpmbuild_log" 2>/dev/null; cat "$out_log")" \
    grep -qxF "TOPDIR=$repo/build/rpmbuild" "$rpmbuild_log"
check "D  build/rpmbuild is cleaned up when RPM copy fails" "$(ls -la "$repo/build" 2>&1 || true)" \
    test ! -e "$repo/build/rpmbuild"

# E. Mid-build termination (SIGTERM to the process group, modelling Ctrl-C):
#    build/rpmbuild is cleaned up rather than left behind.
newcase
ready_fifo="$scratch/case$n/ready.fifo"
hold_fifo="$scratch/case$n/hold.fifo"
mkfifo "$ready_fifo" "$hold_fifo"
exec 3<>"$ready_fifo"
(
    cd "$repo"
    exec setsid env -u WEK_RPM_RELEASE \
        HOME="$home_dir" \
        PATH="$stubs:$PATH" \
        STUB_DIR="$stubs" \
        STUB_RPMBUILD_LOG="$rpmbuild_log" \
        STUB_READY_FIFO="$ready_fifo" \
        STUB_HOLD_FIFO="$hold_fifo" \
        bash -c '
            "$1" rpm
            rc_inner=$?
            printf "exited:%d\n" "$rc_inner" > "$STUB_READY_FIFO"
            exit "$rc_inner"
        ' _ "$SCRIPT"
) >"$out_log" 2>&1 &
bg_pid=$!
ready_line=""
read -r -t 5 ready_line <&3 || true
exec 3>&-
kill -TERM -- -"$bg_pid" 2>/dev/null || kill -TERM "$bg_pid" 2>/dev/null || true
wait "$bg_pid" 2>/dev/null
sig_rc=$?
check "E  interrupted build reached rpmbuild mid-flight" "ready='$ready_line' $(cat "$out_log")" \
    test "$ready_line" = "ready"
check "E  interrupted build exits non-zero" "rc=$sig_rc $(cat "$out_log")" \
    test "$sig_rc" -ne 0
check "E  build/rpmbuild is cleaned up on signal interruption" "$(ls -la "$repo/build" 2>&1 || true)" \
    test ! -e "$repo/build/rpmbuild"

# F. Guard against multiple SRPMs: if make-srpm.sh leaves more than one SRPM in
#    $TOP/SRPMS, build_fedora refuses to pass multiple SRPMs to rpmbuild and
#    still cleans up _topdir.
newcase
run_rpm STUB_DOUBLE_SRPM=1
check "F  multiple SRPMs in SRPMS dir fail before invoking rpmbuild" "$(cat "$out_log")" \
    test "$rc" -ne 0
check "F  rpmbuild is never invoked with multiple SRPMs" "$(cat "$rpmbuild_log" 2>/dev/null || true)" \
    test ! -e "$rpmbuild_log"
check "F  build/rpmbuild is cleaned up after SRPM-count failure" "$(ls -la "$repo/build" 2>&1 || true)" \
    test ! -e "$repo/build/rpmbuild"

echo
echo "build-packages RPM _topdir self-test: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]

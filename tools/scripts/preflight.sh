#!/usr/bin/env bash
# Pre-push verification: lint -> submodule build/tests -> main tests ->
# -Werror gate -> standalone QML viewer build -> ASAN+UBSAN gate -> fuzz smoke
# -> mutation gate (--diff-only).
#
# Usage:
#   tools/scripts/preflight.sh              # default gate (lint + build + tests +
#                                      #   -Werror + ASAN+UBSAN + fuzz + mutation
#                                      #   --diff-only, opt-in-to-fatal via
#                                      #   MUTATION_FATAL=1).  Coverage is a
#                                      #   separate opt-in leg: --coverage
#   tools/scripts/preflight.sh --fix        # auto-format then run the default gate
#   tools/scripts/preflight.sh --lint-only  # clang-format + SECURITY.md staleness check (fast)
#   tools/scripts/preflight.sh --no-build   # skip cmake builds, run existing tests only
#   tools/scripts/preflight.sh --no-fuzz    # skip fuzz smoke (lint + tests + Werror +
#                                      #   ASAN still run)
#   tools/scripts/preflight.sh --bootstrap  # (re-)provision fedora distrobox + deps and exit
#   tools/scripts/preflight.sh --tsan       # opt-in TSAN leg: WEK_SANITIZE=thread, runs
#                                      #   scenescript_tests + backend_scene_thread_tests
#   tools/scripts/preflight.sh --sanitize=address,undefined  # opt-in ASAN+UBSAN leg over the
#                                      #   parent + submodule suites (FATAL on any
#                                      #   finding).  The default gate already runs
#                                      #   the audited-clean submodule subset; this
#                                      #   standalone leg adds the parent tests/
#                                      #   project (mpv / QML / file-helper).
#   tools/scripts/preflight.sh --werror     # opt-in -Werror leg: configures the full project
#                                      #   with -DWEK_WERROR=ON and builds the WHOLE
#                                      #   tree (incl. the renderer libs).  FATAL by
#                                      #   default — the whole first-party tree is now
#                                      #   -Wall -Wextra clean and the default flow
#                                      #   gates the same config in step 5a.  Set
#                                      #   WERROR_FATAL=0 to run it advisory.
#   tools/scripts/preflight.sh --coverage   # opt-in coverage leg: builds parent + submodule
#                                      #   with -DCOVERAGE=ON, runs llvm-cov + qmlcov, diffs
#                                      #   totals vs tests/.coverage-baseline.json.  FATAL by
#                                      #   default on a >0.5pp regression — set COVERAGE_FATAL=0
#                                      #   to run it advisory (ad-hoc inspection or
#                                      #   WEK_COVERAGE_REFRESH=1 baseline updates).
#                                      #   Runs in the default gate only when
#                                      #   WEK_COVERAGE_IN_GATE=1 (RAM-bounded build).
#   tools/scripts/preflight.sh --render-smoke # opt-in headless render smoke (D10a): builds the
#                                      #   plain GLFW sceneviewer, renders a tiny fixture
#                                      #   under Mesa lavapipe (CPU Vulkan, no GPU), asserts
#                                      #   rc==0 + non-blank framebuffer. SKIPS cleanly when
#                                      #   lavapipe / a display / WE assets are absent.
#                                      #   NOT in the default gate (lavapipe CPU runs slow).
#   tools/scripts/preflight.sh --render-oracle # opt-in headless render self-comparison: motion
#                                      #   (frame@early != frame@late) + warm==cold (byte-
#                                      #   identical across a cold->warm SPV-cache run) on the
#                                      #   fantasticcar default. SKIPS when assets absent.
#                                      #   NOT in the default gate (lavapipe CPU runs slow).
#
# The --tsan / --sanitize / --werror / --coverage / --render-smoke / --render-oracle
# legs are standalone (lint + that one build/run only); they use fresh build dirs
# (build/impl-tsan / build/impl-asan / build/impl-werror / build/impl-coverage /
# build/impl-d10 / build/impl-oracle) and do not run the normal build/test/fuzz flow.
#
# Env: FUZZ_SECS=N overrides per-target fuzz duration (default 20; 7 targets ≈ 2.3 min).
#      MULL_DIFF_MAX_LINES=N caps the --diff-only mutation leg (default 400 changed
#      lines; 0 = no cap).  Past it the leg is skipped with a warning (mutation.sh
#      exit 79) and the lines are left to a full mutation run.
#      MULL_DIFF_BASE=<ref> moves that leg's diff base off origin/main (HEAD =
#      only the uncommitted change); such a run writes no pass marker.
#
# A complete default run (no --no-fuzz, full-length fuzz, mutation measured or
# unavailable) that leaves the tree untouched writes build/.preflight-pass.json.
# The pre-push hook skips this gate for a pushed commit whose tree is recorded
# there (24 h, exact tree).  WEK_GATE_FORCE=1 on the push reruns it anyway.
#
# Auto-runs on `git push` if hooks are installed:
#   git config core.hooksPath tools/scripts/git-hooks   # enable
#   git push --no-verify                          # skip once
#   WEK_GATE_FORCE=1 git push                     # rerun even if the tree already passed
#   git config --unset core.hooksPath             # disable
#
# Distrobox bootstrap:
#   On the first run (or with --bootstrap) preflight will create the fedora
#   distrobox if missing and install every dependency listed in DEPS_FEDORA
#   below. The list mirrors the README, the RPM/Deb specs, the CI workflows,
#   plus libasan/libubsan/vulkan-validation-layers/vulkan-tools/gdb for
#   sanitizer + Vulkan-debug builds (not yet wired into CI but documented).

set -euo pipefail

# Shared RAM-aware parallelism helper (bounds the memory-heavy coverage build's
# -j), resolved relative to this script before the cd below.
_PF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_PF_DIR/lib/mem.sh"
source "$_PF_DIR/lib/coverage_gate.sh"
source "$_PF_DIR/lib/fuzz_corpus_budget.sh"
source "$_PF_DIR/lib/fuzz_run_verdict.sh"
source "$_PF_DIR/lib/gate_marker.sh"
source "$_PF_DIR/lib/pkg_stamp.sh"
source "$_PF_DIR/lib/mutation_rc.sh"
source "$_PF_DIR/lib/mull_frontend.sh"

# Resolve to the parent repo's working tree even when invoked from inside the
# `src/backend_scene` submodule.  Plain --show-toplevel would land us in the
# submodule, which silently swaps `git ls-files` (lint scope) and `cmake -B
# build/sub -S src/backend_scene` (path doubling) — that wedge once mass-
# reformatted third_party/ headers and tried to build src/backend_scene/src/
# backend_scene.  --show-superproject-working-tree is empty in the parent and
# the submodule path when called from inside the submodule, so we prefer it.
_SUPER=$(git rev-parse --show-superproject-working-tree 2>/dev/null || true)
cd "${_SUPER:-$(git rev-parse --show-toplevel)}"

# ── Args ──────────────────────────────────────────────────────────────────────
MODE=full
NO_FUZZ=0
SAN_SPEC=""
for arg in "$@"; do
    case "$arg" in
        --lint-only) MODE=lint ;;
        --fix)       MODE=fix ;;
        --no-build)  MODE=test-only ;;
        --no-fuzz)   NO_FUZZ=1 ;;
        --bootstrap) MODE=bootstrap ;;
        --tsan)      MODE=sanitize; SAN_SPEC="thread" ;;
        --sanitize=*) MODE=sanitize; SAN_SPEC="${arg#--sanitize=}" ;;
        --werror)    MODE=werror ;;
        --coverage)  MODE=coverage ;;
        --render-smoke) MODE=render-smoke ;;
        --render-oracle) MODE=render-oracle ;;
        -h|--help)
            sed -n '2,73p' "$0"
            exit 0
            ;;
        *) echo "unknown flag: $arg" >&2; exit 2 ;;
    esac
done

# ── Output helpers ────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
    RED=$'\033[1;31m'; GREEN=$'\033[1;32m'; BLUE=$'\033[1;34m'
    YELLOW=$'\033[1;33m'; RESET=$'\033[0m'
else
    RED=""; GREEN=""; BLUE=""; YELLOW=""; RESET=""
fi
step() { printf '\n%s==>%s %s\n' "$BLUE" "$RESET" "$*"; }
ok()   { printf '%s  ok%s  %s\n' "$GREEN" "$RESET" "$*"; }
warn() { printf '%s  warn%s %s\n' "$YELLOW" "$RESET" "$*"; }
fail() { printf '\n%sFAIL:%s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }

# ── Fedora dependency manifest ───────────────────────────────────────────────
# Single source of truth for packages required to build, test, and debug the
# project on a fresh fedora-toolbox. Mirrors README + rpm/wek.spec +
# debian/control + .github/workflows/ci.yml, with extras for ASAN runs and
# Vulkan validation that are documented in CLAUDE.md but not yet in CI.
CONTAINER_NAME="fedora"
CONTAINER_IMAGE="registry.fedoraproject.org/fedora-toolbox:latest"
DEPS_FEDORA=(
    # core toolchain (clang-tools-extra provides clang-format for the lint gate).
    # llvm is NOT pulled in by clang: with CC=clang, cmake picks llvm-ar/llvm-ranlib
    # to archive static libs, and the coverage leg needs llvm-cov/llvm-profdata.
    # Without it a freshly created box dies at the first static library with
    # "llvm-ar: No such file or directory" (exit 127).
    clang clang-tools-extra llvm cmake extra-cmake-modules ninja-build pkgconf-pkg-config git nodejs gdb
    # The LLVM the pinned Mull ships (MULL_LLVM_MAJOR in lib/mull_frontend.sh):
    # Mull trails Fedora's clang, so the mutation leg builds with this one.
    "clang$MULL_LLVM_MAJOR" "llvm$MULL_LLVM_MAJOR"

    # Vulkan (headers + loader devel for cmake's FindVulkan, validation + tools for debug)
    vulkan-headers vulkan-loader-devel vulkan-validation-layers vulkan-tools

    # KDE Plasma 6 / KF6
    plasma-workspace plasma-workspace-devel libplasma-devel plasma-activities-devel
    kf6-kcoreaddons-devel kf6-kpackage-devel kf6-kirigami-devel kf6-kcmutils
    # KF6 runtime integrations referenced by src/CMakeLists.txt: Notifications
    # (KNotification taxonomy), Crash (drkonqi integration), I18n (KI18n
    # catalogs).  Without their -devel siblings the parent plugin .so cannot
    # configure, which breaks the scoped -Werror gate below.
    kf6-knotifications-devel kf6-kcrash-devel kf6-ki18n-devel
    # Optional but used by src/CMakeLists.txt when present (WekShortcuts).  The
    # guard needs GlobalAccel AND CoreAddons AND XmlGui, so dropping kxmlgui
    # silently compiles WekShortcuts.cpp out and the gate still passes.
    kf6-kglobalaccel-devel kf6-kxmlgui-devel

    # Qt 6
    qt6-qtbase-devel qt6-qtbase-private-devel
    qt6-qtdeclarative-devel qt6-qtwebchannel-devel qt6-qtwebsockets-devel
    # src/CMakeLists.txt marks WebEngineCore/WebEngineQuick REQUIRED, so the
    # parent plugin cannot even configure without this.
    qt6-qtwebengine-devel

    # native libs
    lz4-devel mpv-devel freetype-devel fontconfig-devel glfw-devel
    # Probed without REQUIRED, so a box without them still builds green and
    # simply has less in it: libglvnd + mesa-libgbm gate the hardware
    # video-texture decoder, pulseaudio-libs the audio-capture sink rebind.
    # A gate provisioned without them cannot see a regression in either.
    libglvnd-devel mesa-libgbm-devel pulseaudio-libs-devel

    # sanitizer runtimes (libasan.so.8 lives only inside distrobox per CLAUDE.md).
    # libtsan is what the --tsan leg links against.
    libasan libubsan libtsan

    # JSON parsing for opt-in coverage + mutation legs (baseline diff)
    jq

    # test session bus: dbus-daemon ships dbus-run-session, which the
    # tst_mpriscolors ctest wrapper uses to spin up a private bus (nodejs above
    # covers tst_js). Without it that test reports "Not Run", not a clean skip.
    dbus-daemon

    # RPM packaging tests: rpm-build ships rpmspec and /usr/lib/rpm/find-lang.sh
    # for tests/js/packaging-*.test.mjs, which otherwise skip silently.
    rpm-build
)

# ── Distrobox detection + bootstrap ──────────────────────────────────────────
# Returns true when we are already inside a usable Fedora build context, so the
# script runs the gates DIRECTLY instead of trying to `distrobox create`.
#
# Two ways to qualify:
#   1. CI short-circuit: WEK_IN_CI=1 (explicit) or the standard CI=true that CI
#      runners export.  A stock `fedora:latest` container is plain podman/docker
#      with a different (or absent) name= in /run/.containerenv, so the distrobox
#      name probe below would miss it and wrongly attempt a distrobox-create that
#      cannot work inside a container.  The env gate lets preflight run as the
#      comprehensive gate inside ANY Fedora context (CI image, plain container).
#   2. The real distrobox probe: /run/.containerenv carries name="fedora".
# The superproject-CWD guard above still holds — this only changes whether we
# wrap commands in `distrobox enter`, not where we run them.
inside_fedora() {
    [[ "${WEK_IN_CI:-}" == "1" || "${CI:-}" == "true" || "${CI:-}" == "1" ]] && return 0
    [[ -f /run/.containerenv ]] && grep -q 'name="fedora"' /run/.containerenv 2>/dev/null
}

container_exists() {
    # Capture first, then grep the string. Piping `distrobox list` into
    # `grep -q` makes grep close the pipe as soon as it matches; the writer
    # then takes SIGPIPE (exit 141) and `set -o pipefail` reports that as the
    # pipeline status — so this check spuriously failed and the dep bootstrap
    # ran on every host invocation.
    local list
    list=$(distrobox list 2>/dev/null || true)
    grep -qE "^\S+\s*\|\s*${CONTAINER_NAME}\s" <<<"$list"
}

# Fast probe of the lint/test-critical binaries inside an EXISTING box. A box
# created by build-packages.sh (or provisioned against an older DEPS_FEDORA) can
# be missing these, which surfaces as silent ctest "Not Run" or skipped subtests
# — tst_js needs node and rpmspec, tst_mpriscolors needs dbus-run-session —
# instead of a clean failure. When any are absent we re-run the idempotent dnf
# install rather than running the gate against a half-provisioned box.
deps_present() {
    distrobox enter "$CONTAINER_NAME" -- bash -lc \
        "command -v clang-format >/dev/null && command -v node >/dev/null && command -v dbus-run-session >/dev/null && command -v rpmspec >/dev/null && [ -x /usr/lib64/llvm$MULL_LLVM_MAJOR/bin/clang++ ]" \
        >/dev/null 2>&1
}

bootstrap_fedora() {
    step "Bootstrap: fedora distrobox + dependencies"

    # In-container bootstrap: just refresh deps via dnf directly.
    if inside_fedora; then
        warn "running inside fedora distrobox — installing/refreshing deps in place"
        sudo dnf install -y "${DEPS_FEDORA[@]}" \
            || fail "dnf install failed"
        ok "${#DEPS_FEDORA[@]} packages installed"
        return
    fi

    if ! command -v distrobox >/dev/null; then
        fail "distrobox not found on host (needed for builds; install distrobox or re-run from inside the fedora distrobox)"
    fi

    if container_exists; then
        ok "fedora distrobox already exists"
    else
        warn "fedora distrobox missing — creating from ${CONTAINER_IMAGE} (this may take a few minutes)"
        distrobox create --yes -i "$CONTAINER_IMAGE" -n "$CONTAINER_NAME" \
            || fail "distrobox create failed"
        ok "container created"
    fi

    step "Installing fedora deps (${#DEPS_FEDORA[@]} packages — first run can take several minutes)"
    distrobox enter "$CONTAINER_NAME" -- bash -lc "sudo dnf install -y ${DEPS_FEDORA[*]}" \
        || fail "dnf install inside container failed"
    ok "dependencies installed"
}

# ── Distrobox wrapper ────────────────────────────────────────────────────────
# Builds need Fedora dev packages. If we're already inside the fedora
# distrobox, run commands directly; otherwise wrap them in `distrobox enter`.
# Auto-bootstrap when the container is missing so `preflight.sh` works on a
# fresh checkout without manual setup.
if inside_fedora; then
    DBOX_PREFIX=()
    [[ "$MODE" == "bootstrap" ]] && bootstrap_fedora
    ok "running inside fedora distrobox"
else
    if [[ "$MODE" == "bootstrap" ]] || ! container_exists; then
        bootstrap_fedora
    elif ! deps_present; then
        warn "fedora distrobox exists but is missing build/test deps (e.g. after a build-packages.sh recreate) — provisioning"
        bootstrap_fedora
    fi
    DBOX_PREFIX=(distrobox enter "$CONTAINER_NAME" --)
fi
dbox() { "${DBOX_PREFIX[@]}" bash -lc "$*"; }

# Hash of the packages the compilers actually see (the box's, not the host's),
# so a system library upgrade invalidates incremental build dirs; see lib/pkg_stamp.sh.
PKGSET_HASH="$(pkg_hash_from_cmd dbox "source '$_PF_DIR/lib/pkg_stamp.sh'; pkg_set_hash")"

# Bootstrap-only mode: don't run lint/build/tests.
if [[ "$MODE" == "bootstrap" ]]; then
    printf '\n%sBootstrap complete — re-run without --bootstrap to lint/build/test.%s\n' "$GREEN" "$RESET"
    exit 0
fi

# ── Sanitizer legs (opt-in, standalone) ───────────────────────────────────────
# --tsan                    => WEK_SANITIZE=thread  (FATAL on a race)
# --sanitize=address,undefined (etc) => ASAN/UBSAN  (FATAL on any finding)
# Both use fresh build dirs and skip the normal lint/build/test/fuzz flow.
if [[ "$MODE" == "sanitize" ]]; then
    REPO_ROOT="$(pwd)"
    case "$SAN_SPEC" in
        thread)
            step "TSAN leg (WEK_SANITIZE=thread)"
            # Build the Qt SceneScript suite + the focused thread repro under TSAN.
            # backend_scene_thread_tests links wpScene (no Vulkan) and drives the
            # real B5(b) parent-tree fix + a generic atomic<shared_ptr> repro (B5a).
            pkg_stamp_sync build/impl-tsan "$PKGSET_HASH"
            pkg_stamp_write build/impl-tsan "$PKGSET_HASH"
            dbox "CC=/usr/bin/clang CXX=/usr/bin/clang++ \
                  cmake -B build/impl-tsan -S src/backend_scene -G Ninja \
                        -DBUILD_TESTS=ON -DWEK_SANITIZE=thread \
                        -DCMAKE_BUILD_TYPE=Debug \
                  && cmake --build build/impl-tsan -j\$(nproc) \
                        --target scenescript_tests backend_scene_thread_tests" \
                || fail "TSAN build failed"
            ok "TSAN targets built"

            # halt_on_error=1 + a non-zero exitcode make any race fail the leg.
            # Suppress only known-benign Qt/glib/libstdc++ runtime internals.
            local_tsan_opts="suppressions=${REPO_ROOT}/tools/scripts/tsan.supp:halt_on_error=1:exitcode=66"

            step "Run backend_scene_thread_tests under TSAN"
            dbox "TSAN_OPTIONS='${local_tsan_opts}' \
                  QT_QPA_PLATFORM=offscreen \
                  ./build/impl-tsan/src/Test/backend_scene_thread_tests" \
                || fail "backend_scene_thread_tests reported a TSAN race (or crashed)"
            ok "backend_scene_thread_tests: TSAN clean"

            step "Run scenescript_tests under TSAN"
            dbox "TSAN_OPTIONS='${local_tsan_opts}' \
                  QT_QPA_PLATFORM=offscreen \
                  ./build/impl-tsan/src/Test/scenescript_tests" \
                || fail "scenescript_tests reported a TSAN race (or a test failed)"
            ok "scenescript_tests: TSAN clean"

            printf '\n%sTSAN leg passed — no races detected.%s\n' "$GREEN" "$RESET"
            exit 0
            ;;
        *)
            # ASAN/UBSAN (and any address/undefined combo).  FATAL: the submodule
            # doctest suites are audited clean under address+undefined (see
            # tools/scripts/lsan.supp for verified system-library allocations
            # they suppress).  The parent ctest suite now runs under the same
            # leak detection, reusing ${asan_opts}/${lsan_opts} below instead of
            # its own process-wide override.  One of its 26 targets still needs
            # an exclusion: tst_webprofileregistry leaks inside
            # libQt6WebEngineCore with no allocation frame LSan can resolve
            # narrowly enough to suppress by name (a live run found nothing
            # common to every leak block), so it keeps detect_leaks=0 as a
            # per-test ENVIRONMENT override in tests/CMakeLists.txt instead of
            # a blanket disable here. tst_main_integration's leak was a real
            # first-party bug -- FakeContainment/FakeWallpaperItem in
            # tests/qml_integration/ never got a QObject parent -- and is fixed
            # (see buildOwnedFakeWallpaperTree() in FakeWallpaper.h). Still
            # FATAL on anything the submodule suites or the rest of the parent
            # suite find.
            # Build with BUILD_FUZZERS=OFF so the fuzzers' own
            # -fsanitize=fuzzer,... flags don't double-instrument.
            step "Sanitizer leg (WEK_SANITIZE=${SAN_SPEC}) — FATAL on any finding"

            # Submodule suites.
            pkg_stamp_sync build/impl-asan "$PKGSET_HASH"
            pkg_stamp_write build/impl-asan "$PKGSET_HASH"
            dbox "CC=/usr/bin/clang CXX=/usr/bin/clang++ \
                  cmake -B build/impl-asan -S src/backend_scene -G Ninja \
                        -DBUILD_TESTS=ON -DBUILD_FUZZERS=OFF \
                        -DWEK_SANITIZE=${SAN_SPEC} \
                        -DCMAKE_BUILD_TYPE=Debug \
                  && cmake --build build/impl-asan -j\$(nproc) \
                        --target backend_scene_tests scenescript_tests" \
                || fail "submodule sanitizer build failed"

            # A blanket detect_leaks=0 used to sit here, meant to quiet the
            # parsers' long-lived caches -- but ASAN_OPTIONS is process-wide,
            # so it silenced leak detection for everything the binary links,
            # including a real system-library leak inside libmpv/libdrm (see
            # lsan.supp). Leak detection stays ON; verified external allocations
            # are suppressed by name, so a future, unrelated leak still
            # fails this leg. halt_on_error=1 + exit on the first finding so
            # the gate fails loudly.
            asan_opts="detect_leaks=1:halt_on_error=1:print_stacktrace=1"
            ubsan_opts="halt_on_error=1:print_stacktrace=1"
            lsan_opts="suppressions=${_PF_DIR}/lsan.supp"

            step "Run backend_scene_tests under ${SAN_SPEC} (fatal on finding)"
            # WEKDE_HAS_AUDIO_DEVICE intentionally unset (avoids the device-enum hang).
            dbox "ASAN_OPTIONS='${asan_opts}' UBSAN_OPTIONS='${ubsan_opts}' LSAN_OPTIONS='${lsan_opts}' \
                  ./build/impl-asan/src/Test/backend_scene_tests" \
                || fail "backend_scene_tests: sanitizer finding (${SAN_SPEC}) — see log"

            step "Run scenescript_tests under ${SAN_SPEC} (fatal on finding)"
            dbox "ASAN_OPTIONS='${asan_opts}' UBSAN_OPTIONS='${ubsan_opts}' LSAN_OPTIONS='${lsan_opts}' \
                  QT_QPA_PLATFORM=offscreen \
                  ./build/impl-asan/src/Test/scenescript_tests" \
                || fail "scenescript_tests: sanitizer finding (${SAN_SPEC}) — see log"

            # Parent project suites (FileHelper, mpvbackend, etc.).
            step "Build + run parent tests under ${SAN_SPEC} (fatal on finding)"
            pkg_stamp_sync build/impl-asan-main "$PKGSET_HASH"
            pkg_stamp_write build/impl-asan-main "$PKGSET_HASH"
            dbox "CC=/usr/bin/clang CXX=/usr/bin/clang++ \
                  cmake -B build/impl-asan-main -S tests -G Ninja \
                        -DWEK_SANITIZE=${SAN_SPEC} \
                        -DCMAKE_BUILD_TYPE=Debug \
                  && cmake --build build/impl-asan-main -j\$(nproc)" \
                || fail "parent-tests sanitizer build failed"
            # Leak detection stays ON here, same as the submodule suites above
            # -- reuses their ${asan_opts}/${lsan_opts} instead of a
            # process-wide disable. tst_webprofileregistry alone still opts
            # out of leak detection, via its own ENVIRONMENT override in
            # tests/CMakeLists.txt (see the case-arm comment above this
            # block), so this call site doesn't need to know about it.
            dbox "ASAN_OPTIONS='${asan_opts}' UBSAN_OPTIONS='${ubsan_opts}' LSAN_OPTIONS='${lsan_opts}' \
                  QT_QPA_PLATFORM=offscreen \
                  ctest --test-dir build/impl-asan-main --output-on-failure" \
                || fail "parent ctest: sanitizer finding (${SAN_SPEC}) — see log"

            printf '\n%sSanitizer leg passed — no findings.%s\n' "$GREEN" "$RESET"
            exit 0
            ;;
    esac
fi

# ── -Werror leg (opt-in, standalone) ──────────────────────────────────────────
# Configures the FULL project with -DWEK_WERROR=ON and builds it.  WEK_WERROR
# appends -Werror to the first-party warn lists ONLY (third_party + Qt MOC keep
# their own flags by construction), and keeps the -Wconversion/-Wsign-conversion
# family WARNING-only.  Fresh build dir build/impl-werror; skips lint/test/fuzz.
#
# FATAL by default: the whole first-party tree (the shippable targets AND the
# wider renderer libs — Vulkan / VulkanRender / RenderGraph / Scene / Audio /
# Particle) is -Wall -Wextra clean, so a residual first-party warning fails this
# leg.  The default flow gates the same config in step 5a; this standalone leg
# is the whole-tree audit entry point.  Set WERROR_FATAL=0 to run it advisory.
# -DBUILD_TESTS=ON pulls in the parent tests/ AND the submodule's src/Test/
# (one flag, both — BUILD_TESTS is both projects' own option() name, and CMake
# cache vars are global once set via -D), so backend_scene_tests and
# scenescript_tests build under -Werror here too, not just the shippable
# targets and renderer libs.
if [[ "$MODE" == "werror" ]]; then
    step "-Werror leg (WEK_WERROR=ON) — FATAL unless WERROR_FATAL=0"
    pkg_stamp_sync build/impl-werror "$PKGSET_HASH"
    pkg_stamp_write build/impl-werror "$PKGSET_HASH"
    WERR_GEN=""
    [[ ! -f build/impl-werror/CMakeCache.txt ]] && WERR_GEN="-G Ninja"
    if dbox "CC=/usr/bin/clang CXX=/usr/bin/clang++ \
             cmake -B build/impl-werror -S . $WERR_GEN \
                   -DWEK_WERROR=ON -DBUILD_TESTS=ON -DCMAKE_BUILD_TYPE=Debug \
             && cmake --build build/impl-werror -j\$(nproc)"; then
        ok "-Werror build clean (first-party targets warning-free under -Wall -Wextra)"
        printf '\n%sWEK_WERROR leg passed.%s\n' "$GREEN" "$RESET"
        exit 0
    else
        if [[ "${WERROR_FATAL:-1}" == "1" ]]; then
            fail "-Werror build failed — a first-party -Wall/-Wextra warning is now an error (WERROR_FATAL=0 to make advisory)"
        fi
        warn "-Werror build had warnings-as-errors (advisory — WERROR_FATAL=0; see log)"
        printf '\n%s-Werror leg complete (advisory) — residual first-party warnings above.%s\n' "$YELLOW" "$RESET"
        exit 0
    fi
fi

# ── Coverage leg (opt-in, standalone) ─────────────────────────────────────────
# Builds the parent tests AND the submodule tests with -DCOVERAGE=ON (Clang
# source-based coverage), runs each ctest with LLVM_PROFILE_FILE=…/%p.profraw,
# merges per-tree via llvm-profdata, exports totals via `llvm-cov export -format=text`,
# then diffs cxx_lines / cxx_regions / qml / sub_lines / sub_regions against
# tests/.coverage-baseline.json.  Parent ctest also drives the existing qmlcov
# target (custom homegrown QML hits tracer, threshold 95%).
#
# Parent ctest exclusions: tst_qml + tst_main_integration are label/regex-excluded
# because they fail in the standalone tests build (missing native QML types like
# WekNotifier / WekDiagnostics that the full project ships).  The qmlcov target
# re-runs QML coverage independently with its own instrumented mirror.
#
# Submodule ctest: all doctest suites (backend_scene_tests + scenescript_tests
# when Qt is present), no DISPLAY needed.  Build / profile dir is
# build/impl-coverage-sub/.
#
# FATAL by default: a regression beyond the 0.5pp tolerance fails the gate.
# WEK_COVERAGE_REFRESH=1 rewrites tests/.coverage-baseline.json from the
# current numbers (use after intentionally-coverage-affecting changes).
# COVERAGE_FATAL=0 is the escape hatch, read by the leg's own regression check
# below regardless of which path invoked it (standalone or the in-gate
# WEK_COVERAGE_IN_GATE=1 wrapper).
if [[ "$MODE" == "coverage" ]]; then
    step "Coverage leg (-DCOVERAGE=ON, parent + submodule)"

    # RAM-bounded build parallelism: instrumented -O0 -g objects + links are
    # memory-heavy, so cap -j on available RAM.  The CMAKE_JOB_POOL_LINK pool in
    # the COVERAGE cmake blocks then caps concurrent links on top of this.
    cov_jobs="$(mem_bounded_jobs "${WEK_COVERAGE_JOB_MB:-1500}")"
    ok "coverage build: -j$cov_jobs (RAM-bounded), links pooled (COVERAGE_LINK_JOBS)"

    # jq parses llvm-cov export + qmlcov report.json on the host (the script's
    # own context).  llvm-profdata / llvm-cov run inside the distrobox alongside
    # the compilers.  Both checks degrade gracefully when run inside-the-box
    # (jq is in DEPS_FEDORA, llvm-* ship with clang).
    if ! command -v jq >/dev/null; then
        fail "jq not found on host (run: tools/scripts/preflight.sh --bootstrap) — install with 'sudo dnf install jq' or similar"
    fi
    if ! dbox "command -v llvm-profdata >/dev/null && command -v llvm-cov >/dev/null"; then
        fail "llvm-profdata / llvm-cov not found in build env (Clang's coverage tools — install llvm-tools or clang-tools-extra)"
    fi

    # ── Parent coverage build + run ──────────────────────────────────────────
    cov_build="build/impl-coverage"
    rm -rf "$cov_build"
    COV_GEN="-G Ninja"
    dbox "CC=/usr/bin/clang CXX=/usr/bin/clang++ \
          cmake -B $cov_build -S tests $COV_GEN \
                -DCOVERAGE=ON -DCMAKE_BUILD_TYPE=Debug" \
        || fail "coverage configure failed (parent)"
    dbox "cmake --build $cov_build -j$cov_jobs" || fail "coverage build failed (parent)"
    ok "parent coverage build complete"

    # Run ctest with the same exclusions the standalone tests build needs.
    # tst_qml requires real QML plugin types beyond what the standalone build
    # ships; tst_main_integration loads main.qml which references those types.
    step "Run instrumented parent tests (LLVM_PROFILE_FILE=…/%p.profraw)"
    cov_prof_dir="$cov_build/coverage"
    dbox "rm -rf $cov_prof_dir && mkdir -p $cov_prof_dir"
    dbox "cd $cov_build && QT_QPA_PLATFORM=offscreen \
          LLVM_PROFILE_FILE='coverage/%p.profraw' \
          ctest --output-on-failure --label-exclude 'DISPLAY_NEEDED' \
                -E 'tst_main_integration'" \
        || fail "instrumented ctest failed (parent)"

    step "Merge + export parent coverage"
    dbox "llvm-profdata merge -sparse $cov_prof_dir/*.profraw \
          -o $cov_prof_dir/merged.profdata" \
        || fail "llvm-profdata merge failed (parent)"

    # Object set: read from the coverage_objects.txt that tests/CMakeLists.txt
    # writes at configure time, one binary path per line.  Hand-typing the
    # object list here would diverge from that file the moment a test target
    # is added, and llvm-cov treats a missing object as absent rather than as
    # an error, so the report would silently stop covering it.
    cov_manifest="$cov_build/coverage_objects.txt"
    [[ -s "$cov_manifest" ]] || fail "coverage_objects.txt not generated by the coverage configure ($cov_manifest)"
    mapfile -t cov_bins < "$cov_manifest"
    cov_objs="${cov_bins[0]}"
    for cov_bin in "${cov_bins[@]:1}"; do
        cov_objs="$cov_objs -object=$cov_bin"
    done
    cov_ignore='-ignore-filename-regex=(^/usr/|/Qt6/|/tests/tst_|_autogen/|/moc_|third_party|backend_mpv/MpvBackend|backend_mpv/qthelper)'
    dbox "llvm-cov report $cov_objs \
          -instr-profile=$cov_prof_dir/merged.profdata \"$cov_ignore\" \
          > $cov_build/coverage.txt" \
        || fail "llvm-cov report failed (parent)"
    dbox "llvm-cov export -format=text $cov_objs \
          -instr-profile=$cov_prof_dir/merged.profdata \"$cov_ignore\" \
          > $cov_build/coverage.json" \
        || fail "llvm-cov export failed (parent)"

    # QML coverage — runs the existing qmlcov target which writes _qmlcov/report.json.
    # Threshold-fail behaviour stays inside the target; we read the percentage
    # for the baseline diff regardless of pass/fail.
    step "Run qmlcov target"
    qmlcov_rc=0
    dbox "cmake --build $cov_build --target qmlcov -j$cov_jobs" || qmlcov_rc=$?
    if [[ "$qmlcov_rc" != "0" ]]; then
        warn "qmlcov below its internal 95% threshold (rc=$qmlcov_rc) — captured for baseline diff"
    fi

    # ── Submodule coverage build + run ───────────────────────────────────────
    cov_build_sub="build/impl-coverage-sub"
    step "Configure + build submodule with -DCOVERAGE=ON -DBUILD_TESTS=ON"
    rm -rf "$cov_build_sub"
    dbox "CC=/usr/bin/clang CXX=/usr/bin/clang++ \
          cmake -B $cov_build_sub -S src/backend_scene $COV_GEN \
                -DCOVERAGE=ON -DBUILD_TESTS=ON -DCMAKE_BUILD_TYPE=Debug" \
        || fail "coverage configure failed (submodule)"
    # Build only the test targets — full submodule build is unnecessary for coverage.
    dbox "cmake --build $cov_build_sub --target backend_scene_tests -j$cov_jobs" \
        || fail "coverage build failed (submodule: backend_scene_tests)"
    # scenescript_tests target only exists when Qt6 Core/Qml were found at configure.
    if dbox "cmake --build $cov_build_sub --target scenescript_tests -j$cov_jobs" 2>/dev/null; then
        ok "submodule built backend_scene_tests + scenescript_tests"
    else
        warn "scenescript_tests not built (Qt6 Core/Qml absent?) — covering backend_scene_tests only"
    fi

    step "Run instrumented submodule tests (LLVM_PROFILE_FILE=…/%p.profraw)"
    cov_prof_dir_sub="$cov_build_sub/coverage"
    dbox "rm -rf $cov_prof_dir_sub && mkdir -p $cov_prof_dir_sub"
    # Submodule ctest needs WEKDE_HAS_AUDIO_DEVICE absent (default) so the
    # audio-device test gates remain skipped (no live PulseAudio in CI).
    # Exclude backend_scene_thread_tests — it's the TSan-target binary, not
    # built in the coverage configure (would require its own instrumentation
    # path) and contributes no coverage measure we don't already get from the
    # main two doctest suites.
    # ABSOLUTE LLVM_PROFILE_FILE path: submodule ctest tests run from
    # src/Test/ subdir, not $cov_build_sub, so a relative path drops profile
    # data in the wrong place.  Resolve to host-visible absolute path.
    cov_prof_abs_sub="$(realpath "$cov_prof_dir_sub")"
    dbox "cd $cov_build_sub && QT_QPA_PLATFORM=offscreen \
          LLVM_PROFILE_FILE='$cov_prof_abs_sub/%p.profraw' \
          ctest --output-on-failure -E '^backend_scene_thread_tests$'" \
        || fail "instrumented ctest failed (submodule)"

    step "Merge + export submodule coverage"
    dbox "llvm-profdata merge -sparse $cov_prof_dir_sub/*.profraw \
          -o $cov_prof_dir_sub/merged.profdata" \
        || fail "llvm-profdata merge failed (submodule)"

    # Object set: backend_scene_tests + optional scenescript_tests.
    # Ignore mirrors src/backend_scene/src/Test/CMakeLists.txt's coverage target.
    cov_objs_sub="$cov_build_sub/src/Test/backend_scene_tests"
    if [[ -x "$cov_build_sub/src/Test/scenescript_tests" ]]; then
        cov_objs_sub="$cov_objs_sub -object=$cov_build_sub/src/Test/scenescript_tests"
    fi
    cov_ignore_sub='-ignore-filename-regex=(^/usr/|/Qt6/|/third_party/|/src/Test/|/moc_|_autogen/)'
    dbox "llvm-cov report $cov_objs_sub \
          -instr-profile=$cov_prof_dir_sub/merged.profdata \"$cov_ignore_sub\" \
          > $cov_build_sub/coverage.txt" \
        || fail "llvm-cov report failed (submodule)"
    dbox "llvm-cov export -format=text $cov_objs_sub \
          -instr-profile=$cov_prof_dir_sub/merged.profdata \"$cov_ignore_sub\" \
          > $cov_build_sub/coverage.json" \
        || fail "llvm-cov export failed (submodule)"

    # Parse current numbers (parent + submodule + QML).
    cov_json="$cov_build/coverage.json"
    cov_json_sub="$cov_build_sub/coverage.json"
    qmlcov_json="$cov_build/_qmlcov/report.json"
    if [[ ! -s "$cov_json" ]]; then
        fail "parent coverage.json not produced"
    fi
    if [[ ! -s "$cov_json_sub" ]]; then
        fail "submodule coverage.json not produced"
    fi
    cur_cxx_lines=$(jq -r '.data[0].totals.lines.percent' "$cov_json")
    cur_cxx_regions=$(jq -r '.data[0].totals.regions.percent' "$cov_json")
    cur_sub_lines=$(jq -r '.data[0].totals.lines.percent' "$cov_json_sub")
    cur_sub_regions=$(jq -r '.data[0].totals.regions.percent' "$cov_json_sub")
    if [[ -s "$qmlcov_json" ]]; then
        # report.py emits overall_coverage as 0.0..1.0; report as a percentage.
        cur_qml=$(jq -r '.overall_coverage * 100' "$qmlcov_json")
    else
        warn "qmlcov did not produce report.json — recording 0 for QML in this run"
        cur_qml=0
    fi
    printf '%s  current:%s cxx_lines=%.2f cxx_regions=%.2f qml=%.2f sub_lines=%.2f sub_regions=%.2f\n' \
        "$BLUE" "$RESET" "$cur_cxx_lines" "$cur_cxx_regions" "$cur_qml" "$cur_sub_lines" "$cur_sub_regions"

    baseline=tests/.coverage-baseline.json
    if [[ "${WEK_COVERAGE_REFRESH:-0}" == "1" ]]; then
        jq -n --argjson lines "$cur_cxx_lines" \
              --argjson regions "$cur_cxx_regions" \
              --argjson qml "$cur_qml" \
              --argjson sub_lines "$cur_sub_lines" \
              --argjson sub_regions "$cur_sub_regions" \
              '{cxx_lines: $lines, cxx_regions: $regions, qml: $qml,
                sub_lines: $sub_lines, sub_regions: $sub_regions,
                _comment: "Totals from llvm-cov export (parent + submodule) + tools/qmlcov/report.py. Run WEK_COVERAGE_REFRESH=1 tools/scripts/preflight.sh --coverage to update."}' \
            > "$baseline"
        ok "baseline refreshed: $baseline"
        exit 0
    fi

    if [[ ! -s "$baseline" ]]; then
        warn "no baseline file ($baseline) — run WEK_COVERAGE_REFRESH=1 tools/scripts/preflight.sh --coverage to seed"
        printf '\n%sCoverage leg complete (NO BASELINE — informational).%s\n' "$YELLOW" "$RESET"
        exit 0
    fi
    base_lines=$(jq -r '.cxx_lines' "$baseline")
    base_regions=$(jq -r '.cxx_regions' "$baseline")
    base_qml=$(jq -r '.qml' "$baseline")
    base_sub_lines=$(jq -r '.sub_lines // 0' "$baseline")
    base_sub_regions=$(jq -r '.sub_regions // 0' "$baseline")

    # 0.5pp tolerance — typical run-to-run jitter is well below this.
    regressed=0
    awk -v c="$cur_cxx_lines"    -v b="$base_lines"       'BEGIN{exit !((b-c) > 0.5)}' && regressed=1 || true
    awk -v c="$cur_cxx_regions"  -v b="$base_regions"     'BEGIN{exit !((b-c) > 0.5)}' && regressed=1 || true
    awk -v c="$cur_qml"          -v b="$base_qml"         'BEGIN{exit !((b-c) > 0.5)}' && regressed=1 || true
    awk -v c="$cur_sub_lines"    -v b="$base_sub_lines"   'BEGIN{exit !((b-c) > 0.5)}' && regressed=1 || true
    awk -v c="$cur_sub_regions"  -v b="$base_sub_regions" 'BEGIN{exit !((b-c) > 0.5)}' && regressed=1 || true

    if [[ "$regressed" == "1" ]]; then
        warn "coverage regression vs baseline (tolerance 0.5pp):"
        printf '  cxx_lines:    %s -> %s\n' "$base_lines"       "$cur_cxx_lines"
        printf '  cxx_regions:  %s -> %s\n' "$base_regions"     "$cur_cxx_regions"
        printf '  qml:          %s -> %s\n' "$base_qml"         "$cur_qml"
        printf '  sub_lines:    %s -> %s\n' "$base_sub_lines"   "$cur_sub_lines"
        printf '  sub_regions:  %s -> %s\n' "$base_sub_regions" "$cur_sub_regions"
        if [[ "${COVERAGE_FATAL:-1}" == "1" ]]; then
            fail "coverage leg failed (regression vs baseline)"
        fi
        warn "advisory (COVERAGE_FATAL=0) — WEK_COVERAGE_REFRESH=1 to update the baseline"
        printf '\n%sCoverage leg complete (NON-FATAL regression noted).%s\n' "$YELLOW" "$RESET"
        exit 0
    fi
    ok "coverage at/above baseline (tolerance 0.5pp, parent + submodule)"
    printf '\n%sCoverage leg passed.%s\n' "$GREEN" "$RESET"
    exit 0
fi

# ── Render-smoke leg (opt-in, standalone) — D10a ──────────────────────────────
# Builds the plain GLFW sceneviewer and renders a tiny fixture scene headless
# under Mesa lavapipe (CPU Vulkan), asserting rc==0 + a NON-BLANK framebuffer.
# This is the ONLY gate that actually runs the product (Vulkan device creation,
# render-graph build, SPIR-V compile, pass execution, swapchain readback) on a
# machine with no GPU — it catches the "renders all-black / device-init crash"
# regression class that the Vulkan-free unit tests structurally cannot.
#
# DELIBERATELY opt-in (not in the default flow): a CPU-Vulkan render is slow.
# The driver (tools/scripts/render-smoke.sh) self-probes lavapipe + a display
# (xvfb-run preferred, else a live Wayland/X11 session) + the WE assets dir, and
# exits 77 to mean "capability missing — SKIP" so this leg is graceful on a box
# without lavapipe/Xvfb (mirrors the existing skip patterns).
#
# NOTE: the deterministic framebuffer-HASH form (D10b) is deferred — it needs
# the frame-indexed capture trigger from D11 (P1.2); the current wall-clock
# capture varies run-to-run, so only the structural non-blank oracle runs here.
if [[ "$MODE" == "render-smoke" ]]; then
    step "Render smoke (D10a — headless Vulkan via lavapipe)"
    rc=0
    dbox "tools/scripts/render-smoke.sh" || rc=$?
    case "$rc" in
        0)  ok "render smoke passed (rc==0, framebuffer non-blank)"
            printf '\n%sRender-smoke leg passed.%s\n' "$GREEN" "$RESET"
            ;;
        77) ok "render smoke skipped (no lavapipe / display / WE assets — see log)"
            printf '\n%sRender-smoke leg skipped (capability missing).%s\n' "$YELLOW" "$RESET"
            ;;
        *)  fail "render smoke failed (rc=$rc) — render path crashed or framebuffer was BLANK"
            ;;
    esac
    exit 0
fi

# ── opt-in: headless render ORACLE (self-comparison) ──────────────────────────
# Deeper than --render-smoke: renders the fantasticcar bundled default in
# deterministic mode and asserts MOTION (frame@early != frame@late) and
# WARM==COLD (byte-identical capture across a cold->warm SPV-cache run).  Catches
# the "skip work on a cached/warm/per-frame path" regression class (RC2 freeze,
# LD2-B texture-clear) that green headless unit tests cannot.  Opt-in, not in the
# default gate (CPU-Vulkan rendering is slow); self-probes + exits 77 to SKIP
# when lavapipe / display / WE assets / the fantasticcar fixture are absent.
if [[ "$MODE" == "render-oracle" ]]; then
    step "Render oracle (self-comparison — headless Vulkan via lavapipe)"
    rc=0
    dbox "tools/scripts/render-oracle.sh" || rc=$?
    case "$rc" in
        0)  ok "render oracle passed (motion + warm==cold)"
            printf '\n%sRender-oracle leg passed.%s\n' "$GREEN" "$RESET"
            ;;
        77) ok "render oracle skipped (no lavapipe / display / WE assets / fixture — see log)"
            printf '\n%sRender-oracle leg skipped (capability missing).%s\n' "$YELLOW" "$RESET"
            ;;
        *)  fail "render oracle failed (rc=$rc) — motion or warm==cold assertion failed"
            ;;
    esac
    exit 0
fi

# ── 1. Lint: clang-format ─────────────────────────────────────────────────────
# Pass marker: remember what the tree looked like when the gate started, so a
# marker is only written if nothing changed while it ran.  FUZZ_DEGRADED is set
# by the fuzz leg when it measured less than a full default run would.
FUZZ_DEGRADED=0
mrc=0
GATE_IDS_START=""
if [[ "$MODE" == "full" ]]; then
    GATE_IDS_START="$(gate_ids 2>/dev/null)" || GATE_IDS_START=""
fi

step "Lint (clang-format)"
# Route clang-format through the distrobox (DBOX_PREFIX) exactly like the builds
# below, so the container's clang-format is used whether preflight runs from the
# host or from inside the box. Keeps formatting deterministic and removes the
# dependency on a host clang-format being installed (or matching the box's
# version). DBOX_PREFIX is empty inside the box, so this is a no-op there.
if ! dbox "command -v clang-format >/dev/null"; then
    fail "clang-format not found in the fedora distrobox (run: tools/scripts/preflight.sh --bootstrap)"
fi

# Parent-repo C/C++ files only. git ls-files does not recurse into submodules,
# so src/backend_scene/ is excluded automatically (it has its own conventions).
mapfile -t SRCS < <(git ls-files '*.cpp' '*.cc' '*.cxx' '*.c' '*.h' '*.hpp' '*.hxx' \
    | grep -vE '^(build|tests/build|tests/fixtures)/' || true)

if [[ ${#SRCS[@]} -eq 0 ]]; then
    warn "no C/C++ files found"
else
    case "$MODE" in
        fix)
            # `clang-format --dry-run --Werror` exits non-zero on violations.
            # With set -euo pipefail that kills the substitution before -i
            # ever runs, so explicitly swallow the pipeline status.
            BEFORE_HASH=$("${DBOX_PREFIX[@]}" clang-format --dry-run --Werror "${SRCS[@]}" 2>&1 | wc -l || true)
            "${DBOX_PREFIX[@]}" clang-format -i "${SRCS[@]}"
            if [[ "$BEFORE_HASH" -gt 0 ]]; then
                CHANGED=$(git diff --name-only -- "${SRCS[@]}" | wc -l)
                ok "auto-formatted ${CHANGED} files (review with 'git diff' before committing)"
            else
                ok "clang-format clean (${#SRCS[@]} files, no changes needed)"
            fi
            ;;
        *)
            if ! "${DBOX_PREFIX[@]}" clang-format --dry-run --Werror "${SRCS[@]}" 2>&1; then
                fail "clang-format violations — run 'tools/scripts/preflight.sh --fix' to auto-format"
            fi
            ok "clang-format clean (${#SRCS[@]} files)"
            ;;
    esac
fi

# ── 1a. SECURITY.md staleness check ───────────────────────────────────────────
# SECURITY.md used to pin a specific "Supported versions" number in prose, with
# no place in the four-file release-bump set and no check anywhere -- it drifted
# two releases behind before anyone noticed. Fail loudly if a version number
# ever gets pinned back in, instead of trusting the next editor to catch it.
step "SECURITY.md staleness check"
if grep -qE '[0-9]+\.[0-9]+\.x' SECURITY.md; then
    fail "SECURITY.md pins a specific version number in its supported-versions text (it drifts every release -- state the policy without a version instead)"
fi
ok "SECURITY.md has no pinned version token"

[[ "$MODE" == "lint" ]] && { printf '\n%sLint passed.%s\n' "$GREEN" "$RESET"; exit 0; }

# ── 1b. Mutation-gate self-test ───────────────────────────────────────────────
# The mutation leg decides whether a push is allowed, and it once spent months
# reporting a verdict it had never computed.  This checks the gate's own
# decisions against a stub runner in a synthetic tree -- seconds, no Mull, no
# build -- so a gate that has stopped measuring fails here loudly instead of
# further down as a plausible-looking warning.
step "Mutation-gate self-test"
if [[ -x tools/scripts/tests/test-mutation-gate.sh ]]; then
    if ! tools/scripts/tests/test-mutation-gate.sh; then
        fail "mutation gate self-test failed — the gate's pass/fail logic is broken, fix it before trusting any mutation result"
    fi
else
    warn "tools/scripts/tests/test-mutation-gate.sh missing or not executable — skipping"
fi

# ── 1c. Coverage-gate self-test ───────────────────────────────────────────────
# Same reasoning as 1b, for the coverage gate wrapper's own pass/fail decision:
# a stub-driven check that runs in a fraction of a second, ahead of the
# ~3-minute real coverage build that would otherwise be the only way to
# exercise this logic.
step "Coverage-gate self-test"
if [[ -x tools/scripts/tests/test-coverage-gate.sh ]]; then
    if ! tools/scripts/tests/test-coverage-gate.sh; then
        fail "coverage gate self-test failed — coverage_gate.sh wiring is broken, fix it before trusting the coverage leg"
    fi
else
    warn "tools/scripts/tests/test-coverage-gate.sh missing or not executable — skipping"
fi

# ── 1d. Fuzz-gate self-test ────────────────────────────────────────────────────
# Same reasoning as 1b/1c: run.sh's corpus paths and the shared budget check
# have their own decision logic (which directory to read/write, whether a
# corpus is over budget) that a stub-driven check can pin in a fraction of a
# second, ahead of the multi-minute fuzz-smoke section that would otherwise be
# the only way to exercise it.
step "Fuzz-gate self-test"
if [[ -x tools/scripts/tests/test-fuzz-run.sh ]]; then
    if ! tools/scripts/tests/test-fuzz-run.sh; then
        fail "fuzz gate self-test failed — run.sh/budget wiring is broken, fix it before trusting a fuzz run"
    fi
else
    warn "tools/scripts/tests/test-fuzz-run.sh missing or not executable — skipping"
fi

# ── 1e. LSan-suppressions self-test ───────────────────────────────────────────
# Same reasoning as 1b/1c/1d: the sanitizer legs' ASAN_OPTIONS/LSAN_OPTIONS
# wiring is plain text, not a function, so nothing else would catch
# detect_leaks=0 creeping back in or a call site losing its suppressions file
# except actually reading the ASAN gate's own multi-minute output -- this pins
# the wiring and real sanitizer failure propagation with a small fixture instead.
step "LSan-suppressions self-test"
if [[ -x tools/scripts/tests/test-lsan-suppressions.sh ]]; then
    if ! dbox "tools/scripts/tests/test-lsan-suppressions.sh"; then
        fail "LSan suppressions self-test failed — preflight.sh's ASAN_OPTIONS/LSAN_OPTIONS wiring or tools/scripts/lsan.supp has drifted, fix it before trusting the ASAN gate's leak detection"
    fi
else
    warn "tools/scripts/tests/test-lsan-suppressions.sh missing or not executable — skipping"
fi

# ── 1f. Build-corpus self-test ────────────────────────────────────────────────
# build-corpus.sh's three seeding loops (loose .mdl/.tex, archive-embedded
# .mdl/.tex, raw .pkg into WPPkgFs) had no automated coverage of their own --
# a synthetic workshop dir and a stub wp-pkg pin the contract in a fraction of
# a second, same reasoning as 1b/1c/1d.
step "Build-corpus self-test"
if [[ -x tools/scripts/tests/test-build-corpus.sh ]]; then
    if ! tools/scripts/tests/test-build-corpus.sh; then
        fail "build-corpus self-test failed — build-corpus.sh's seeding loops are broken"
    fi
else
    warn "tools/scripts/tests/test-build-corpus.sh missing or not executable — skipping"
fi

# ── 1f2. make-srpm submodule self-test ────────────────────────────────────────
# make-srpm.sh must pack tracked edits without discarding them, refuse a dirty
# submodule that is off its recorded commit, and warn about untracked files it
# won't pack.  A tiny parent + submodule fixture with stub rpmbuild pins all of
# it on the host.
step "make-srpm submodule self-test"
if [[ -x tools/scripts/tests/test-make-srpm-submodule.sh ]]; then
    if ! tools/scripts/tests/test-make-srpm-submodule.sh; then
        fail "make-srpm submodule self-test failed — make-srpm.sh may discard submodule edits or pack the wrong commit"
    fi
else
    warn "tools/scripts/tests/test-make-srpm-submodule.sh missing or not executable — skipping"
fi

# ── 1g. -Werror full-tree wiring self-test ────────────────────────────────────
# Same reasoning as 1b/1c/1d/1e/1f: the -Werror legs' BUILD_TESTS=ON flag and
# the doctest/scenescript/wescene-renderer/standalone_view warning-flag
# plumbing are all plain text (CMake args and target_compile_options calls),
# so nothing else would catch a dropped flag except actually running the
# multi-minute -Werror build and noticing a target silently went unchecked.
step "-Werror full-tree wiring self-test"
if [[ -x tools/scripts/tests/test-werror-full-tree.sh ]]; then
    if ! tools/scripts/tests/test-werror-full-tree.sh; then
        fail "-Werror full-tree wiring self-test failed — preflight.sh's -Werror legs or the submodule's warning-flag CMake plumbing has drifted"
    fi
else
    warn "tools/scripts/tests/test-werror-full-tree.sh missing or not executable — skipping"
fi

# ── 1h. Pass-marker self-test ─────────────────────────────────────────────────
# The pre-push hook trusts build/.preflight-pass.json to skip this whole gate, so
# the tree id behind it (working tree, not HEAD) and the refusal rules for
# partial runs are pinned against synthetic repos before anything relies on them.
step "Pass-marker self-test"
if [[ -x tools/scripts/tests/test-gate-marker.sh ]]; then
    if ! tools/scripts/tests/test-gate-marker.sh; then
        fail "pass-marker self-test failed — gate_marker.sh or its preflight wiring is broken, a stale marker could skip the push gate"
    fi
else
    warn "tools/scripts/tests/test-gate-marker.sh missing or not executable — skipping"
fi

# ── 1i. Pre-push hook self-test ───────────────────────────────────────────────
step "Pre-push hook self-test"
if [[ -x tools/scripts/tests/test-pre-push-hook.sh ]]; then
    if ! tools/scripts/tests/test-pre-push-hook.sh; then
        fail "pre-push hook self-test failed — the hook skips (or runs) the gate when it should not"
    fi
else
    warn "tools/scripts/tests/test-pre-push-hook.sh missing or not executable — skipping"
fi

# ── 1j. Mutation exit-code self-test ──────────────────────────────────────────
step "Mutation exit-code self-test"
if [[ -x tools/scripts/tests/test-mutation-rc.sh ]]; then
    if ! tools/scripts/tests/test-mutation-rc.sh; then
        fail "mutation exit-code self-test failed — a run that measured nothing could read as a pass, or a skip as a finding"
    fi
else
    warn "tools/scripts/tests/test-mutation-rc.sh missing or not executable — skipping"
fi

# ── 1k. Package-set stamp self-test ───────────────────────────────────────────
step "Package-set stamp self-test"
if [[ -x tools/scripts/tests/test-pkg-stamp.sh ]]; then
    if ! tools/scripts/tests/test-pkg-stamp.sh; then
        fail "package-set stamp self-test failed — a system library upgrade could leave stale objects in the gate build dirs"
    fi
else
    warn "tools/scripts/tests/test-pkg-stamp.sh missing or not executable — skipping"
fi

# ── 1l. RPM _topdir self-test ─────────────────────────────────────────────────
step "RPM _topdir self-test"
if [[ -x tools/scripts/tests/test-build-packages-rpm-topdir.sh ]]; then
    if ! tools/scripts/tests/test-build-packages-rpm-topdir.sh; then
        fail "RPM _topdir self-test failed — build-packages.sh may write to /tmp, leak _topdir on failure, or rebuild stale SRPMs"
    fi
else
    warn "tools/scripts/tests/test-build-packages-rpm-topdir.sh missing or not executable — skipping"
fi

# ── 2. Build submodule (with tests) ───────────────────────────────────────────
# Only force -G Ninja on fresh dirs; otherwise reuse the existing generator so
# we don't fight with manual build dirs the user already configured.
if [[ "$MODE" != "test-only" ]]; then
    step "Build submodule (src/backend_scene, BUILD_TESTS=ON)"
    pkg_stamp_sync build/sub "$PKGSET_HASH"
    # Stamp now: every object this run compiles uses the current packages, even
    # if the build fails and the next run resumes it.
    pkg_stamp_write build/sub "$PKGSET_HASH"
    SUB_GEN=""
    [[ ! -f build/sub/CMakeCache.txt ]] && SUB_GEN="-G Ninja"
    # BUILD_FUZZERS=ON adds the fuzz_* targets without compiling them — section
    # 6 builds them on demand. Configuring once here keeps the cache consistent.
    dbox "CC=/usr/bin/clang CXX=/usr/bin/clang++ \
          cmake -B build/sub -S src/backend_scene $SUB_GEN \
                -DBUILD_TESTS=ON -DBUILD_TOOLS=ON -DBUILD_FUZZERS=ON \
                -DCMAKE_BUILD_TYPE=Debug \
          && cmake --build build/sub -j\$(nproc)" \
        || fail "submodule build failed"
    ok "submodule built"
fi

# ── 3. Run submodule tests ────────────────────────────────────────────────────
step "Submodule tests"
[[ -x build/sub/src/Test/backend_scene_tests ]] \
    || fail "build/sub/src/Test/backend_scene_tests not built (run without --no-build)"
dbox "./build/sub/src/Test/backend_scene_tests" || fail "backend_scene_tests failed"
ok "backend_scene_tests passed"
dbox "./build/sub/src/Test/scenescript_tests"   || fail "scenescript_tests failed"
ok "scenescript_tests passed"

# ── 4. Build main project tests ───────────────────────────────────────────────
if [[ "$MODE" != "test-only" ]]; then
    step "Build main project tests (tests/)"
    pkg_stamp_sync build/tests "$PKGSET_HASH"
    # Stamp now: every object this run compiles uses the current packages, even
    # if the build fails and the next run resumes it.
    pkg_stamp_write build/tests "$PKGSET_HASH"
    TEST_GEN=""
    [[ ! -f build/tests/CMakeCache.txt ]] && TEST_GEN="-G Ninja"
    dbox "CC=/usr/bin/clang CXX=/usr/bin/clang++ \
          cmake -B build/tests -S tests $TEST_GEN \
                -DCMAKE_BUILD_TYPE=Debug \
          && cmake --build build/tests -j\$(nproc)" \
        || fail "tests build failed"
    ok "tests built"
fi

# ── 5. Run main tests via ctest ───────────────────────────────────────────────
step "Main project tests (ctest)"
dbox "ctest --test-dir build/tests --output-on-failure" || fail "ctest failed"
ok "ctest passed"

# ── 5a. -Werror gate (whole first-party tree, default-gate FATAL) ─────────────
# The entire first-party tree is now -Wall -Wextra clean: the four shippable /
# dlopen'd targets (WallpaperEngineKde, mpvbackend, wescene-renderer-qml,
# wpParticle) AND the wider renderer libs (Vulkan, VulkanRender, RenderGraph,
# Scene, Audio, Particle).  -DWEK_WERROR=ON gates the whole tree: WekWarnings.cmake
# appends -Werror to every first-party warn list (the conversion family stays
# warning-only), and cmake/WekWerrorScoped.cmake no-ops under WEK_WERROR so there
# is no double-apply.  Clang only — the audit was under clang, and GCC categorises
# several diagnostics differently, so downstream GCC packagers build with
# WEK_WERROR OFF.  Persistent build dir build/werror-shippable, kept separate from
# build/sub / build/tests; reuse on repeat runs.  -DBUILD_TESTS=ON also reaches
# backend_scene_tests and scenescript_tests (both binaries and every source
# they compile directly, including SceneWallpaper.cpp's first-ever
# warning-flagged compile via wescene-renderer) — this is the only gate leg
# that builds those two targets under -Werror.
if [[ "$MODE" != "test-only" ]]; then
    step "-Werror gate (whole first-party tree, WEK_WERROR=ON)"
    pkg_stamp_sync build/werror-shippable "$PKGSET_HASH"
    # Stamp now: every object this run compiles uses the current packages, even
    # if the build fails and the next run resumes it.
    pkg_stamp_write build/werror-shippable "$PKGSET_HASH"
    WERR_SCOPED_GEN=""
    [[ ! -f build/werror-shippable/CMakeCache.txt ]] && WERR_SCOPED_GEN="-G Ninja"
    if dbox "CC=/usr/bin/clang CXX=/usr/bin/clang++ \
             cmake -B build/werror-shippable -S . $WERR_SCOPED_GEN \
                   -DWEK_WERROR=ON -DBUILD_TESTS=ON -DCMAKE_BUILD_TYPE=Debug \
             && cmake --build build/werror-shippable -j\$(nproc)"; then
        ok "-Werror clean (whole first-party tree under -Wall -Wextra)"
    else
        fail "-Werror gate failed — a -Wall/-Wextra regression in first-party code (shippable targets or renderer libs) is now an error"
    fi
fi

# ── 5a2. Standalone QML viewer build (compile-only, BUILD_QML=ON) ─────────────
# sceneviewer-script (qmlviewer.cpp) is the tool this project's own debugging
# notes reach for first, but standalone_view is its own top-level CMake project
# and this step is the only place that build is guaranteed to run on every
# push -- render-smoke.sh/render-oracle.sh also configure BUILD_QML=ON and
# build sceneviewer-script now, but both stay opt-in and self-probe lavapipe/a
# display/the WE assets dir, skipping cleanly when any are missing. A real
# compile break here went unnoticed for as long as
# --deterministic/--screenshot-at-frame sat parsed-but-unread in qmlviewer.cpp --
# nothing forced anyone to compile the file that would have needed them. Release,
# not Debug: SCENE_VIEWER_ASAN defaults ON and only gates on $<CONFIG:Debug>, so a
# Debug configure here would silently rebuild the whole renderer stack under ASan
# on every push -- Release matches how render-smoke.sh/render-oracle.sh already
# configure this same CMake project and keeps this what it's meant to be: a plain
# compile+link, no live Vulkan device or display needed. Also builds the plain
# sceneviewer (GLFW) target, which has no coverage in the default gate either --
# render-smoke.sh/render-oracle.sh are themselves opt-in legs. Persistent build
# dir build/viewer-gate, reused on repeat runs so only the first run pays the
# cold configure+build (measured cold ~30s, warm no-op ~0.4s on this box).
if [[ "$MODE" != "test-only" ]]; then
    step "Standalone QML viewer build (BUILD_QML=ON, sceneviewer-script)"
    pkg_stamp_sync build/viewer-gate "$PKGSET_HASH"
    # Stamp now: every object this run compiles uses the current packages, even
    # if the build fails and the next run resumes it.
    pkg_stamp_write build/viewer-gate "$PKGSET_HASH"
    QML_GATE_GEN=""
    [[ ! -f build/viewer-gate/CMakeCache.txt ]] && QML_GATE_GEN="-G Ninja"
    if dbox "CC=/usr/bin/clang CXX=/usr/bin/clang++ \
             cmake -B build/viewer-gate -S src/backend_scene/standalone_view $QML_GATE_GEN \
                   -DBUILD_QML=ON -DCMAKE_BUILD_TYPE=Release \
             && cmake --build build/viewer-gate -j\$(nproc) --target sceneviewer sceneviewer-script"; then
        ok "standalone QML viewer builds clean (sceneviewer, sceneviewer-script)"
    else
        fail "standalone QML viewer build failed — qmlviewer.cpp / main.qml / the QML-bridge-only parts of SceneBackend.cpp don't compile"
    fi
fi

# ── 5b. Sanitizer gate (ASAN+UBSAN over submodule doctest suites, FATAL) ─────
# The parsers + scene runtime are the highest-risk untrusted-input surface and
# are audited clean under address+undefined sanitizers.  Gate every push on
# them so an ASAN heap/UAF or UBSAN find blocks the push instead of slipping
# in unobserved. Leak detection stays ON. The real-GPU lifetime suite reports
# NVIDIA EGL/GBM allocations retained after correct teardown,
# with some frames unloaded before LSan runs (see issue #41). Broad DBus or
# allocator suppressions would hide unrelated leaks. Run that suite separately
# with nonfatal LSan reports; ASAN/UBSAN remain fatal. First-party GPU leaks
# are also visible but nonfatal; LSan cannot distinguish their ownership.
# --sanitize=address,undefined retains the full-suite leak diagnostic.
# Fontconfig config-loading shutdown state is narrowly suppressed in lsan.supp.
# Memory/UB findings fail the leg. Fresh build dir (build/asan-gate) reused
# on repeat runs; BUILD_FUZZERS=OFF so the fuzzers' own -fsanitize=fuzzer flags
# don't double-instrument.  The wider parent-tests + full-suite sanitizer run
# is still advisory via --sanitize=address,undefined (parent QML / mpv tests
# not yet audited clean).
if [[ "$MODE" != "test-only" ]]; then
    step "Sanitizer gate (ASAN+UBSAN over submodule doctest suites)"
    pkg_stamp_sync build/asan-gate "$PKGSET_HASH"
    # Stamp now: every object this run compiles uses the current packages, even
    # if the build fails and the next run resumes it.
    pkg_stamp_write build/asan-gate "$PKGSET_HASH"
    ASAN_GATE_GEN=""
    [[ ! -f build/asan-gate/CMakeCache.txt ]] && ASAN_GATE_GEN="-G Ninja"
    dbox "CC=/usr/bin/clang CXX=/usr/bin/clang++ \
          cmake -B build/asan-gate -S src/backend_scene $ASAN_GATE_GEN \
                -DBUILD_TESTS=ON -DBUILD_FUZZERS=OFF \
                -DWEK_SANITIZE=address,undefined \
                -DCMAKE_BUILD_TYPE=Debug \
          && cmake --build build/asan-gate -j\$(nproc) \
                --target backend_scene_tests scenescript_tests" \
        || fail "ASAN gate build failed"
fi

step "Run backend_scene_tests under ASAN+UBSAN (gate)"
gate_asan_opts="detect_leaks=1:halt_on_error=1:print_stacktrace=1"
gate_ubsan_opts="halt_on_error=1:print_stacktrace=1"
gate_lsan_opts="suppressions=${_PF_DIR}/lsan.supp"
gate_gpu_suite='HWVideoTextureDecoder GPU buffer lifetime'
dbox "ASAN_OPTIONS='${gate_asan_opts}' UBSAN_OPTIONS='${gate_ubsan_opts}' LSAN_OPTIONS='${gate_lsan_opts}' \
      ./build/asan-gate/src/Test/backend_scene_tests --test-suite-exclude='${gate_gpu_suite}'" \
    || fail "backend_scene_tests: sanitizer finding (ASAN/UBSAN) — investigate then re-run"
ok "backend_scene_tests: ASAN+UBSAN+LSan clean (except real-GPU suite below)"

step "Run real-GPU lifetime suite under ASAN+UBSAN (external shutdown leaks not gated)"
# Integrated LSan exitcode=0 also changes ASAN/UBSAN fatal exit codes.
# Abort on memory/UB errors so only leak reports may return success.
dbox "ASAN_OPTIONS='${gate_asan_opts}:abort_on_error=1' UBSAN_OPTIONS='${gate_ubsan_opts}:abort_on_error=1' LSAN_OPTIONS='${gate_lsan_opts}:exitcode=0' \
      ./build/asan-gate/src/Test/backend_scene_tests --test-suite='${gate_gpu_suite}'" \
    || fail "GPU lifetime suite: sanitizer finding (ASAN/UBSAN) or test failure"
ok "GPU lifetime suite: memory safety checks passed (all LSan leak reports are nonfatal)"

step "Run scenescript_tests under ASAN+UBSAN (gate)"
dbox "ASAN_OPTIONS='${gate_asan_opts}' UBSAN_OPTIONS='${gate_ubsan_opts}' LSAN_OPTIONS='${gate_lsan_opts}' \
      QT_QPA_PLATFORM=offscreen \
      ./build/asan-gate/src/Test/scenescript_tests" \
    || fail "scenescript_tests: sanitizer finding (ASAN/UBSAN) — investigate then re-run"
ok "scenescript_tests: ASAN+UBSAN clean"

# ── 6. Fuzz smoke (libFuzzer seeded regression gate) ─────────────────────────
# Catches the unbounded-resize / unterminated-buffer bug class on parser entry
# points (WPMdlParser, WPTexImageParser). Seeded from
# tests/fuzz_corpus/<target>/seed/ (cold-start fallback when seed dir is
# absent). Each harness ~30s; ~3 min total across 9 targets.
# Findings (crash/oom/timeout/leak) under build/sub/fuzz-crashes/ fail the gate.
if [[ "$NO_FUZZ" == "0" ]]; then
    FUZZ_SECS="${FUZZ_SECS:-20}"
    # A shorter smoke than the default is a weaker gate; it must not earn a marker.
    (( FUZZ_SECS < 20 )) && FUZZ_DEGRADED=1
    FUZZ_TARGETS=(WPMdlParser WPPkgFs WPTexImageParser
                  WPShaderParser WPShaderCompile WPSceneParser
                  WPParticleParser WPSoundParser WPJsonParse)
    step "Fuzz smoke (libFuzzer seeded, ${FUZZ_SECS}s × ${#FUZZ_TARGETS[@]} targets)"

    # Size budget: each tests/fuzz_corpus/<target>/seed must be <= 200 KB and
    # <= 50 files.
    for d in tests/fuzz_corpus/*/seed; do
        [[ -d "$d" ]] || continue
        # check_fuzz_corpus_budget's own $msg already starts with "budget
        # exceeded: ..." -- prefixing the same words here read as "budget
        # exceeded exceeded" to whoever hit the gate.
        msg=$(check_fuzz_corpus_budget "$d" 204800 50) || fail "fuzz corpus $msg"
    done

    if [[ "$MODE" != "test-only" ]]; then
        dbox "cmake --build build/sub --target fuzzers -j\$(nproc)" \
            || fail "fuzzer build failed"
    fi

    crash_dir=build/sub/fuzz-crashes
    rm -rf "$crash_dir" && mkdir -p "$crash_dir"

    for target in "${FUZZ_TARGETS[@]}"; do
        binary="build/sub/src/Test/fuzz_$target"
        if [[ ! -x "$binary" ]]; then
            warn "fuzz_$target not built — skipping"
            FUZZ_DEGRADED=1
            continue
        fi
        corpus="build/sub/fuzz-corpus-$target"
        mkdir -p "$corpus"
        seed_dir="tests/fuzz_corpus/$target/seed"
        # libFuzzer exits non-zero on first finding (or if killed / OOM / unable
        # to start).  set -o pipefail inside dbox carries that exit status out
        # through tail so we can capture it in frc instead of discarding it.
        # Pass the checked-in seed dir as a read-only secondary corpus when
        # present; libFuzzer accepts multiple positional corpora and uses the
        # first writable one for newly-discovered mutants.
        corpus_args="$corpus"
        [[ -d "$seed_dir" ]] && corpus_args="$corpus $seed_dir"
        frc=0
        dbox "set -o pipefail; $binary $corpus_args \
                -max_total_time=$FUZZ_SECS -timeout=15 -max_len=65536 \
                -malloc_limit_mb=1024 -rss_limit_mb=2048 \
                -artifact_prefix=$crash_dir/ -print_final_stats=1 2>&1 \
              | tail -8" || frc=$?
        artifacts=$(find "$crash_dir" -maxdepth 1 -type f \
            \( -name 'crash-*' -o -name 'oom-*' \
               -o -name 'timeout-*' -o -name 'leak-*' \) 2>/dev/null | wc -l)
        if [[ "$artifacts" -gt 0 ]]; then
            echo
            echo "Findings in $crash_dir:"
            find "$crash_dir" -maxdepth 1 -type f \
                \( -name 'crash-*' -o -name 'oom-*' \
                   -o -name 'timeout-*' -o -name 'leak-*' \) \
                -printf '  %f\n' | sort
        fi
        IFS=$'\t' read -r vlevel vmsg < <(fuzz_run_verdict "$artifacts" "$frc" "$target" "$FUZZ_SECS" "$crash_dir/")
        if [[ "$vlevel" == "ok" ]]; then
            ok "$vmsg"
        else
            fail "${vmsg:-fuzz_$target verdict helper produced no output}"
        fi
    done
fi

# ── 7. Coverage gate (parent + submodule) — opt-in-to-default ────────────────
# The instrumented build now RAM-bounds its -j (tools/scripts/lib/mem.sh) and
# caps concurrent links via a Ninja job pool (the COVERAGE cmake blocks), so it
# no longer OOMs alongside a wide build.  It still costs a full instrumented
# rebuild (~3 min), so it stays OUT of the default push until WEK_COVERAGE_IN_GATE=1.
# Run it as a nested --coverage invocation so the ~200-line leg isn't duplicated.
if [[ "$MODE" == "full" && "${WEK_COVERAGE_IN_GATE:-0}" == "1" ]]; then
    step "Coverage gate (WEK_COVERAGE_IN_GATE=1)"
    # The nested `--coverage` invocation shares this process's COVERAGE_FATAL,
    # so its exit code already reflects the fatal-or-tolerated decision -- a
    # second read of COVERAGE_FATAL here would just recompute a different
    # answer from the same input the leg already used. (MUTATION_FATAL is
    # read only inside preflight.sh, never inside mutation.sh, for the same
    # reason: the wrapper that owns the decision should be the only one that
    # makes it.)
    run_coverage_gate tools/scripts/preflight.sh --coverage
fi

# ── 8. Mutation gate (Mull --diff-only --strict) — opt-in-to-fatal ───────────
# Exit 79 = the diff is past MULL_DIFF_MAX_LINES, so nothing was measured; it is
# a warning even under MUTATION_FATAL=1 (the lines belong to a full run), but it
# keeps this run from earning a pass marker.
# mutation.sh RAM-bounds its worker count + build -j (tools/scripts/lib/mem.sh)
# so it no longer OOMs alongside the other legs, and fast-exits 0 when the diff
# maps no covered source (no build).  Non-fatal during soft-launch; set
# MUTATION_FATAL=1 to block a push on a new surviving mutant.  Exit 77 = the Mull
# runner/build is unavailable (fresh checkout / offline) -> clean skip.
# mutation.sh does its own distrobox routing, so call it directly (not via dbox).
if [[ "$MODE" == "full" ]]; then
    step "Mutation gate (Mull --diff-only --strict)"
    mrc=0
    [[ -n "${MULL_DIFF_BASE:-}" ]] && warn "mutation leg measures from MULL_DIFF_BASE=$MULL_DIFF_BASE, not origin/main"
    tools/scripts/mutation.sh --diff-only --strict || mrc=$?
    IFS=$'\t' read -r mlevel mmsg < <(mutation_rc_verdict "$mrc")
    case "$mlevel" in
        ok)   ok "$mmsg" ;;
        warn) warn "$mmsg" ;;
        *)    fail "$mmsg" ;;
    esac
fi

# ── Pass marker ──────────────────────────────────────────────────────────────
# Record this tree as passed so the pre-push hook can skip an identical rerun.
# Only a complete run on an untouched tree qualifies: the ids must be the same
# at the end as at the start, or an edit landed mid-run and the gate vouched for
# a tree that no longer exists.
if [[ "$MODE" == "full" ]]; then
    if [[ -z "$GATE_IDS_START" ]]; then
        warn "no pass marker: could not take tree ids at the start of the run"
    elif ! gate_marker_should_write "$MODE" "$NO_FUZZ" "$FUZZ_DEGRADED" "$mrc"; then
        warn "no pass marker: this run did not measure everything (--no-fuzz, short or partial fuzz, mutation unmeasured, or MULL_DIFF_BASE set)"
    else
        GATE_IDS_END="$(gate_ids 2>/dev/null)" || GATE_IDS_END=""
        if [[ "$GATE_IDS_END" != "$GATE_IDS_START" ]]; then
            warn "no pass marker: the tree changed while the gate ran"
        else
            read -r _gate_p _gate_s <<<"$GATE_IDS_END"
            if gate_marker_write "$_gate_p" "$_gate_s"; then
                ok "pass marker written: $GATE_MARKER_FILE (tree ${_gate_p:0:10})"
            else
                warn "no pass marker: could not write $GATE_MARKER_FILE"
            fi
        fi
    fi
fi

# Reaching here means every gate above passed (set -e exits non-zero earlier
# otherwise), so force a clean exit 0 -- a SIGPIPE on this final write (e.g.
# under a git hook's captured stdout) must not turn a green run into a failed
# push.
printf '\n%sAll preflight checks passed — safe to push.%s\n' "$GREEN" "$RESET" 2>/dev/null || true
exit 0

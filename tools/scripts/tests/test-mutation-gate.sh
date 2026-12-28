#!/usr/bin/env bash
# Self-test for the mutation gate's decision logic.
#
# Testing a test runner sounds circular, but this gate is the thing that decides
# whether a push is allowed, and it spent about three months reporting a verdict
# it had never computed: Mull's warmup exceeded the timeout, Mull treats that as
# fatal and emits no report, and the driver turned the resulting nonzero exit
# into "new surviving mutant(s)".  A broken measurement is indistinguishable from
# a finding unless something asserts the difference -- that is what this file is.
#
# It never invokes Mull.  A stub runner stands in for it, so the whole suite runs
# in seconds against a synthetic repo root, and each case pins one decision the
# gate has to get right.
#
#   tools/scripts/tests/test-mutation-gate.sh
#
# Exits 0 when every case passes, 1 otherwise.

set -uo pipefail
# preflight.sh runs this from whatever environment the gate was started in; the
# cases pin these themselves, so an inherited value must not change their meaning.
unset MULL_DIFF_BASE MULL_DIFF_MAX_LINES MUTATION_FATAL
# Run the gate as if already inside the box, so no case reaches the real
# distrobox.  The one case about the host-to-box hop unsets it and fakes
# distrobox instead.
export WEK_IN_CI=1

REAL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
GATE="$REAL_ROOT/tools/scripts/mutation.sh"
PASS=0
FAIL=0
TMPS=()

RED=$'\033[31m'; GREEN=$'\033[32m'; RESET=$'\033[0m'

cleanup() { for d in "${TMPS[@]:-}"; do [[ -n "$d" && -d "$d" ]] && rm -rf "$d"; done; }
trap cleanup EXIT

# A stub standing in for mull-runner.  Answers the capability probe, then either
# writes an Elements report into --report-dir or writes nothing at all,
# according to $STUB_REPORT in its environment.
write_stub() {
    local path="$1"
    mkdir -p "$(dirname "$path")"
    cat > "$path" <<'STUB'
#!/usr/bin/env bash
# --help is the driver's capability probe; naming Elements selects that reporter.
for a in "$@"; do
    if [[ "$a" == "--help" ]]; then
        echo "  - Elements:  Mutation Testing Elements JSON/HTML report"
        exit 0
    fi
done
dir=""
prev=""
for a in "$@"; do
    [[ "$prev" == "--report-dir" ]] && dir="$a"
    prev="$a"
done
# Records the per-mutant address-space limit this invocation observed, so a
# case can assert mutation.sh actually set ulimit -v before exec'ing the
# runner rather than trusting the wrapper silently worked.
if [[ -n "$dir" ]]; then
    mkdir -p "$dir"
    ulimit -Sv > "$dir/observed-ulimit.txt" 2>/dev/null || echo unlimited > "$dir/observed-ulimit.txt"
    # And the environment the test binary would inherit, for the cases that
    # pin what reaches a target's tests (GPU opt-in, headless Qt).
    {
        echo "WEK_GPU_TESTS=${WEK_GPU_TESTS-<unset>}"
        echo "QT_QPA_PLATFORM=${QT_QPA_PLATFORM-<unset>}"
        echo "DISPLAY=${DISPLAY-<unset>}"
        echo "WAYLAND_DISPLAY=${WAYLAND_DISPLAY-<unset>}"
    } > "$dir/observed-env.txt"
fi
# A per-target body wins over the shared one, so a case can give two targets
# different results for the same mutant -- which is the only way to see whether
# the aggregate treats "killed here, survived there" as killed.
tgt="$(basename "${dir:-}")"
var="STUB_REPORT_${tgt}"
filevar="STUB_REPORT_FILE_${tgt}"
# A body too big for a single argv/env string (thousands of survivors) can't
# ride in STUB_REPORT itself -- exec'ing this very stub with that env var set
# would hit the same MAX_ARG_STRLEN this stub exists to help reproduce.
# STUB_REPORT_FILE instead names a file already holding the report; only the
# path travels through the environment.
bodyfile="${!filevar:-${STUB_REPORT_FILE:-}}"
if [[ -n "$bodyfile" ]]; then
    mkdir -p "$dir"
    cp "$bodyfile" "$dir/report.json"
    exit 0
fi
body="${!var:-${STUB_REPORT:-none}}"
# STUB_REPORT=none reproduces a Mull run that died before reporting (the
# timed-out warmup); anything else is a JSON body to drop in as the report.
if [[ "$body" == "none" ]]; then
    echo "[error] Original test failed (warmup run)" >&2
    exit 1
fi
# A clean run with nothing in scope: Mull says so and writes no report at all.
# Distinct from "none", which is a run that died before it could report.
if [[ "$body" == "nomutants" ]]; then
    echo "[info] No mutants found. Mutation score: infinitely high"
    exit 0
fi
mkdir -p "$dir"
printf '%s' "$body" > "$dir/report.json"
STUB
    chmod +x "$path"
}

# A stub standing in for `ninja -t commands <target>` -- the post-build
# instrumentation check (mutation.sh's check_mull_instrumentation) invokes
# this, not the real build, so a case can pin exactly what the "compile
# commands" looked like without an actual cmake/ninja build.  Prints
# $STUB_NINJA_COMMANDS verbatim; the check only cares about the text of each
# line, never ninja's real dependency graph.
write_stub_ninja() {
    local path="$1"
    mkdir -p "$(dirname "$path")"
    cat > "$path" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${STUB_NINJA_COMMANDS:-}"
STUB
    chmod +x "$path"
}

# Gives a make_root() sandbox what check_mull_instrumentation() needs to
# actually run against it, instead of taking its "no build.ninja -- nothing
# to check" early exit: a build.ninja placeholder (only its existence is
# read; its content never is) under the target's build dir, plus MULL_NINJA_BIN
# pointed at an absolute stub script so the check never touches PATH or a real
# ninja/distrobox.
prep_ninja_drift_root() {  # prep_ninja_drift_root <root> <build-dir-relative-to-root>
    local root="$1" build_dir="$2"
    mkdir -p "$root/$build_dir"
    : > "$root/$build_dir/build.ninja"
    write_stub_ninja "$root/stubbin/ninja"
}

# Build a synthetic repo root the gate can run against.
make_root() {
    local root
    root="$(mktemp -d /tmp/wek-mutgate-XXXXXX)"
    TMPS+=("$root")
    # A real git repo, because the gate resolves its own working tree with
    # `git rev-parse` and overwrites any inherited _SUPER.  Making the sandbox a
    # repo is the honest seam: the gate runs exactly the code it runs in anger.
    git -C "$root" init -q
    mkdir -p "$root/build/impl-mutation" \
             "$root/build/impl-mutation-sub/src/Test" \
             "$root/tests" \
             "$root/src/backend_scene"
    write_stub "$root/build/impl-mutation/_mull/usr/bin/mull-runner-22"
    # Stand-in test binaries: the gate only checks they are executable.
    # Include every target src/FileHelper.cpp maps to in tests/CMakeLists.txt so
    # --diff-only cases editing FileHelper.cpp do not have missing sibling bins.
    for _t in tst_filehelper tst_playlist_manager tst_thumbnail_grabber; do
        printf '#!/bin/sh\nexit 0\n' > "$root/build/impl-mutation/$_t"
        chmod +x "$root/build/impl-mutation/$_t"
    done
    printf '#!/bin/sh\nexit 0\n' > "$root/build/impl-mutation-sub/src/Test/backend_scene_tests"
    printf '#!/bin/sh\nexit 0\n' > "$root/build/impl-mutation-sub/src/Test/scenescript_tests"
    chmod +x "$root/build/impl-mutation-sub/src/Test/backend_scene_tests" \
             "$root/build/impl-mutation-sub/src/Test/scenescript_tests"
    # Both configs, because every target now resolves one and the gate refuses
    # to mutate a target it cannot configure.
    cp "$REAL_ROOT/src/backend_scene/mull.yml" "$root/src/backend_scene/mull.yml"
    cp "$REAL_ROOT/tests/mull.yml" "$root/tests/mull.yml"
    printf '{"survivors":[]}\n' > "$root/tests/.mull-baseline.json"
    printf '%s' "$root"
}

# An Elements report body.  Args are "relpath:line:mutator" triples, made
# absolute under $root so the driver's repo-leaf stripping has something to bite.
report_json() {
    local root="$1"; shift
    python3 - "$root" "$@" <<'PY'
import json, sys
root = sys.argv[1]
files = {}
for spec in sys.argv[2:]:
    rel, line, mutator = spec.rsplit(":", 2)
    key = f"{root}/{rel}"
    files.setdefault(key, {"mutants": []})["mutants"].append(
        {"id": f"{rel}:{line}", "mutatorName": mutator,
         "location": {"start": {"line": int(line)}}, "status": "Survived"})
print(json.dumps({"files": files}))
PY
}


# Like report_json but every spec carries an explicit status, so a case can
# describe one target killing a mutant another target merely links.
report_json_status() {
    local root="$1"; shift
    python3 - "$root" "$@" <<'PYEOF'
import json, sys
root = sys.argv[1]
files = {}
for spec in sys.argv[2:]:
    rel, line, mutator, status = spec.rsplit(":", 3)
    key = f"{root}/{rel}"
    files.setdefault(key, {"mutants": []})["mutants"].append(
        {"id": f"{rel}:{line}", "mutatorName": mutator,
         "location": {"start": {"line": int(line)}}, "status": status})
print(json.dumps({"files": files}))
PYEOF
}

# Like report_json, but attaches a `source` field to the file entry (the whole
# file's text, as Mull's Elements reporter embeds it) and an explicit
# start/end line range per mutant, so the normalisation jq has something to
# slice the mutated line's text out of.  Args are
# "startline:endline:mutator" triples; all mutants land on the same file,
# since that is the only shape these tests need.
report_json_src() {  # report_json_src <root> <file> <source> <spec...>
    local root="$1" file="$2" source="$3"; shift 3
    python3 - "$root" "$file" "$source" "$@" <<'PY'
import json, sys
root, file, source = sys.argv[1], sys.argv[2], sys.argv[3]
specs = sys.argv[4:]
mutants = []
for spec in specs:
    startline, endline, mutator = spec.split(":")
    mutants.append({
        "id": f"{file}:{startline}", "mutatorName": mutator,
        "location": {"start": {"line": int(startline)}, "end": {"line": int(endline)}},
        "status": "Survived"})
files = {f"{root}/{file}": {"source": source, "mutants": mutants}}
print(json.dumps({"files": files}))
PY
}

run_gate() {  # run_gate <root> <stub-report> <args...> ; echoes output, returns rc
    local root="$1" body="$2"; shift 2
    ( cd "$root" && MUTATION_SKIP_BUILD=1 STUB_REPORT="$body" \
        MULL_WORKERS=1 "$GATE" "$@" 2>&1 )
}

check() {  # check <name> <condition-desc> <actual-rc> <expected-rc> <output> [must-contain]
    local name="$1" rc="$3" want="$4" out="$5" needle="${6:-}"
    local ok=1
    [[ "$rc" == "$want" ]] || ok=0
    [[ -n "$needle" ]] && ! grep -qiF -- "$needle" <<<"$out" && ok=0
    if [[ "$ok" == "1" ]]; then
        printf '  %sok%s   %s\n' "$GREEN" "$RESET" "$name"
        PASS=$((PASS + 1))
    else
        printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$name"
        printf '        expected rc=%s got rc=%s' "$want" "$rc"
        [[ -n "$needle" ]] && printf ', expected output to contain: %s' "$needle"
        printf '\n'
        sed 's/^/        | /' <<<"$out" | tail -15
        FAIL=$((FAIL + 1))
    fi
}

echo "== mutation gate self-test =="

# 1. The regression that started this: a runner that dies before reporting must
#    not be laundered into a survivor verdict.
root="$(make_root)"
out="$(run_gate "$root" none --target tst_filehelper --strict)"; rc=$?
check "a run that produces no report exits 78, not a survivor verdict" \
      "" "$rc" 78 "$out" "no target produced a mutation report"

# 2. The root cause: Mull silently not reading mull.yml.  The only observable
#    symptom was survivors from paths the config excludes, so assert on that
#    rather than on the config having been passed.
root="$(make_root)"
body="$(report_json "$root" "src/backend_scene/third_party/nlohmann/json.hpp:12:cxx_gt_to_ge")"
out="$(run_gate "$root" "$body" --target backend_scene_tests --strict)"; rc=$?
check "survivors from an excluded path fail the run" \
      "" "$rc" 1 "$out" "excluded"

# 3. Same defect, caught one step earlier: no config means an unfiltered run,
#    which is twice the work and mutates third_party.  Refuse rather than drift.
root="$(make_root)"
rm -f "$root/src/backend_scene/mull.yml"
body="$(report_json "$root" "src/WPShaderParser.cpp:10:cxx_gt_to_ge")"
out="$(run_gate "$root" "$body" --target backend_scene_tests --strict)"; rc=$?
check "a missing mull.yml fails instead of mutating unfiltered" \
      "" "$rc" 1 "$out" "mull.yml"

# 4. The verdict has to survive being printed.  With more survivors than the
#    listing shows, head closes the pipe; under `set -euo pipefail` that used to
#    kill the script with 141 before it reached its own pass/fail decision.
root="$(make_root)"
specs=(); for i in $(seq 1 40); do specs+=("src/FileHelper.cpp:$i:cxx_gt_to_ge"); done
body="$(report_json "$root" "${specs[@]}")"
out="$(run_gate "$root" "$body" --target tst_filehelper --strict)"; rc=$?
check "40 new survivors exit 1 with a verdict, not SIGPIPE" \
      "" "$rc" 1 "$out" "new surviving mutant"

# 5. The happy path still passes: everything already in the baseline is not new.
root="$(make_root)"
cat > "$root/tests/.mull-baseline.json" <<'EOF'
{"survivors":[{"file":"src/FileHelper.cpp","line":10,"mutator":"cxx_gt_to_ge"}]}
EOF
body="$(report_json "$root" "src/FileHelper.cpp:10:cxx_gt_to_ge")"
out="$(run_gate "$root" "$body" --target tst_filehelper --strict)"; rc=$?
check "survivors already in the baseline pass" \
      "" "$rc" 0 "$out" "no new surviving mutants"


# 6. Mull mutates the working tree, so the target selector has to read it too.
#    Reading only committed history runs the wrong binaries and reports
#    survivors that the missing binary would have killed -- a clean gate that
#    has measured nothing, which is the same failure this file exists for.
#    FileHelper.cpp is committed well before HEAD and edited only in the tree,
#    so committed history alone cannot see it.  origin/main exists here\n#    because that is what makes the three-dot range succeed in anger --\n#    without it the fallback diff, which does read the tree, hides the bug.
root="$(make_root)"
gitc() { git -C "$root" -c user.email=t@t -c user.name=t "$@"; }
mkdir -p "$root/src"
printf 'int f(){return 0;}\n' > "$root/src/FileHelper.cpp"
gitc add src/FileHelper.cpp; gitc commit -q -m adds-filehelper
gitc update-ref refs/remotes/origin/main HEAD
printf 'x\n' > "$root/README.md"
gitc add README.md; gitc commit -q -m unrelated-tip
# The change under test: uncommitted, exactly like a sweep mid-review.
printf 'int f(){return 1;}\n' > "$root/src/FileHelper.cpp"
body="$(report_json "$root" "src/FileHelper.cpp:1:cxx_gt_to_ge")"
out="$(run_gate "$root" "$body" --diff-only --strict)"; rc=$?
check "an uncommitted source change selects its own test binary" \
      "" "$rc" 1 "$out" "tst_filehelper"


# 7. A mutant is dead if any suite kills it.  Several binaries link the same
#    TU -- tst_playlist_manager compiles FileHelper.cpp for the one function it
#    needs -- so a mutant in a read path it never calls survives there while the
#    file's own suite kills it.  Unioning the per-target survivor lists reports
#    that as a finding; the honest aggregate subtracts what was killed.
root="$(make_root)"
gitc7() { git -C "$root" -c user.email=t@t -c user.name=t "$@"; }
printf '#!/bin/sh\nexit 0\n' > "$root/build/impl-mutation/tst_playlist_manager"
chmod +x "$root/build/impl-mutation/tst_playlist_manager"
mkdir -p "$root/src"
printf 'a\n' > "$root/src/FileHelper.cpp"; printf 'b\n' > "$root/src/PlaylistManager.cpp"
gitc7 add src/FileHelper.cpp src/PlaylistManager.cpp; gitc7 commit -q -m sources
gitc7 update-ref refs/remotes/origin/main HEAD
printf 'a2\n' > "$root/src/FileHelper.cpp"; printf 'b2\n' > "$root/src/PlaylistManager.cpp"
killed="$(report_json_status "$root" "src/FileHelper.cpp:144:cxx_gt_to_ge:Killed")"
lived="$(report_json_status "$root" "src/FileHelper.cpp:144:cxx_gt_to_ge:Survived")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 \
        STUB_REPORT="$lived" \
        STUB_REPORT_tst_filehelper="$killed" \
        STUB_REPORT_tst_playlist_manager="$lived" \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "a mutant its own suite kills is not resurrected by another target" \
      "" "$rc" 0 "$out"


# 8. "Nothing to mutate" is a clean result, not a failed measurement.  Mull
#    writes no report when the diff holds no mutable lines -- a build-system or
#    comment-only change does this -- and the driver cannot tell that apart from
#    a run that died before reporting.  Reporting 78 there sends you hunting a
#    warmup timeout that never happened.
root="$(make_root)"
out="$(run_gate "$root" "nomutants" --target tst_filehelper --strict)"; rc=$?
check "a run with no mutants in scope is a pass, not an unmeasurable run" \
      "" "$rc" 0 "$out" "no mutants"

# 9. The baseline keys on line number alone, so an edit that inserts lines
#    above a survivor shifts it out from under its own entry: reported as a
#    brand-new survivor at the new line, while the stale entry never matches
#    anything again.  Matching on the mutated line's own text, not just its
#    number, survives the shift.
root="$(make_root)"
cat > "$root/tests/.mull-baseline.json" <<'EOF'
{"survivors":[{"file":"src/FileHelper.cpp","line":10,"mutator":"cxx_gt_to_ge","line_text":"if (x > 0) {"}]}
EOF
src=$'l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\nl11\nl12\nl13\nl14\nl15\nif (x > 0) {'
body="$(report_json_src "$root" "src/FileHelper.cpp" "$src" "16:16:cxx_gt_to_ge")"
out="$(run_gate "$root" "$body" --target tst_filehelper --strict)"; rc=$?
check "an inserted line above a survivor is matched by text, not reported new" \
      "" "$rc" 0 "$out" "line 16, was line 10"

# 10. The reverse of #9, and the test that stops the fix from collapsing to
#     "match on {file,mutator}, ignore the line entirely": the SAME file,
#     line and mutator, but a DIFFERENT expression, must still count as new.
#     Today's {file,line,mutator} key already matches here and reports a
#     false-negative "no new survivors" -- the shipped bug, not a crash.
root="$(make_root)"
cat > "$root/tests/.mull-baseline.json" <<'EOF'
{"survivors":[{"file":"src/FileHelper.cpp","line":10,"mutator":"cxx_gt_to_ge","line_text":"if (x > 0) {"}]}
EOF
src=$'l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nif (y > 0) {'
body="$(report_json_src "$root" "src/FileHelper.cpp" "$src" "10:10:cxx_gt_to_ge")"
out="$(run_gate "$root" "$body" --target tst_filehelper --strict)"; rc=$?
check "a different mutation at the same file, line and mutator is still reported new" \
      "" "$rc" 1 "$out" "new surviving mutant"

# 11. --refresh-baseline used to be an unconditional overwrite of the whole
#     file with this run's survivor set.  Scoping a refresh to one target
#     (or a --diff-only run) must never touch a baseline entry for a file
#     that target does not cover -- PlaylistManager.cpp here, which
#     tst_filehelper never links.
root="$(make_root)"
cat > "$root/tests/.mull-baseline.json" <<'EOF'
{"survivors":[
  {"file":"src/FileHelper.cpp","line":10,"mutator":"cxx_gt_to_ge"},
  {"file":"src/PlaylistManager.cpp","line":20,"mutator":"cxx_lt_to_le"}
]}
EOF
body="$(report_json "$root" "src/FileHelper.cpp:10:cxx_gt_to_ge")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 STUB_REPORT="$body" MULL_WORKERS=1 \
        "$GATE" --target tst_filehelper --refresh-baseline 2>&1 )"; rc=$?
after="$(cat "$root/tests/.mull-baseline.json")"
check "refreshing one target does not delete another target's baseline entries" \
      "" "$rc" 0 "$(printf '%s\n---baseline after---\n%s\n' "$out" "$after")" \
      '"file": "src/PlaylistManager.cpp"'

# 12. The other half of #11: a target's refresh must still drop its OWN
#     entries once they genuinely stop reproducing, or "scope-safe" would
#     have overcorrected into "refresh never removes anything".
root="$(make_root)"
cat > "$root/tests/.mull-baseline.json" <<'EOF'
{"survivors":[
  {"file":"src/FileHelper.cpp","line":10,"mutator":"cxx_gt_to_ge"},
  {"file":"src/PlaylistManager.cpp","line":20,"mutator":"cxx_lt_to_le"}
]}
EOF
body="$(report_json_status "$root" "src/FileHelper.cpp:10:cxx_gt_to_ge:Killed")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 STUB_REPORT="$body" MULL_WORKERS=1 \
        "$GATE" --target tst_filehelper --refresh-baseline 2>&1 )"; rc=$?
after="$(cat "$root/tests/.mull-baseline.json")"
combined="$(printf '%s\n---baseline after---\n%s\n' "$out" "$after")"
if [[ "$rc" == "0" ]] \
   && ! grep -q '"file": "src/FileHelper.cpp"' <<<"$after" \
   && grep -q '"file": "src/PlaylistManager.cpp"' <<<"$after"; then
    printf '  %sok%s   %s\n' "$GREEN" "$RESET" \
        "refreshing after a genuine fix drops the now-dead entry, in scope"
    PASS=$((PASS + 1))
else
    printf '  %sFAIL%s %s\n' "$RED" "$RESET" \
        "refreshing after a genuine fix drops the now-dead entry, in scope"
    sed 's/^/        | /' <<<"$combined" | tail -20
    FAIL=$((FAIL + 1))
fi

# 13. Outside of a refresh, a survivor the baseline still lists but the
#     current run no longer reproduces should be named as resolved -- not
#     silently ignored, and not treated as a reason to fail the gate.
root="$(make_root)"
cat > "$root/tests/.mull-baseline.json" <<'EOF'
{"survivors":[{"file":"src/FileHelper.cpp","line":10,"mutator":"cxx_gt_to_ge"}]}
EOF
body="$(report_json_status "$root" "src/FileHelper.cpp:10:cxx_gt_to_ge:Killed")"
out="$(run_gate "$root" "$body" --target tst_filehelper --strict)"; rc=$?
check "a survivor no longer reproduced is reported resolved without failing the gate" \
      "" "$rc" 0 "$out" "no longer survives"

# 14. clang-format reflows plenty of lines in this repo (`git log --oneline
#     --grep="^clang-format$" -i` turns up several standalone commits) --
#     reindentation or extra internal whitespace must not manufacture a new
#     survivor.  A comparison that only trims the outer edges would still
#     break on an internal reflow, so this pins collapsing internal runs too.
root="$(make_root)"
cat > "$root/tests/.mull-baseline.json" <<'EOF'
{"survivors":[{"file":"src/FileHelper.cpp","line":10,"mutator":"cxx_gt_to_ge","line_text":"if (x > 0) {"}]}
EOF
src=$'l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\nl11\nl12\nl13\n        if (x   >   0)   {  '
body="$(report_json_src "$root" "src/FileHelper.cpp" "$src" "14:14:cxx_gt_to_ge")"
out="$(run_gate "$root" "$body" --target tst_filehelper --strict)"; rc=$?
check "reindentation of an unrelated wrapping change does not manufacture a new survivor" \
      "" "$rc" 0 "$out"

# 15. Required, not optional: reachable today.  ThumbnailGrabber.cpp has the
#     identical `else if (ev->event_id == MPV_EVENT_END_FILE) {` guard at two
#     separate lines, both live cxx_eq_to_ne candidates.  Matching on text
#     alone, with no tie-break, would fold both into one slot and silently
#     swallow the second mutant.  The baseline's one entry must claim only
#     its nearest twin; the other must still be reported new.
root="$(make_root)"
cat > "$root/tests/.mull-baseline.json" <<'EOF'
{"survivors":[{"file":"src/backend_mpv/ThumbnailGrabber.cpp","line":80,"mutator":"cxx_eq_to_ne","line_text":"else if (ev->event_id == MPV_EVENT_END_FILE) {"}]}
EOF
line='else if (ev->event_id == MPV_EVENT_END_FILE) {'
filler=""
for i in $(seq 1 79); do filler+="f$i"$'\n'; done
src="${filler}${line}"$'\n'
for i in $(seq 81 104); do src+="f$i"$'\n'; done
src+="${line}"
body="$(report_json_src "$root" "src/backend_mpv/ThumbnailGrabber.cpp" "$src" \
    "80:80:cxx_eq_to_ne" "105:105:cxx_eq_to_ne")"
out="$(run_gate "$root" "$body" --target tst_filehelper --strict)"; rc=$?
name="two identical-text mutants in the same file resolve by nearest line, not by first-match collision"
if [[ "$rc" == "1" ]] && grep -q ':105 \[cxx_eq_to_ne\]' <<<"$out" \
   && ! grep -q ':80 \[cxx_eq_to_ne\]' <<<"$out"; then
    printf '  %sok%s   %s\n' "$GREEN" "$RESET" "$name"
    PASS=$((PASS + 1))
else
    printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$name"
    sed 's/^/        | /' <<<"$out" | tail -20
    FAIL=$((FAIL + 1))
fi

# 16. A line can look like a perfectly normal statement and still be the
#     WRONG one: real baseline drift (found migrating the committed baseline
#     for this task) puts a comparison mutator's recorded line on a
#     statement with no comparison operator in it at all -- the code shifted
#     and dragged a different, unrelated statement into that line number.
#     "looks like a statement" alone waves that through; migrate must also
#     check the mutator's own operator is textually present.
root="$(make_root)"
mkdir -p "$root/src"
cat > "$root/src/Foo.cpp" <<'EOF'
int compute(int value) {
    const int cOpen = value;
    return cOpen;
}
EOF
cat > "$root/tests/.mull-baseline.json" <<'EOF'
{"survivors":[{"file":"src/Foo.cpp","line":2,"mutator":"cxx_add_to_sub"}]}
EOF
out="$( cd "$root" && "$GATE" --migrate-baseline 2>&1 )"; rc=$?
after="$(cat "$root/tests/.mull-baseline.json")"
combined="$(printf '%s\n---baseline after---\n%s\n' "$out" "$after")"
if [[ "$rc" == "1" ]] && grep -qi "no '" <<<"$out" && ! grep -q '"line_text"' <<<"$after"; then
    printf '  %sok%s   %s\n' "$GREEN" "$RESET" \
        "a line with no matching operator for its mutator is an orphan, not a migration"
    PASS=$((PASS + 1))
else
    printf '  %sFAIL%s %s\n' "$RED" "$RESET" \
        "a line with no matching operator for its mutator is an orphan, not a migration"
    sed 's/^/        | /' <<<"$combined" | tail -20
    FAIL=$((FAIL + 1))
fi

# 17. An operator character INSIDE a quoted literal must not count as the
#     mutator's operator being present -- src/FileHelper.cpp:101 is exactly
#     this: `after == QLatin1Char('>')` has a `'>'` character literal but no
#     bare `>` comparison anywhere on the line, yet a plain substring test
#     sees the `>` byte and "migrates" cxx_gt_to_ge/cxx_gt_to_le onto it. Both
#     quoting styles have to be stripped before the check runs, and a sibling
#     line with a real, un-quoted operator must still migrate normally.
root="$(make_root)"
mkdir -p "$root/src"
cat > "$root/src/Foo.cpp" <<'EOF'
int check(int value, const char *sym) {
    bool q1 = (sym[0] == '>');
    bool q2 = (strcmp(sym, ">") == 0);
    if (value > 0) return 1;
    return 0;
}
EOF
cat > "$root/tests/.mull-baseline.json" <<'EOF'
{"survivors":[
  {"file":"src/Foo.cpp","line":2,"mutator":"cxx_gt_to_ge"},
  {"file":"src/Foo.cpp","line":3,"mutator":"cxx_gt_to_ge"},
  {"file":"src/Foo.cpp","line":4,"mutator":"cxx_gt_to_ge"}
]}
EOF
out="$( cd "$root" && "$GATE" --migrate-baseline 2>&1 )"; rc=$?
after="$(cat "$root/tests/.mull-baseline.json")"
combined="$(printf '%s\n---baseline after---\n%s\n' "$out" "$after")"
line2_text="$(jq -r '.survivors[] | select(.line==2) | .line_text // "MISSING"' <<<"$after")"
line3_text="$(jq -r '.survivors[] | select(.line==3) | .line_text // "MISSING"' <<<"$after")"
line4_text="$(jq -r '.survivors[] | select(.line==4) | .line_text // "MISSING"' <<<"$after")"
name="an operator inside a quoted literal (either quote style) is not mistaken for the operator itself"
if [[ "$rc" == "1" ]] && [[ "$line2_text" == "MISSING" ]] && [[ "$line3_text" == "MISSING" ]] \
   && [[ "$line4_text" == "if (value > 0) return 1;" ]]; then
    printf '  %sok%s   %s\n' "$GREEN" "$RESET" "$name"
    PASS=$((PASS + 1))
else
    printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$name"
    printf '        line2 line_text=%s line3 line_text=%s line4 line_text=%s\n' \
        "$line2_text" "$line3_text" "$line4_text"
    sed 's/^/        | /' <<<"$combined" | tail -20
    FAIL=$((FAIL + 1))
fi

# 18. A first-party TU behind a mutation-instrumented binary that carries no
#     -fpass-plugin (the exact shape a static library linked but never
#     instrumented left) must fail the run before any mutant is ever
#     measured -- not quietly report "no mutants in scope" for code Mull
#     never actually saw.  The ar/ranlib line ahead of the compile line is
#     load-bearing, not decoration: a real `ninja -t commands` dump is mostly
#     link/archive steps with no `-c <file>` in them at all, and a first draft
#     of this check read one via `x="$(grep ... | awk ...)"` -- under this
#     script's `set -o pipefail`, grep finding no match on that line exits 1,
#     the assignment inherits it, and `set -e` kills the whole gate right
#     there with no message at all.  A single-line stub never exercised that
#     line shape and shipped it anyway.
root="$(make_root)"
prep_ninja_drift_root "$root" "build/impl-mutation"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 WEK_IN_CI=1 MULL_WORKERS=1 \
        MULL_NINJA_BIN="$root/stubbin/ninja" STUB_REPORT=nomutants \
        STUB_NINJA_COMMANDS=$'/usr/bin/llvm-ar qc src/Utils/libwpUtils.a src/Utils/CMakeFiles/wpUtils.dir/Logging.cpp.o && /usr/bin/llvm-ranlib src/Utils/libwpUtils.a\nclang++ -Isomewhere -c /var/home/bazzite/build/wallpaper-engine-kde-plugin/src/backend_scene/src/Utils/FpsCounter.cpp -o CMakeFiles/wpUtils.dir/FpsCounter.cpp.o' \
        "$GATE" --target tst_filehelper --strict 2>&1 )"; rc=$?
check "a first-party TU built without -fpass-plugin fails before mutating" \
      "" "$rc" 1 "$out" "never instrumented"

# 19. The inverse of #18: the identical compile line (with the same leading
#     ar/ranlib line), this time correctly carrying -fpass-plugin, must not
#     trip the check -- proves #18 is testing the FLAG's presence, not merely
#     a first-party path showing up in the compile commands at all.
root="$(make_root)"
prep_ninja_drift_root "$root" "build/impl-mutation"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 WEK_IN_CI=1 MULL_WORKERS=1 \
        MULL_NINJA_BIN="$root/stubbin/ninja" STUB_REPORT=nomutants \
        STUB_NINJA_COMMANDS=$'/usr/bin/llvm-ar qc src/Utils/libwpUtils.a src/Utils/CMakeFiles/wpUtils.dir/Logging.cpp.o && /usr/bin/llvm-ranlib src/Utils/libwpUtils.a\nclang++ -Isomewhere -fpass-plugin=/plugin.so -c /var/home/bazzite/build/wallpaper-engine-kde-plugin/src/backend_scene/src/Utils/FpsCounter.cpp -o CMakeFiles/wpUtils.dir/FpsCounter.cpp.o' \
        "$GATE" --target tst_filehelper --strict 2>&1 )"; rc=$?
check "the same TU correctly instrumented does not trip the drift check" \
      "" "$rc" 0 "$out" "no mutants"

# 20. A diff range that ADDS a first-party file must get a second Mull pass
#     scoped to exactly that file (includePaths, no gitDiffRef), merged into
#     the same aggregate as the primary pass.  Mull's own git-diff filter has
#     no delta for a path absent from the base tree, so without this second
#     pass the added file's mutants are silently dropped no matter how much
#     arithmetic/comparison logic they hold.
root="$(make_root)"
gitc20() { git -C "$root" -c user.email=t@t -c user.name=t "$@"; }
mkdir -p "$root/src"
printf 'int f(){return 0;}\n' > "$root/src/FileHelper.cpp"
gitc20 add src/FileHelper.cpp; gitc20 commit -q -m base
gitc20 update-ref refs/remotes/origin/main HEAD
# FileHelper.cpp is also edited here, not just NewHelper.cpp added: target
# selection maps changed files to binaries via tests/CMakeLists.txt, and
# NewHelper.cpp (not a real project source) maps to nothing on its own --
# without an edit to a file that DOES map to tst_filehelper, this diff would
# select no target at all and the added-files pass would never be reached.
printf 'int f(){return 1;}\n' > "$root/src/FileHelper.cpp"
printf 'bool eq(int a,int b){return a==b;}\n' > "$root/src/NewHelper.cpp"
gitc20 add src/FileHelper.cpp src/NewHelper.cpp
gitc20 commit -q -m edits-filehelper-adds-new-helper
primary_body="$(report_json "$root" "src/FileHelper.cpp:1:cxx_eq_to_ne")"
added_body="$(report_json "$root" "src/NewHelper.cpp:1:cxx_eq_to_ne")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 \
        STUB_REPORT_tst_filehelper="$primary_body" \
        STUB_REPORT_tst_filehelper_added="$added_body" \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
added_cfg="$root/build/impl-mutation/mull-out/mull-tst_filehelper-added.yml"
name="an added first-party file gets its own includePaths pass with no gitDiffRef, merged into the aggregate"
if [[ "$rc" == "1" ]] \
   && grep -q 'src/FileHelper.cpp:1 \[cxx_eq_to_ne\]' <<<"$out" \
   && grep -q 'src/NewHelper.cpp:1 \[cxx_eq_to_ne\]' <<<"$out" \
   && [[ -f "$added_cfg" ]] \
   && grep -q 'includePaths' "$added_cfg" \
   && grep -q 'NewHelper' "$added_cfg" \
   && ! grep -q 'gitDiffRef' "$added_cfg"; then
    printf '  %sok%s   %s\n' "$GREEN" "$RESET" "$name"
    PASS=$((PASS + 1))
else
    printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$name"
    printf '        added_cfg=%s exists=%s\n' "$added_cfg" "$( [[ -f "$added_cfg" ]] && echo yes || echo no )"
    [[ -f "$added_cfg" ]] && sed 's/^/        cfg| /' "$added_cfg"
    sed 's/^/        | /' <<<"$out" | tail -25
    FAIL=$((FAIL + 1))
fi

# 21. The other half of #20: a diff range that only EDITS an existing file,
#     adding nothing new, must run Mull once -- the added-files pass is
#     additive on top of the existing diff-only behaviour, not an
#     unconditional second invocation every diff-only run now pays for.
root="$(make_root)"
gitc21() { git -C "$root" -c user.email=t@t -c user.name=t "$@"; }
mkdir -p "$root/src"
printf 'int f(){return 0;}\n' > "$root/src/FileHelper.cpp"
gitc21 add src/FileHelper.cpp; gitc21 commit -q -m base
gitc21 update-ref refs/remotes/origin/main HEAD
printf 'int f(){return 1;}\n' > "$root/src/FileHelper.cpp"
gitc21 add src/FileHelper.cpp; gitc21 commit -q -m edits-filehelper
body="$(report_json "$root" "src/FileHelper.cpp:1:cxx_eq_to_ne")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 \
        STUB_REPORT_tst_filehelper="$body" \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
added_dir="$root/build/impl-mutation/mull-out/tst_filehelper_added"
name="a diff with no added files runs Mull once -- no added-files pass is attempted"
if [[ "$rc" == "1" ]] && [[ ! -d "$added_dir" ]] && ! grep -qi 'added files' <<<"$out"; then
    printf '  %sok%s   %s\n' "$GREEN" "$RESET" "$name"
    PASS=$((PASS + 1))
else
    printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$name"
    printf '        added_dir=%s exists=%s\n' "$added_dir" "$( [[ -d "$added_dir" ]] && echo yes || echo no )"
    sed 's/^/        | /' <<<"$out" | tail -25
    FAIL=$((FAIL + 1))
fi

# 22. --no-renames: git's own similarity heuristic auto-detects renames (no
#     -M flag or diff.renames config needed -- confirmed on this box's git)
#     and reports the result as `R`, not `A`.  Under that default,
#     --diff-filter=A shows NOTHING for a renamed-and-edited file, which is
#     exactly the "new path Mull's own diff filter can't see" case the
#     added-files pass exists to catch.  --no-renames forces git to report it
#     as a plain add instead, regardless of what diff.renames is set to.
root="$(make_root)"
gitc22() { git -C "$root" -c user.email=t@t -c user.name=t "$@"; }
mkdir -p "$root/src"
printf 'int f(){return 0;}\n' > "$root/src/FileHelper.cpp"
# Large body so a one-line tail edit still reads as a similarity-based rename
# (>50%) rather than a delete+add -- a short file wouldn't trigger it.
python3 -c "print('\n'.join(f'int line_{i}(){{return {i};}}' for i in range(60)))" \
    > "$root/src/BigHelper.cpp"
gitc22 add src/FileHelper.cpp src/BigHelper.cpp; gitc22 commit -q -m base
gitc22 update-ref refs/remotes/origin/main HEAD
gitc22 mv src/BigHelper.cpp src/RenamedHelper.cpp
sed -i '1s/.*/int line_0(){return 999;}/' "$root/src/RenamedHelper.cpp"
printf 'int f(){return 1;}\n' > "$root/src/FileHelper.cpp"
gitc22 add -A; gitc22 commit -q -m edits-filehelper-renames-bighelper
gitc22 diff --name-status origin/main -- . | grep -q '^R' \
    || { echo "  [setup] git did not detect the rename in this environment -- skipping"; }
primary_body="$(report_json "$root" "src/FileHelper.cpp:1:cxx_eq_to_ne")"
added_body="$(report_json "$root" "src/RenamedHelper.cpp:1:cxx_eq_to_ne")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 \
        STUB_REPORT_tst_filehelper="$primary_body" \
        STUB_REPORT_tst_filehelper_added="$added_body" \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
added_cfg="$root/build/impl-mutation/mull-out/mull-tst_filehelper-added.yml"
name="a renamed-and-edited first-party file is still measured as added (--no-renames)"
if [[ "$rc" == "1" ]] \
   && [[ -f "$added_cfg" ]] \
   && grep -q 'RenamedHelper' "$added_cfg"; then
    printf '  %sok%s   %s\n' "$GREEN" "$RESET" "$name"
    PASS=$((PASS + 1))
else
    printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$name"
    printf '        added_cfg=%s exists=%s\n' "$added_cfg" "$( [[ -f "$added_cfg" ]] && echo yes || echo no )"
    [[ -f "$added_cfg" ]] && sed 's/^/        cfg| /' "$added_cfg"
    sed 's/^/        | /' <<<"$out" | tail -25
    FAIL=$((FAIL + 1))
fi

# 23. The added-files pass must be scoped to targets that actually compile the
#     added file, not run once per target that merely shares the diff with an
#     edited sibling source.  src/FileHelper.cpp (real tests/CMakeLists.txt
#     mapping) feeds THREE binaries: tst_filehelper, tst_playlist_manager,
#     tst_thumbnail_grabber.  src/backend_mpv/ThumbnailGrabber.cpp feeds only
#     two of those three (not tst_playlist_manager).  Editing the former and
#     adding the latter in the same diff must scope the added-files pass to
#     exactly the two that compile it -- before this fix, mull_added_files_
#     config_for() computed the added set once and handed the identical
#     includePaths to every selected target regardless of whether that target
#     ever compiled the file, so tst_playlist_manager got a wasted pass too.
root="$(make_root)"
printf '#!/bin/sh\nexit 0\n' > "$root/build/impl-mutation/tst_playlist_manager"
printf '#!/bin/sh\nexit 0\n' > "$root/build/impl-mutation/tst_thumbnail_grabber"
chmod +x "$root/build/impl-mutation/tst_playlist_manager" "$root/build/impl-mutation/tst_thumbnail_grabber"
gitc23() { git -C "$root" -c user.email=t@t -c user.name=t "$@"; }
mkdir -p "$root/src/backend_mpv"
printf 'int f(){return 0;}\n' > "$root/src/FileHelper.cpp"
gitc23 add src/FileHelper.cpp; gitc23 commit -q -m base
gitc23 update-ref refs/remotes/origin/main HEAD
printf 'int f(){return 1;}\n' > "$root/src/FileHelper.cpp"
printf 'bool eq(int a,int b){return a==b;}\n' > "$root/src/backend_mpv/ThumbnailGrabber.cpp"
gitc23 add src/FileHelper.cpp src/backend_mpv/ThumbnailGrabber.cpp
gitc23 commit -q -m edits-filehelper-adds-thumbnailgrabber
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 STUB_REPORT=nomutants \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
cfg_filehelper="$root/build/impl-mutation/mull-out/mull-tst_filehelper-added.yml"
cfg_thumbnail="$root/build/impl-mutation/mull-out/mull-tst_thumbnail_grabber-added.yml"
cfg_playlist="$root/build/impl-mutation/mull-out/mull-tst_playlist_manager-added.yml"
name="the added-files pass runs only for targets that compile the added file, not every target sharing the diff"
if [[ -f "$cfg_filehelper" ]] && [[ -f "$cfg_thumbnail" ]] && [[ ! -f "$cfg_playlist" ]]; then
    printf '  %sok%s   %s\n' "$GREEN" "$RESET" "$name"
    PASS=$((PASS + 1))
else
    printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$name"
    printf '        cfg_filehelper exists=%s cfg_thumbnail exists=%s cfg_playlist exists=%s (want: yes yes no)\n' \
        "$( [[ -f "$cfg_filehelper" ]] && echo yes || echo no )" \
        "$( [[ -f "$cfg_thumbnail" ]] && echo yes || echo no )" \
        "$( [[ -f "$cfg_playlist" ]] && echo yes || echo no )"
    sed 's/^/        | /' <<<"$out" | tail -25
    FAIL=$((FAIL + 1))
fi

# 24. A compiled source path containing a space (ninja quotes such an
#     argument rather than leaving it bare) must still be recognised as a
#     first-party TU with no -fpass-plugin -- a parser that just splits the
#     line on whitespace after finding `-c` (the original one did, via `grep
#     -oE '-c [^ ]+\.cpp' | awk '{print $2}'`) truncates at the embedded
#     space and never matches the real, quoted path at all, so a TU like this
#     would silently pass the drift check uninstrumented.
root="$(make_root)"
prep_ninja_drift_root "$root" "build/impl-mutation"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 WEK_IN_CI=1 MULL_WORKERS=1 \
        MULL_NINJA_BIN="$root/stubbin/ninja" STUB_REPORT=nomutants \
        STUB_NINJA_COMMANDS=$'/usr/bin/llvm-ar qc src/Utils/libwpUtils.a src/Utils/CMakeFiles/wpUtils.dir/Logging.cpp.o && /usr/bin/llvm-ranlib src/Utils/libwpUtils.a\nclang++ -Isomewhere -c "/var/home/bazzite/build/wallpaper-engine-kde-plugin/src/backend_scene/src/Utils/Fps Counter.cpp" -o "CMakeFiles/wpUtils.dir/Fps Counter.cpp.o"' \
        "$GATE" --target tst_filehelper --strict 2>&1 )"; rc=$?
check "a compiled path containing a space is still recognised as uninstrumented" \
      "" "$rc" 1 "$out" "never instrumented"

# 25. A runaway mutant (a corrupted size or loop bound) must hit its OWN
#     memory cap instead of taking the whole sweep scope down with it -- the
#     failure mode mutation-sweep.sh exists to survive.  The cap is a
#     ulimit -v set on the runner's own process, inherited by every mutant it
#     forks, so an explicit MULL_MUTANT_AS_MB has to reach the runner exactly.
root="$(make_root)"
body="$(report_json "$root" "src/FileHelper.cpp:10:cxx_gt_to_ge")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 STUB_REPORT="$body" MULL_WORKERS=1 \
        MULL_MUTANT_AS_MB=2048 "$GATE" --target tst_filehelper --strict 2>&1 )"; rc=$?
observed="$(cat "$root/build/impl-mutation/mull-out/tst_filehelper/observed-ulimit.txt" 2>/dev/null)"
check "an explicit MULL_MUTANT_AS_MB reaches the runner as ulimit -v (KB)" \
      "" "$observed" "2097152" "$out"

# 26. Leaving the cap unset must not mean uncapped -- it falls back to the
#     documented default, measured against a clean instrumented
#     backend_scene_tests run (see mutation.sh).
root="$(make_root)"
body="$(report_json "$root" "src/FileHelper.cpp:10:cxx_gt_to_ge")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 STUB_REPORT="$body" MULL_WORKERS=1 \
        "$GATE" --target tst_filehelper --strict 2>&1 )"; rc=$?
observed="$(cat "$root/build/impl-mutation/mull-out/tst_filehelper/observed-ulimit.txt" 2>/dev/null)"
check "MULL_MUTANT_AS_MB unset applies the default cap, not no cap" \
      "" "$observed" "4194304" "$out"

# 27. A cap set below the measured healthy footprint would kill every clean
#     mutant, not just runaway ones -- the driver has to say so rather than
#     let that read as a wall of "survived" false negatives.
root="$(make_root)"
body="$(report_json "$root" "src/FileHelper.cpp:10:cxx_gt_to_ge")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 STUB_REPORT="$body" MULL_WORKERS=1 \
        MULL_MUTANT_AS_MB=64 "$GATE" --target tst_filehelper --strict 2>&1 )"; rc=$?
check "a cap below the measured healthy footprint is flagged" \
      "" "$rc" 1 "$out" "below the measured healthy footprint"

# 28. jq's --argjson hands its value to jq as a single argv string, and Linux
#     caps any one argv/envp string at MAX_ARG_STRLEN (128 KiB) regardless of
#     the overall ARG_MAX.  A full sweep's survivor set -- thousands of
#     mutants, each carrying file/line/mutator/line_text -- blows past that on
#     its own, so the compare step must die with "Argument list too long"
#     before this fix, and complete without it.  The body rides in via
#     STUB_REPORT_FILE (a path, not the payload itself) because passing the
#     payload as an env var would trip the identical limit on the stub's own
#     exec, one layer earlier than the bug this pins.
root="$(make_root)"
specs=(); for i in $(seq 1 3500); do specs+=("src/FileHelper.cpp:$i:cxx_gt_to_ge"); done
body="$(report_json "$root" "${specs[@]}")"
bodyfile="$root/stub-report-body.json"
printf '%s' "$body" > "$bodyfile"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 STUB_REPORT_FILE="$bodyfile" MULL_WORKERS=1 \
        "$GATE" --target tst_filehelper --strict 2>&1 )"; rc=$?
name="a survivor set past jq's 128 KiB argv limit still completes the compare instead of dying with E2BIG"
if [[ "$rc" == "1" ]] && grep -q "new surviving mutant" <<<"$out" \
   && ! grep -qi "argument list too long" <<<"$out"; then
    printf '  %sok%s   %s\n' "$GREEN" "$RESET" "$name"
    PASS=$((PASS + 1))
else
    printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$name"
    printf '        rc=%s\n' "$rc"
    sed 's/^/        | /' <<<"$out" | tail -20
    FAIL=$((FAIL + 1))
fi

# 29. --refresh-baseline hits the identical limit on its own --argjson cur --
#     a scope-safe refresh after a full sweep is exactly when the survivor
#     count is largest, so fixing only the compare step in #28 would still
#     leave a refresh dying right afterward.
root="$(make_root)"
specs=(); for i in $(seq 1 3500); do specs+=("src/FileHelper.cpp:$i:cxx_gt_to_ge"); done
body="$(report_json "$root" "${specs[@]}")"
bodyfile="$root/stub-report-body.json"
printf '%s' "$body" > "$bodyfile"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 STUB_REPORT_FILE="$bodyfile" MULL_WORKERS=1 \
        "$GATE" --target tst_filehelper --refresh-baseline 2>&1 )"; rc=$?
after_count="$(jq '.survivors | length' "$root/tests/.mull-baseline.json" 2>/dev/null)"
name="--refresh-baseline with the same oversized survivor set writes the baseline instead of dying with E2BIG"
if [[ "$rc" == "0" ]] && [[ "$after_count" == "3500" ]] && ! grep -qi "argument list too long" <<<"$out"; then
    printf '  %sok%s   %s\n' "$GREEN" "$RESET" "$name"
    PASS=$((PASS + 1))
else
    printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$name"
    printf '        rc=%s after_count=%s\n' "$rc" "$after_count"
    sed 's/^/        | /' <<<"$out" | tail -20
    FAIL=$((FAIL + 1))
fi

# 30-34. A diff-only run's cost scales with the lines changed since origin/main,
#     not with the push: 50 unpushed commits turned the per-push gate into two
#     20-minute Mull passes.  Past MULL_DIFF_MAX_LINES the gate must say so and
#     exit 79 -- a code preflight reports as a warning even under
#     MUTATION_FATAL=1, unlike 78 -- before building or launching the runner.
# make_cap_root <n-lines-added-to-FileHelper.cpp> [<n-lines-in-added-file>]:
# a root with origin/main at a one-line FileHelper.cpp and one commit on top.
make_cap_root() {
    local root n_edit="$1" n_new="${2:-0}"
    root="$(make_root)"
    mkdir -p "$root/src"
    printf 'int f(){return 0;}\n' > "$root/src/FileHelper.cpp"
    git -C "$root" -c user.email=t@t -c user.name=t add src/FileHelper.cpp
    git -C "$root" -c user.email=t@t -c user.name=t commit -q -m base
    git -C "$root" update-ref refs/remotes/origin/main HEAD
    python3 -c "print('\n'.join(f'int line_{i}(){{return {i};}}' for i in range($n_edit)))" \
        > "$root/src/FileHelper.cpp"
    if [[ "$n_new" -gt 0 ]]; then
        python3 -c "print('\n'.join(f'int added_{i}(){{return {i};}}' for i in range($n_new)))" \
            > "$root/src/NewHelper.cpp"
        git -C "$root" add src/NewHelper.cpp
    fi
    git -C "$root" add src/FileHelper.cpp
    git -C "$root" -c user.email=t@t -c user.name=t commit -q -m edits
    printf '%s' "$root"
}
cap_body() { report_json "$1" "src/FileHelper.cpp:1:cxx_eq_to_ne"; }

root="$(make_cap_root 30)"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 MULL_DIFF_MAX_LINES=10 \
        STUB_REPORT_tst_filehelper="$(cap_body "$root")" "$GATE" --diff-only --strict 2>&1 )"; rc=$?
launched="$( [[ -f "$root/build/impl-mutation/mull-out/tst_filehelper/observed-ulimit.txt" ]] && echo yes || echo no )"
check "a diff past MULL_DIFF_MAX_LINES exits 79 and says it is past the cap" "" "$rc" 79 "$out" "past the cap"
check "a diff past the cap never launches the runner" "" "$launched" no ""

root="$(make_cap_root 30)"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 MULL_DIFF_MAX_LINES=100 \
        STUB_REPORT_tst_filehelper="$(cap_body "$root")" "$GATE" --diff-only --strict 2>&1 )"; rc=$?
launched="$( [[ -f "$root/build/impl-mutation/mull-out/tst_filehelper/observed-ulimit.txt" ]] && echo yes || echo no )"
check "a diff under the cap still runs Mull and reports its survivors" "" "$rc" 1 "$out" "new surviving mutant"
check "a diff under the cap launches the runner" "" "$launched" yes ""

# One edited line plus a 30-line new file: only the added-files pass is large,
# so a cap that sized the gitDiffRef pass alone would let it through.
root="$(make_cap_root 1 30)"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 MULL_DIFF_MAX_LINES=10 \
        STUB_REPORT_tst_filehelper="$(cap_body "$root")" "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "lines in a newly added file count toward the cap" "" "$rc" 79 "$out" "past the cap"

# Test sources are excluded from mutation (tests/mull.yml), so a push that
# carries a lot of new test code must not trip the cap on lines Mull never
# touches.
root="$(make_cap_root 1)"
mkdir -p "$root/tests"
python3 -c "print('\n'.join(f'void t_{i}(){{}}' for i in range(60)))" > "$root/tests/tst_filehelper.cpp"
git -C "$root" add tests/tst_filehelper.cpp
git -C "$root" -c user.email=t@t -c user.name=t commit -q -m tests
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 MULL_DIFF_MAX_LINES=10 \
        STUB_REPORT_tst_filehelper="$(cap_body "$root")" "$GATE" --diff-only --strict 2>&1 )"; rc=$?
launched="$( [[ -f "$root/build/impl-mutation/mull-out/tst_filehelper/observed-ulimit.txt" ]] && echo yes || echo no )"
check "test-source lines do not count toward the cap" "" "$rc" 1 "$out" "new surviving mutant"
check "a diff whose bulk is test code still launches the runner" "" "$launched" yes ""

root="$(make_cap_root 30)"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 MULL_DIFF_MAX_LINES=0 \
        STUB_REPORT_tst_filehelper="$(cap_body "$root")" "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "MULL_DIFF_MAX_LINES=0 lifts the cap" "" "$rc" 1 "$out" "new surviving mutant"

# The submodule is its own repo with its own origin/main, so its diff is sized
# against that ref, not the parent's.
root="$(make_root)"
gitp() { git -C "$root" -c user.email=t@t -c user.name=t "$@"; }
gits() { git -C "$root/src/backend_scene" -c user.email=t@t -c user.name=t "$@"; }
gits init -q
mkdir -p "$root/src/backend_scene/src"
printf 'int g(){return 0;}\n' > "$root/src/backend_scene/src/Big.cpp"
gits add -A; gits commit -q -m base
gits update-ref refs/remotes/origin/main HEAD
gitp add src/backend_scene 2>/dev/null; gitp commit -q -m base-gitlink
gitp update-ref refs/remotes/origin/main HEAD
python3 -c "print('\n'.join(f'int line_{i}(){{return {i};}}' for i in range(30)))" \
    > "$root/src/backend_scene/src/Big.cpp"
gits add -A; gits commit -q -m edits
gitp add src/backend_scene 2>/dev/null; gitp commit -q -m bump-gitlink
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 MULL_DIFF_MAX_LINES=10 \
        STUB_REPORT_backend_scene_tests="$(report_json "$root" "src/backend_scene/src/Big.cpp:1:cxx_eq_to_ne")" \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
launched="$( [[ -f "$root/build/impl-mutation/mull-out/backend_scene_tests/observed-ulimit.txt" ]] && echo yes || echo no )"
check "the submodule's own diff is sized against its own origin/main" "" "$rc" 79 "$out" "past the cap"
check "a capped submodule target never launches the runner" "" "$launched" no ""

# 35-37. MULL_DIFF_BASE moves the diff base off origin/main.  With commits
#     piling up locally, MULL_DIFF_BASE=HEAD measures only the uncommitted
#     change; the committed history past the cap must not count.
root="$(make_cap_root 30)"
printf 'int line_0(){return 7;}\n' >> "$root/src/FileHelper.cpp"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 MULL_DIFF_MAX_LINES=10 MULL_DIFF_BASE=HEAD \
        STUB_REPORT_tst_filehelper="$(cap_body "$root")" "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "MULL_DIFF_BASE=HEAD sizes only the uncommitted change" "" "$rc" 1 "$out" "new surviving mutant"
head_sha="$(git -C "$root" rev-parse HEAD)"
cfg_ref="$(grep -h '^gitDiffRef:' "$root"/build/impl-mutation/mull-out/mull-tst_filehelper*.yml 2>/dev/null | head -1)"
check "MULL_DIFF_BASE is the ref Mull's own diff filter gets" "" "$( [[ "$cfg_ref" == "gitDiffRef: $head_sha" ]] && echo 0 || echo 1 )" 0 "$cfg_ref"

# Target selection reads the same range: a change that is already committed is
# out of scope for MULL_DIFF_BASE=HEAD, so nothing is selected.
root="$(make_cap_root 1)"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 MULL_DIFF_BASE=HEAD \
        STUB_REPORT_tst_filehelper="$(cap_body "$root")" "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "MULL_DIFF_BASE=HEAD selects no target for an already-committed change" "" "$rc" 0 "$out" "no changed sources mapped"

root="$(make_cap_root 1)"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 MULL_DIFF_BASE=no-such-ref \
        STUB_REPORT_tst_filehelper="$(cap_body "$root")" "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "an unresolvable MULL_DIFF_BASE exits 2, a usage error" "" "$rc" 2 "$out" "MULL_DIFF_BASE"

# A binary can build, run and measure cleanly while holding no first-party
#     mutants at all: Mull embeds the mutants at compile time, and code that
#     compares through Qt's overloaded operators (calls, not built-in ops) gives
#     it nothing to embed.  Mull then says "No mutants found", which the gate
#     reports as a clean pass -- unmeasured and clean read the same.  The gate
#     reads the binary's own .mull_mutants section to tell them apart.  Warn
#     only: some glue classes legitimately have nothing mutable.
unset MULL_DIFF_BASE
if command -v objcopy >/dev/null 2>&1; then
    # make_mutant_bin <path> <record...>: a copy of a real ELF carrying a
    # .mull_mutants section of NUL-separated mutator:path:l:c:el:ec:replacement
    # records, the layout Mull's frontend writes.
    make_mutant_bin() {
        local bin="$1" recs; shift
        recs="$(mktemp -p "$(dirname "$bin")" recs-XXXXXX)"
        printf '%s\0' "$@" > "$recs"
        cp /bin/true "$bin" && chmod u+w "$bin"
        objcopy --add-section .mull_mutants="$recs" \
                --set-section-flags .mull_mutants=readonly,data "$bin"
        rm -f "$recs"
    }
    glue_records() {  # records Mull embeds for a binary with no first-party mutants
        local root="$1"
        printf '%s\n' \
            "cxx_eq_to_ne:$root/build/impl-mutation/tst_filehelper_autogen/ABC/moc_X.cpp:137:12:137:14:!=" \
            "cxx_ge_to_gt:$root/tests/tst_filehelper.cpp:514:17:0:0:>"
    }
    src_record() { printf '%s\n' "cxx_eq_to_ne:$1/src/Foo.cpp:21:15:21:17:!="; }

    root="$(make_root)"
    mapfile -t recs < <(glue_records "$root")
    make_mutant_bin "$root/build/impl-mutation/tst_filehelper" "${recs[@]}"
    out="$(run_gate "$root" nomutants --target tst_filehelper --strict)"; rc=$?
    check "a binary with only autogen and test mutants is flagged UNMEASURED" \
          "" "$rc" 0 "$out" "UNMEASURED: tst_filehelper"
    check "a full-mode run with no mutants does not say 'for this diff'" \
          "" "$( grep -qi 'for this diff' <<<"$out" && echo 1 || echo 0 )" 0 "$out"
    check "the unmeasured target is recorded in unmeasured.txt" \
          "" "$( grep -qxF tst_filehelper "$root/build/impl-mutation/mull-out/unmeasured.txt" 2>/dev/null && echo 0 || echo 1 )" 0 ""
    # The probe's cleanup trap runs when its $( ) subshell exits, after the
    # function's locals are gone; under set -u a trap that names them errors out.
    check "the mutant-count probe's cleanup trap leaves no shell error" \
          "" "$( grep -q 'unbound variable' <<<"$out" && echo 1 || echo 0 )" 0 "$out"
    check "the mutant-count probe leaves no dump files behind" \
          "" "$( compgen -G "$root/build/impl-mutation/mull-out/mutants-*" >/dev/null && echo 1 || echo 0 )" 0 ""

    root="$(make_root)"
    mapfile -t recs < <(glue_records "$root"; src_record "$root")
    make_mutant_bin "$root/build/impl-mutation/tst_filehelper" "${recs[@]}"
    out="$(run_gate "$root" nomutants --target tst_filehelper --strict)"; rc=$?
    check "a binary with a first-party mutant is not flagged" \
          "" "$rc" 0 "$out" "no mutants in scope"
    check "no UNMEASURED marker for a binary that has first-party mutants" \
          "" "$( grep -q 'UNMEASURED' <<<"$out" && echo 1 || echo 0 )" 0 "$out"
    check "no unmeasured.txt entry for it either" \
          "" "$( grep -qxF tst_filehelper "$root/build/impl-mutation/mull-out/unmeasured.txt" 2>/dev/null && echo 1 || echo 0 )" 0 ""

    # Vendored and test records live outside the repo-owned tree and are what
    # excludePaths removes; they must not make a binary look measured.
    root="$(make_root)"
    mapfile -t recs < <(glue_records "$root"
        printf '%s\n' "cxx_add_to_sub:$root/src/backend_scene/third_party/kissfft/k.c:5:5:5:6:-")
    make_mutant_bin "$root/build/impl-mutation/tst_filehelper" "${recs[@]}"
    out="$(run_gate "$root" nomutants --target tst_filehelper --strict)"; rc=$?
    check "a mutant in an excluded path does not count as first-party" \
          "" "$rc" 0 "$out" "UNMEASURED: tst_filehelper"

    # A diff-scoped run keeps the diff wording, and a binary with first-party
    # mutants stays a plain pass there.
    root="$(make_cap_root 1)"
    mapfile -t recs < <(glue_records "$root"; src_record "$root")
    make_mutant_bin "$root/build/impl-mutation/tst_filehelper" "${recs[@]}"
    out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 STUB_REPORT=nomutants \
            "$GATE" --diff-only --strict 2>&1 )"; rc=$?
    check "a diff-only run with nothing mutable keeps the 'for this diff' wording" \
          "" "$rc" 0 "$out" "for this diff"
    check "a diff-only run on a binary with first-party mutants is not flagged" \
          "" "$( grep -q 'UNMEASURED' <<<"$out" && echo 1 || echo 0 )" 0 "$out"
else
    printf '  skip  UNMEASURED cases: objcopy not installed\n'
fi

# A stand-in with no .mull_mutants section (or not an ELF at all) is "unknown",
# never UNMEASURED.
root="$(make_root)"
out="$(run_gate "$root" nomutants --target tst_filehelper --strict)"; rc=$?
check "a binary whose mutant section cannot be read is not flagged" \
      "" "$( grep -q 'UNMEASURED' <<<"$out" && echo 1 || echo 0 )" 0 "$out"
check "...and the run still passes" "" "$rc" 0 "$out" "no mutants"

# The sweep counts a parent target as reported when it left a non-empty
# survivors.json, which an unmeasured target's "[]" satisfies; it must read
# unmeasured.txt and say so separately.
check "the sweep reports unmeasured parent targets separately" \
      "" "$( grep -q 'unmeasured.txt' "$REAL_ROOT/tools/scripts/mutation-sweep.sh" && grep -q 'unmeasured by construction' "$REAL_ROOT/tools/scripts/mutation-sweep.sh" && echo 0 || echo 1 )" 0 ""

# scenescript_tests is the only binary that builds the submodule's qml_helper/
# sources (glExtra.cpp, SceneBackend.cpp), so it is a mutation target of its
# own.  Its GL tests need a real GPU and run only with WEK_GPU_TESTS=1, which
# the gate sets for it; it also needs headless Qt and no live display.
check "scenescript_tests is a mutation target" \
      "" "$( cd "$(make_root)" && MUTATION_SKIP_BUILD=1 "$GATE" --list-targets 2>/dev/null | grep -qx scenescript_tests && echo 0 || echo 1 )" 0 ""

make_qml_helper_root() {  # a parent + submodule pair whose submodule change sits in qml_helper/
    local root; root="$(make_root)"
    git -C "$root/src/backend_scene" init -q
    mkdir -p "$root/src/backend_scene/qml_helper"
    printf 'int g(){return 0;}\n' > "$root/src/backend_scene/qml_helper/glExtra.cpp"
    git -C "$root/src/backend_scene" add -A
    git -C "$root/src/backend_scene" -c user.email=t@t -c user.name=t commit -q -m base
    git -C "$root/src/backend_scene" update-ref refs/remotes/origin/main HEAD
    git -C "$root" add src/backend_scene 2>/dev/null
    git -C "$root" -c user.email=t@t -c user.name=t commit -q -m base-gitlink
    git -C "$root" update-ref refs/remotes/origin/main HEAD
    printf 'int g(){return 1 == 2;}\n' > "$root/src/backend_scene/qml_helper/glExtra.cpp"
    git -C "$root/src/backend_scene" add -A
    git -C "$root/src/backend_scene" -c user.email=t@t -c user.name=t commit -q -m edit
    git -C "$root" add src/backend_scene 2>/dev/null
    git -C "$root" -c user.email=t@t -c user.name=t commit -q -m bump
    printf '%s' "$root"
}
root="$(make_qml_helper_root)"
out="$( cd "$root" && env -u DISPLAY -u WAYLAND_DISPLAY DISPLAY=:9 WAYLAND_DISPLAY=wayland-9 \
        MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 STUB_REPORT=nomutants \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
ss_dir="$root/build/impl-mutation/mull-out/scenescript_tests"
check "a qml_helper change in the submodule mutates scenescript_tests" \
      "" "$( [[ -f "$ss_dir/observed-ulimit.txt" ]] && echo 0 || echo 1 )" 0 "$out"
ss_env="$(cat "$ss_dir/observed-env.txt" 2>/dev/null)"
check "scenescript_tests runs with its GPU tests opted in" \
      "" "$( grep -qx 'WEK_GPU_TESTS=1' <<<"$ss_env" && echo 0 || echo 1 )" 0 "$ss_env"
check "scenescript_tests runs headless, without the live display" \
      "" "$( grep -qx 'QT_QPA_PLATFORM=offscreen' <<<"$ss_env" \
             && grep -qx 'DISPLAY=<unset>' <<<"$ss_env" \
             && grep -qx 'WAYLAND_DISPLAY=<unset>' <<<"$ss_env" && echo 0 || echo 1 )" 0 "$ss_env"
bs_env="$(cat "$root/build/impl-mutation/mull-out/backend_scene_tests/observed-env.txt" 2>/dev/null)"
check "backend_scene_tests is not given the GPU opt-in" \
      "" "$( grep -qx 'WEK_GPU_TESTS=1' <<<"$bs_env" && echo 1 || echo 0 )" 0 "$bs_env"

# The instrumented binaries link libraries that exist only in the box (libmpv):
# run on the host, the test binary died before main and Mull's warm-up "failed"
# in 0 ms with no output, so the gate measured nothing.  From the host the
# runner, and every test it launches, has to run in the box, with the
# per-mutant cap and the test environment applied there.
if [[ -f /run/.containerenv ]]; then
    echo "  skip the runner-in-the-box case: already inside a container"
else
    root="$(make_qml_helper_root)"
    fakebin="$(mktemp -d)"; TMPS+=("$fakebin")
    cat > "$fakebin/distrobox" <<'FAKE'
#!/usr/bin/env bash
# Records the call, then runs whatever follows `--`.
echo "$*" >> "$FAKE_DBOX_LOG"
while [[ $# -gt 0 && "$1" != "--" ]]; do shift; done
shift
exec "$@"
FAKE
    chmod +x "$fakebin/distrobox"
    out="$( cd "$root" && env -u WEK_IN_CI -u CI PATH="$fakebin:$PATH" FAKE_DBOX_LOG="$fakebin/log" \
            MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 STUB_REPORT=nomutants \
            "$GATE" --diff-only --strict 2>&1 )"; rc=$?
    check "from the host, the runner runs in the box" \
          "" "$( grep -q 'enter fedora --.*mull-runner' "$fakebin/log" 2>/dev/null && echo 0 || echo 1 )" 0 \
          "$out"$'\n'"$(cat "$fakebin/log" 2>/dev/null)"
    observed="$(cat "$root/build/impl-mutation/mull-out/backend_scene_tests/observed-ulimit.txt" 2>/dev/null)"
    check "the per-mutant cap reaches the runner on the far side of distrobox" \
          "" "$observed" "4194304" "$out"
    ss_env="$(cat "$root/build/impl-mutation/mull-out/scenescript_tests/observed-env.txt" 2>/dev/null)"
    check "scenescript_tests still runs headless in the box" \
          "" "$( grep -qx 'QT_QPA_PLATFORM=offscreen' <<<"$ss_env" \
                 && grep -qx 'DISPLAY=<unset>' <<<"$ss_env" && echo 0 || echo 1 )" 0 "$ss_env"
fi

root="$(make_qml_helper_root)"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 STUB_REPORT=nomutants \
        STUB_REPORT_scenescript_tests="$(report_json "$root" "src/backend_scene/qml_helper/glExtra.cpp:1:cxx_eq_to_ne")" \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "a survivor scenescript_tests reports fails the gate like any other" \
      "" "$rc" 1 "$out" "qml_helper/glExtra.cpp"

# Mull's frontend embeds mutants at compile time, from the MULL_CONFIG it sees
# then; the runner can only narrow that set.  Before the submodule build was
# given src/backend_scene/mull.yml at compile time, no bitwise or logical
# mutant existed in backend_scene_tests whatever the file listed, and the gate
# could not tell.  mull_frontend_config_reached is how it tells now.
MULL_FRONTEND_LIB="$REAL_ROOT/tools/scripts/lib/mull_frontend.sh"
[[ -f "$MULL_FRONTEND_LIB" ]] && source "$MULL_FRONTEND_LIB"
fdir="$(mktemp -d)"; TMPS+=("$fdir")
printf 'junk\0cxx_and_to_or:/x/src/a.hpp:3:4:3:5\0more' > "$fdir/bitwise.bin"
printf 'junk\0cxx_remove_negation:/x/src/a.hpp:3:4:3:5\0' > "$fdir/logical.bin"
printf 'junk\0cxx_eq_to_ne:/x/src/a.hpp:3:4:3:5\0cxx_lt_to_le:/x/a:1:1:1:2\0' > "$fdir/default.bin"
frontend_rc() { mull_frontend_config_reached "$1" >/dev/null 2>&1; echo $?; }
check "a binary carrying a bitwise mutant shows the frontend read the config" \
      "" "$(frontend_rc "$fdir/bitwise.bin")" 0 ""
check "a binary carrying a logical mutant shows it too" \
      "" "$(frontend_rc "$fdir/logical.bin")" 0 ""
check "a binary with only default-family mutants means the config never reached it" \
      "" "$(frontend_rc "$fdir/default.bin")" 1 ""
check "a missing binary is not taken as proof" \
      "" "$(frontend_rc "$fdir/absent.bin")" 1 ""
check "the committed submodule mull.yml asks the frontend for the families the check looks for" \
      "" "$( grep -qE '^\s*-\s*cxx_bitwise\s*$' "$REAL_ROOT/src/backend_scene/mull.yml" \
             && grep -qE '^\s*-\s*cxx_logical\s*$' "$REAL_ROOT/src/backend_scene/mull.yml" \
             && grep -qE '^\s*-\s*cxx_default\s*$' "$REAL_ROOT/src/backend_scene/mull.yml" \
             && echo 0 || echo 1 )" 0 ""
check "the submodule's instrumented targets compile with that mull.yml as MULL_CONFIG" \
      "" "$( grep -q 'MULL_CONFIG=' "$REAL_ROOT/src/backend_scene/cmake/WekMullInstrument.cmake" \
             && grep -q 'COMPILER_LAUNCHER' "$REAL_ROOT/src/backend_scene/cmake/WekMullInstrument.cmake" \
             && echo 0 || echo 1 )" 0 ""
check "mutation.sh fails a submodule build whose frontend never saw the config" \
      "" "$( grep -q 'mull_frontend_config_reached' "$GATE" && echo 0 || echo 1 )" 0 ""

# Mull's releases trail Fedora's clang: there was no Mull for LLVM 23 when the
# box moved to it, so FetchMull failed and the leg measured nothing.  The
# instrumented trees build with the newest LLVM the pinned Mull ships, which
# Fedora installs side by side as clangNN/llvmNN.
ldir="$(mktemp -d)"; TMPS+=("$ldir")
mkdir -p "$ldir/with/llvm$MULL_LLVM_MAJOR/bin" "$ldir/without"
printf '#!/bin/sh\n' > "$ldir/with/llvm$MULL_LLVM_MAJOR/bin/clang++"
printf '#!/bin/sh\n' > "$ldir/with/llvm$MULL_LLVM_MAJOR/bin/clang"
chmod +x "$ldir/with/llvm$MULL_LLVM_MAJOR/bin/"*
got="$(mull_clang clang++ "$ldir/with")"
check "the instrumented build uses the clang of the LLVM Mull ships when it is installed" \
      "" "$( [[ "$got" == "$ldir/with/llvm$MULL_LLVM_MAJOR/bin/clang++" ]] && echo 0 || echo 1 )" 0 "$got"
got="$(mull_clang clang "$ldir/with")"
check "the C compiler comes from the same LLVM" \
      "" "$( [[ "$got" == "$ldir/with/llvm$MULL_LLVM_MAJOR/bin/clang" ]] && echo 0 || echo 1 )" 0 "$got"
got="$(mull_clang clang++ "$ldir/without")"
check "without it the default clang is used, and FetchMull says what is missing" \
      "" "$( [[ "$got" == "/usr/bin/clang++" ]] && echo 0 || echo 1 )" 0 "$got"

tree_rc() { mull_tree_needs_configure "$1" "$2" >/dev/null 2>&1; echo $?; }
mkdir -p "$ldir/fresh" "$ldir/same" "$ldir/other"
printf 'CMAKE_CXX_COMPILER:FILEPATH=/usr/lib64/llvm22/bin/clang++\n' > "$ldir/same/CMakeCache.txt"
printf 'CMAKE_CXX_COMPILER:FILEPATH=/usr/bin/clang++\n' > "$ldir/other/CMakeCache.txt"
check "a tree with no CMake cache is configured" \
      "" "$(tree_rc "$ldir/fresh" /usr/lib64/llvm22/bin/clang++)" 0 ""
check "a tree configured with the same compiler is reused" \
      "" "$(tree_rc "$ldir/same" /usr/lib64/llvm22/bin/clang++)" 1 ""
check "a tree configured with another compiler starts over" \
      "" "$(tree_rc "$ldir/other" /usr/lib64/llvm22/bin/clang++)" 0 ""
check "mutation.sh builds both trees with mull_clang" \
      "" "$( [[ "$(grep -c 'mull_clang clang++' "$GATE")" -ge 2 ]] && echo 0 || echo 1 )" 0 ""
check "preflight installs the clang and llvm of that LLVM into the box" \
      "" "$( grep -qF '"clang$MULL_LLVM_MAJOR" "llvm$MULL_LLVM_MAJOR"' "$REAL_ROOT/tools/scripts/preflight.sh" \
             && echo 0 || echo 1 )" 0 ""
check "a box without that clang counts as under-provisioned" \
      "" "$( grep -qF '[ -x /usr/lib64/llvm$MULL_LLVM_MAJOR/bin/clang++ ]' "$REAL_ROOT/tools/scripts/preflight.sh" \
             && echo 0 || echo 1 )" 0 ""

# Runner discovery must follow MULL_LLVM_MAJOR and prefer any fetched _mull
# binary (even outside usr/bin) over PATH decoys, never falling back to a
# hardcoded -21 suffix from an older LLVM.
root="$(make_root)"
rm -f "$root/build/impl-mutation/_mull/usr/bin/mull-runner-22"
nonfixed_rel="build/impl-mutation-sub/_mull/usr/local/bin/mull-runner-$MULL_LLVM_MAJOR"
write_stub "$root/$nonfixed_rel"
decoy_dir="$(mktemp -d)"; TMPS+=("$decoy_dir")
write_stub "$decoy_dir/mull-runner-$MULL_LLVM_MAJOR"
write_stub "$decoy_dir/mull-runner-21"
out="$( cd "$root" && PATH="$decoy_dir:$PATH" MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 STUB_REPORT=nomutants \
        "$GATE" --target tst_filehelper --strict 2>&1 )"; rc=$?
check "fetched _mull runner at a non-fixed path beats PATH decoys" \
      "" "$( grep -qF "runner: $nonfixed_rel" <<<"$out" && echo 0 || echo 1 )" 0 "$out"

root="$(make_root)"
rm -f "$root/build/impl-mutation/_mull/usr/bin/mull-runner-22"
decoy21_dir="$(mktemp -d)"; TMPS+=("$decoy21_dir")
write_stub "$decoy21_dir/mull-runner-21"
# Exclude linuxbrew from PATH so a real host mull-runner-22 cannot mask the test.
out="$( cd "$root" && PATH="$decoy21_dir:/usr/bin:/bin" MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 STUB_REPORT=nomutants \
        "$GATE" --target tst_filehelper --strict 2>&1 )"; rc=$?
check "PATH-only mull-runner-21 is never picked (exits 77)" \
      "" "$rc" 77 "$out"

check "mutation.sh header comment no longer claims host-PATH is preferred over _mull" \
      "" "$( grep -qE 'host-PATH .* preferred' "$GATE" && echo 1 || echo 0 )" 0 ""

# Partial measurement failure: ANY_REPORT used to be a single run-wide flag, so
# if one selected target (or its added-files pass, or a missing binary) failed
# to report while a sibling reported clean, mutation.sh exited 0 and preflight
# wrote a pass marker over unmeasured code.
root="$(make_qml_helper_root)"
clean_bs="$(report_json_status "$root" "src/backend_scene/src/X.cpp:1:cxx_eq_to_ne:Killed")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 \
        STUB_REPORT_backend_scene_tests="$clean_bs" \
        STUB_REPORT_scenescript_tests=none \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "one missing target report beside a clean sibling exits 78, not 0" \
      "" "$rc" 78 "$out" "scenescript_tests"
check "partial missing-report warning includes the MULL_TIMEOUT_MS hint" \
      "" "$( grep -q 'MULL_TIMEOUT_MS' <<<"$out" && ! grep -q 'no new surviving mutants vs baseline' <<<"$out" && echo 0 || echo 1 )" 0 "$out"

# Same defect on the added-files second pass: primary pass reports clean, but
# the _added pass dies before reporting.
root="$(make_root)"
gitc_added_miss() { git -C "$root" -c user.email=t@t -c user.name=t "$@"; }
mkdir -p "$root/src"
printf 'int f(){return 0;}\n' > "$root/src/FileHelper.cpp"
gitc_added_miss add src/FileHelper.cpp; gitc_added_miss commit -q -m base
gitc_added_miss update-ref refs/remotes/origin/main HEAD
printf 'int f(){return 1;}\n' > "$root/src/FileHelper.cpp"
printf 'bool eq(int a,int b){return a==b;}\n' > "$root/src/NewHelper.cpp"
gitc_added_miss add src/FileHelper.cpp src/NewHelper.cpp
gitc_added_miss commit -q -m edits-and-adds
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 \
        STUB_REPORT=nomutants \
        STUB_REPORT_tst_filehelper_added=none \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "a missing added-files pass report beside a clean primary pass exits 78" \
      "" "$rc" 78 "$out" "tst_filehelper (added files)"

# When a sibling target reports a genuine new survivor while another target
# failed to report, the survivor verdict (rc=1) must still surface rather than
# being hidden behind rc=78.
root="$(make_qml_helper_root)"
surv_bs="$(report_json "$root" "src/backend_scene/src/X.cpp:1:cxx_eq_to_ne")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 \
        STUB_REPORT_backend_scene_tests="$surv_bs" \
        STUB_REPORT_scenescript_tests=none \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "new survivors from a reporting target still exit 1 when a sibling misses its report" \
      "" "$rc" 1 "$out" "new surviving mutant"
check "survivor failure on a partial run still warns about the unmeasured sibling" \
      "" "$( grep -q 'scenescript_tests' <<<"$out" && echo 0 || echo 1 )" 0 "$out"

# A selected target whose binary is absent must also fail measurement (exit 78)
# rather than letting a clean sibling turn the run green.
root="$(make_qml_helper_root)"
rm -f "$root/build/impl-mutation-sub/src/Test/scenescript_tests"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 \
        STUB_REPORT_backend_scene_tests=nomutants \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "a missing binary for one selected target exits 78 beside a clean sibling" \
      "" "$rc" 78 "$out" "scenescript_tests"

# --refresh-baseline must refuse to overwrite the baseline from an incomplete run.
root="$(make_qml_helper_root)"
cat > "$root/tests/.mull-baseline.json" <<'EOF'
{"survivors":[{"file":"src/FileHelper.cpp","line":10,"mutator":"cxx_gt_to_ge"}]}
EOF
surv_bs="$(report_json "$root" "src/backend_scene/src/X.cpp:1:cxx_eq_to_ne")"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 \
        STUB_REPORT_backend_scene_tests="$surv_bs" \
        STUB_REPORT_scenescript_tests=none \
        "$GATE" --diff-only --refresh-baseline 2>&1 )"; rc=$?
after="$(cat "$root/tests/.mull-baseline.json")"
check "--refresh-baseline exits 78 and leaves the baseline untouched when a target misses its report" \
      "" "$rc" 78 "$out" "scenescript_tests"
check "baseline file was not modified by an incomplete refresh" \
      "" "$( grep -q 'FileHelper.cpp' <<<"$after" && ! grep -q 'src/backend_scene/src/X.cpp' <<<"$after" && echo 0 || echo 1 )" 0 "$after"

# IDE fallback path: a sibling that hits a fatal Mull error (or empty log) beside
# a clean IDE sibling must also exit 78 rather than 0.
root="$(make_qml_helper_root)"
cat > "$root/build/impl-mutation/_mull/usr/bin/mull-runner-22" <<'IDESTUB'
#!/usr/bin/env bash
for a in "$@"; do
    if [[ "$a" == "--help" ]]; then
        echo "  - IDE:  IDE reporter"
        exit 0
    fi
done
bin="${@: -1}"
tgt="$(basename "$bin")"
if [[ "$tgt" == "scenescript_tests" ]]; then
    echo "[error] Original test failed (treated as fatal errors)" >&2
    exit 1
fi
echo "[info] All mutations have been killed"
exit 0
IDESTUB
chmod +x "$root/build/impl-mutation/_mull/usr/bin/mull-runner-22"
out="$( cd "$root" && MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 \
        "$GATE" --diff-only --strict 2>&1 )"; rc=$?
check "IDE fallback exits 78 when one target fails fatally beside a clean sibling" \
      "" "$rc" 78 "$out" "scenescript_tests"

# Stale report reuse on --no-wipe: run_mull_pass used `find *.json | head -1`
# in a dir that also holds report.json, survivors.json and killed.json. A failed
# rerun into the same dir must not reuse an earlier report or leave stale
# survivors.json behind.
root="$(make_root)"
body1="$(report_json "$root" "src/FileHelper.cpp:10:cxx_gt_to_ge")"
out1="$(run_gate "$root" "$body1" --target tst_filehelper --no-wipe --strict)"; rc1=$?
out2="$(run_gate "$root" none --target tst_filehelper --no-wipe --strict)"; rc2=$?
surv2="$root/build/impl-mutation/mull-out/tst_filehelper/survivors.json"
check "--no-wipe rerun whose Mull run writes no report exits 78 instead of reusing the stale report" \
      "" "$rc2" 78 "$out2" "no Elements report"
check "--no-wipe failed rerun removes stale survivors.json instead of leaving the previous run's file" \
      "" "$( [[ ! -e "$surv2" ]] && echo 0 || echo 1 )" 0 "rc1=$rc1 rc2=$rc2 surv2_exists=$([[ -e "$surv2" ]] && echo yes || echo no)"

# Unrelated JSON in the target dir must not shadow report.json via `find | head -1`.
# When Mull writes no report.json, an unrelated *.json file in the same dir must
# not be picked up as the Elements report.
root="$(make_root)"
mkdir -p "$root/build/impl-mutation/mull-out/tst_filehelper"
printf '{"files":{"%s/src/Stale.cpp":{"mutants":[{"id":"s:1","mutatorName":"cxx_eq_to_ne","location":{"start":{"line":1}},"status":"Survived"}]}}}\n' "$root" \
    > "$root/build/impl-mutation/mull-out/tst_filehelper/000-stale.json"
out="$(run_gate "$root" none --target tst_filehelper --no-wipe --strict)"; rc=$?
check "run_mull_pass ignores unrelated *.json files instead of picking them via find | head -1" \
      "" "$rc" 78 "$out" "no Elements report"

# mutation-sweep.sh --restart must clear the entire $OUT_DIR (including orphan
# chunk dirs and old parent target dirs), not just $OUT_DIR/sweep.
root="$(make_root)"
mkdir -p "$root/build/impl-mutation/mull-out/sweep" \
         "$root/build/impl-mutation/mull-out/backend_scene_tests-chunk99" \
         "$root/build/impl-mutation/mull-out/tst_filehelper"
printf 'parent\n' > "$root/build/impl-mutation/mull-out/sweep/done.txt"
printf '[{"file":"src/Old.cpp","line":1,"mutator":"cxx_eq_to_ne"}]\n' \
    > "$root/build/impl-mutation/mull-out/backend_scene_tests-chunk99/survivors.json"
printf '[]\n' > "$root/build/impl-mutation/mull-out/tst_filehelper/survivors.json"
out="$( cd "$root" && WEK_SWEEP_SCOPED=1 "$REAL_ROOT/tools/scripts/mutation-sweep.sh" --restart 2>&1 )"; rc=$?
check "mutation-sweep.sh --restart exits 0" "" "$rc" 0 "$out"
check "mutation-sweep.sh --restart removes orphan chunk dirs and prior target reports under mull-out" \
      "" "$( [[ ! -d "$root/build/impl-mutation/mull-out/backend_scene_tests-chunk99" \
             && ! -d "$root/build/impl-mutation/mull-out/tst_filehelper" \
             && ! -d "$root/build/impl-mutation/mull-out/sweep" ]] && echo 0 || echo 1 )" 0 \
      "$(ls -la "$root/build/impl-mutation/mull-out" 2>&1 || true)"

# Missing or empty baseline on a non-refresh run must exit 78 (unmeasurable),
# never 0 — preflight maps rc 0 to "ok" and writes a pass marker even with
# MUTATION_FATAL=1.
root="$(make_root)"
: > "$root/tests/.mull-baseline.json"
body="$(report_json "$root" "src/FileHelper.cpp:10:cxx_gt_to_ge")"
out="$(run_gate "$root" "$body" --target tst_filehelper --strict)"; rc=$?
check "an empty baseline on a non-refresh run exits 78 with the --refresh-baseline hint" \
      "" "$rc" 78 "$out" "--refresh-baseline"

root="$(make_root)"
rm -f "$root/tests/.mull-baseline.json"
body="$(report_json "$root" "src/FileHelper.cpp:10:cxx_gt_to_ge")"
out="$(run_gate "$root" "$body" --target tst_filehelper --strict)"; rc=$?
check "a deleted baseline on a non-refresh run exits 78 with the --refresh-baseline hint" \
      "" "$rc" 78 "$out" "--refresh-baseline"

# --refresh-baseline must write via a sibling temp file and mv only on success:
# redirecting jq straight to $BASELINE truncates the file to 0 bytes before jq
# starts, so a failure or kill during jq destroys the baseline.
REAL_JQ="$(command -v jq)"
root="$(make_root)"
orig_baseline='{"survivors":[{"file":"src/FileHelper.cpp","line":10,"mutator":"cxx_gt_to_ge"}]}'
printf '%s\n' "$orig_baseline" > "$root/tests/.mull-baseline.json"
mkdir -p "$root/fakejq"
cat > "$root/fakejq/jq" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    if [[ "\$a" == *"_comment"* ]]; then
        echo "simulated jq failure during refresh" >&2
        exit 1
    fi
done
exec "$REAL_JQ" "\$@"
EOF
chmod +x "$root/fakejq/jq"
body="$(report_json "$root" "src/FileHelper.cpp:10:cxx_gt_to_ge")"
out="$( cd "$root" && PATH="$root/fakejq:$PATH" MUTATION_SKIP_BUILD=1 MULL_WORKERS=1 \
        STUB_REPORT="$body" "$GATE" --target tst_filehelper --refresh-baseline 2>&1 )"; rc=$?
after="$(cat "$root/tests/.mull-baseline.json")"
tmp_left="$(compgen -G "$root/tests/.mull-baseline.json.tmp*" >/dev/null && echo yes || echo no)"
check "a failed jq during --refresh-baseline exits non-zero" \
      "" "$( [[ "$rc" -ne 0 ]] && echo 0 || echo 1 )" 0 "rc=$rc $out"
check "a failed jq during --refresh-baseline leaves the existing baseline byte-identical" \
      "" "$( [[ "$after" == "$orig_baseline" ]] && echo 0 || echo 1 )" 0 "after='$after'"
check "a failed jq during --refresh-baseline leaves no stray .tmp file" \
      "" "$tmp_left" no "$(ls -la "$root/tests")"

# --migrate-baseline must also fail loudly if its rewriting jq fails, rather
# than falling through `jq > tmp && mv` to print "ok migrated" and leave .tmp.
root="$(make_root)"
mkdir -p "$root/src" "$root/fakejq"
printf 'if (x > 0) return 1;\n' > "$root/src/Foo.cpp"
orig_mig='{"survivors":[{"file":"src/Foo.cpp","line":1,"mutator":"cxx_gt_to_ge"}]}'
printf '%s\n' "$orig_mig" > "$root/tests/.mull-baseline.json"
cat > "$root/fakejq/jq" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    if [[ "\$a" == "--rawfile" ]]; then
        echo "simulated jq failure during migrate" >&2
        exit 1
    fi
done
exec "$REAL_JQ" "\$@"
EOF
chmod +x "$root/fakejq/jq"
out="$( cd "$root" && PATH="$root/fakejq:$PATH" "$GATE" --migrate-baseline 2>&1 )"; rc=$?
after="$(cat "$root/tests/.mull-baseline.json")"
tmp_left="$(compgen -G "$root/tests/.mull-baseline.json.tmp*" >/dev/null && echo yes || echo no)"
check "a failed jq during --migrate-baseline exits non-zero instead of reporting ok" \
      "" "$( [[ "$rc" -ne 0 ]] && ! grep -q 'migrated .* baseline entries' <<<"$out" && echo 0 || echo 1 )" 0 "rc=$rc $out"
check "a failed jq during --migrate-baseline leaves the baseline intact and removes .tmp" \
      "" "$( [[ "$after" == "$orig_mig" && "$tmp_left" == "no" ]] && echo 0 || echo 1 )" 0 "tmp_left=$tmp_left after='$after'"

echo
if [[ "$FAIL" -gt 0 ]]; then
    printf '%s%d passed, %d failed%s\n' "$RED" "$PASS" "$FAIL" "$RESET"
    exit 1
fi
printf '%s%d passed%s\n' "$GREEN" "$PASS" "$RESET"

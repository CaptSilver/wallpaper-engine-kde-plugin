# shellcheck shell=bash
# How preflight.sh turns a libFuzzer run's artifact count and exit code into a
# gate verdict.  Kept separate from preflight so each branch is unit-testable
# (tools/scripts/tests/test-fuzz-run.sh).
#
# fuzz_run_verdict <artifact_count> <fuzzer_rc> <target> <fuzz_secs> <crash_dir>
# Prints "<ok|fail><TAB><message>".  A non-zero exit with no artifact is a hard
# failure (killed, OOM, or startup failure), never a clean pass.
fuzz_run_verdict() {
    local artifacts="$1" frc="$2" target="$3" fuzz_secs="$4" crash_dir="$5"
    if [[ "$artifacts" -gt 0 ]]; then
        printf 'fail\tfuzz_%s found %s new finding(s) — replay with: build/sub/src/Test/fuzz_%s %s<artifact>\n' \
            "$target" "$artifacts" "$target" "$crash_dir"
    elif [[ "$frc" -ne 0 ]]; then
        printf 'fail\tfuzz_%s exited %s with no artifact (killed, OOM or startup failure)\n' \
            "$target" "$frc"
    else
        printf 'ok\tfuzz_%s: %ss clean\n' "$target" "$fuzz_secs"
    fi
}

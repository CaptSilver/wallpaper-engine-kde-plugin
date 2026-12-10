# shellcheck shell=bash
# Whether Mull's compile-time frontend read the committed mull.yml.
#
# The frontend (the -fpass-plugin that embeds mutants into object code) decides
# which mutants exist at all; mull-runner can only run fewer of them.  The
# frontend reads MULL_CONFIG while compiling, and with no config it falls back
# to cxx_default, which has no bitwise or logical mutators.  The submodule's
# mull.yml asks for those families, so any one of them in the binary proves the
# config reached the compiler; their absence means it did not.  Testable on its
# own (tools/scripts/tests/test-mutation-gate.sh).
#
# mull_frontend_config_reached <binary>
# Returns 0 when <binary> embeds a cxx_bitwise or cxx_logical mutant.
mull_frontend_config_reached() {
    local bin="$1"
    [[ -f "$bin" ]] || return 1
    # Captured rather than piped into grep -q: with pipefail, grep -q exiting at
    # the first match kills the producer with SIGPIPE and reads as a miss.
    local hit
    hit="$(grep -aoE -m1 'cxx_(and_to_or|or_to_and|xor_to_or|lshift_to_rshift|rshift_to_lshift|bitwise_not_to_noop|remove_negation):' "$bin")"
    [[ -n "$hit" ]]
}

# Newest LLVM major the pinned Mull (MULL_VERSION in
# src/backend_scene/cmake/FetchMull.cmake) ships a build for.  Mull's releases
# trail Fedora's clang, so the instrumented trees build with this LLVM, which
# Fedora installs next to the default as clangNN/llvmNN (preflight's
# DEPS_FEDORA).  Bump it together with MULL_VERSION.
MULL_LLVM_MAJOR=22

# mull_clang <clang|clang++> [llvm_root]
# The compiler for a mutation tree: <llvm_root>/llvm<MULL_LLVM_MAJOR>/bin/<name>
# when installed, else /usr/bin/<name>, whose FetchMull error then names the
# missing Mull build.  Run it where the build runs (inside the box).
mull_clang() {
    local name="$1" root="${2:-/usr/lib64}"
    local pinned="$root/llvm$MULL_LLVM_MAJOR/bin/$name"
    if [[ -x "$pinned" ]]; then echo "$pinned"; else echo "/usr/bin/$name"; fi
}

# mull_tree_needs_configure <build_dir> <cxx>
# True when <build_dir> has no CMake cache, or one made with another C++
# compiler: CMake cannot switch an existing tree's compiler, so it starts over.
mull_tree_needs_configure() {
    local cache="$1/CMakeCache.txt"
    [[ -f "$cache" ]] || return 0
    # Compared as a string: a path such as clang++ is not a safe regex.
    local line
    line="$(grep -m1 '^CMAKE_CXX_COMPILER:' "$cache")"
    [[ "${line#*=}" != "$2" ]]
}

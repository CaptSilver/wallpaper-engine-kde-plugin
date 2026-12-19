#!/usr/bin/env bash
# Package-set stamp for the persistent gate build dirs.
#
# ninja decides what to rebuild from mtimes.  A package manager installs a
# library's new headers with their original build-time mtimes, so after a
# system upgrade the objects still look newer than the headers and nothing
# recompiles.  That is how a deprecation introduced by a kf6-kconfig bump sailed
# through the local -Werror gate and only failed in CI.  Each gate dir therefore
# carries a stamp of the installed package set and is wiped when it changes.
#
# The hash must be taken where the compilers run (inside the distrobox), so
# preflight computes it there and passes it in; these helpers only touch files.
#
#   pkg_set_hash                 print a hash of the installed package set,
#                                or "unknown" (after a warning) if none can be read
#   pkg_hash_from_cmd CMD...     run CMD (which should print a pkg_set_hash) and
#                                print its last line if CMD succeeded and that
#                                line is a sha256 or "unknown"; otherwise warn
#                                and print "unknown" ("unknown" itself also warns)
#   pkg_stamp_decision DIR HASH  print keep|wipe
#   pkg_stamp_sync DIR HASH      apply the decision (rm -rf DIR on wipe), then
#                                recreate DIR if it is missing so it can be stamped
#   pkg_stamp_write DIR HASH     record HASH in an existing DIR; call it right
#                                after sync, before building: a dir synced to
#                                this hash only ever gets objects built against
#                                the current packages, so a failed build must
#                                not leave it unstamped (that would wipe it, and
#                                force a cold rebuild, on every rerun)
#
# WEK_PKGSET_CMD overrides the package-list command (tests inject a fake list).

PKG_STAMP_FILE=".wek-pkgset-stamp"

_pkg_list() {
    if [[ -n "${WEK_PKGSET_CMD:-}" ]]; then
        bash -c "$WEK_PKGSET_CMD"
    elif command -v rpm >/dev/null 2>&1; then
        rpm -qa --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n'
    elif command -v dpkg-query >/dev/null 2>&1; then
        dpkg-query -W -f '${Package}-${Version}\n'
    elif command -v pacman >/dev/null 2>&1; then
        pacman -Q
    else
        return 127
    fi
}

pkg_set_hash() {
    local list
    if ! list="$(_pkg_list)" || [[ -z "$list" ]]; then
        echo "pkg_stamp: no package manager answered (rpm, dpkg-query, pacman); build dirs will not be invalidated on system upgrades" >&2
        echo unknown
        return 0
    fi
    sort <<<"$list" | sha256sum | cut -d' ' -f1
}

# Wraps the call preflight makes through the distrobox: a login shell can print
# profile noise, and a failed run can leave stray stdout, so only a well-formed
# last line from a successful run is trusted.
pkg_hash_from_cmd() {
    local out last
    if ! out="$("$@" 2>/dev/null)"; then
        echo "pkg_stamp: hash command failed; build dirs will not be invalidated on system upgrades" >&2
        echo unknown
        return 0
    fi
    last="$(tail -n1 <<<"$out")"
    if [[ ! "$last" =~ ^[0-9a-f]{64}$ && "$last" != unknown ]]; then
        echo "pkg_stamp: hash command printed no usable hash; build dirs will not be invalidated on system upgrades" >&2
        echo unknown
        return 0
    fi
    if [[ "$last" == unknown ]]; then
        # The box's own warning went to the stderr we discarded above.
        echo "pkg_stamp: the package list could not be read; build dirs will not be invalidated on system upgrades" >&2
    fi
    echo "$last"
}

pkg_stamp_decision() {
    local dir="$1" hash="$2" stamp="$1/$PKG_STAMP_FILE"
    if [[ "$hash" == "unknown" ]]; then
        echo keep
    elif [[ -f "$stamp" ]]; then
        [[ "$(<"$stamp")" == "$hash" ]] && echo keep || echo wipe
    elif [[ -f "$dir/CMakeCache.txt" ]]; then
        # Configured before stamps existed: no way to know what it was built against.
        echo wipe
    else
        echo keep
    fi
}

pkg_stamp_sync() {
    local dir="$1" hash="$2"
    if [[ "$(pkg_stamp_decision "$dir" "$hash")" == "wipe" ]]; then
        echo "pkg_stamp: installed packages changed since $dir was built; rebuilding it from scratch" >&2
        rm -rf -- "$dir"
    fi
    [[ "$hash" == "unknown" ]] || mkdir -p -- "$dir"
}

pkg_stamp_write() {
    local dir="$1" hash="$2"
    [[ "$hash" == "unknown" || ! -d "$dir" ]] && return 0
    printf '%s\n' "$hash" >"$dir/$PKG_STAMP_FILE"
}

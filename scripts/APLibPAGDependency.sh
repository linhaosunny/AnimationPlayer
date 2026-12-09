#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
manifest="$root/Package.swift"
setting='^let useBundledLibpag = (true|false)$'
temporary_file=''
resolve_log=''

cleanup() {
    if [ -n "$temporary_file" ]; then rm -f -- "$temporary_file"; fi
    if [ -n "$resolve_log" ]; then rm -f -- "$resolve_log"; fi
}
trap cleanup EXIT

usage() {
    cat <<'EOF'
Usage: scripts/APLibPAGDependency.sh {status|local|remote|resolve}

  status   Show the source selected in Package.swift.
  local    Use the bundled libpag XCFramework for offline builds.
  remote   Restore the pinned GitHub release. Run before publishing changes.
  resolve  Resolve the package. After three libpag download failures, switch
           to the bundled framework and resolve again.
EOF
}

current_mode() {
    case "$(grep -E "$setting" "$manifest" || true)" in
        'let useBundledLibpag = true') printf '%s\n' local ;;
        'let useBundledLibpag = false') printf '%s\n' remote ;;
        *) printf '%s\n' 'Could not identify a single libpag setting in Package.swift.' >&2; return 1 ;;
    esac
}

set_mode() {
    mode=$1
    if [ "$mode" = local ] && [ ! -f "$root/Vendor/libpag.xcframework/Info.plist" ]; then
        printf '%s\n' 'The bundled Vendor/libpag.xcframework is missing.' >&2
        return 1
    fi
    previous=$(current_mode) || return 1
    if [ "$previous" = "$mode" ]; then
        printf 'libpag source: %s\n' "$mode"
        return 0
    fi

    bundled=false
    if [ "$mode" = local ]; then bundled=true; fi
    temporary_file=$(mktemp "$root/.Package.swift.XXXXXX")
    cp -p -- "$manifest" "$temporary_file"
    sed -E "s/$setting/let useBundledLibpag = $bundled/" "$manifest" > "$temporary_file"
    mv -f -- "$temporary_file" "$manifest"
    temporary_file=''
    printf 'libpag source: %s\n' "$mode"
}

resolve() {
    mode=$(current_mode) || return 1
    if [ "$mode" = local ]; then
        xcrun swift package --package-path "$root" resolve
        return
    fi

    resolve_log=$(mktemp "${TMPDIR:-/tmp}/ap-libpag-resolve.XXXXXX")
    for attempt in 1 2 3; do
        if xcrun swift package --package-path "$root" resolve > "$resolve_log" 2>&1; then
            cat "$resolve_log"
            printf '%s\n' 'Resolved the remote libpag dependency.'
            return 0
        else
            result=$?
        fi
        cat "$resolve_log" >&2
        if ! grep -Eiq 'failed (downloading|to download).*libpag[^ ]*\.zip' "$resolve_log"; then
            return "$result"
        fi
        printf 'libpag download failed (%s/3).\n' "$attempt" >&2
    done

    set_mode local
    xcrun swift package --package-path "$root" resolve
    printf '%s\n' 'Using the bundled libpag. Run this script with remote to restore the release URL.'
}

case "${1:-}" in
    status) current_mode ;;
    local|remote) set_mode "$1" ;;
    resolve) resolve ;;
    -h|--help) usage ;;
    *) usage >&2; exit 2 ;;
esac

#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
source "$project/scripts/bundle.sh"
destination="$HOME/Applications"
installed="$destination/$app_name"

"$project/scripts/build.sh"
mkdir -p "$destination"

stage="$(mktemp -d "$destination/.open-csv-in-excel-install.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
/usr/bin/ditto "$project/dist/$app_name" "$stage/$app_name"
verify_app "$stage/$app_name" "$app_executable"

backup=''
restore_on_failure() {
    if [[ -n "$backup" && ! -e "$installed" && ! -L "$installed" ]]; then
        /bin/mv -n "$backup/$app_name" "$destination/" || true
    fi
}
if [[ -e "$installed" || -L "$installed" ]]; then
    if ! verify_app "$installed"; then
        printf 'A different item already exists at %s.\n' "$installed" >&2
        exit 1
    fi
    backup="$(mktemp -d "$destination/.open-csv-in-excel-backup.XXXXXXXX")"
    /bin/mv -n "$installed" "$backup/"
fi
# Use the Applications directory as the target and preserve any item at the app path.
/bin/mv -n "$stage/$app_name" "$destination/" || { restore_on_failure; exit 1; }
if [[ -e "$stage/$app_name" ]]; then
    restore_on_failure
    printf 'Could not publish the app at %s.\n' "$installed" >&2
    exit 1
fi

printf 'Installed %s\n' "$installed"
if [[ -n "$backup" ]]; then
    printf 'Previous installation kept at %s\n' "$backup/$app_name"
fi

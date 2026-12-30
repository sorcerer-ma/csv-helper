#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$project"

version="${1:-}"
if [[ -z "$version" ]]; then
    version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)"
fi
version_pattern='^[0-9]+\.[0-9]+\.[0-9]+$'
if [[ ! "$version" =~ $version_pattern || "$#" -gt 1 ]]; then
    echo 'Usage: scripts/build.sh [major.minor.patch]' >&2
    exit 2
fi

app_name='Open CSV in Excel.app'
archive="Open-CSV-in-Excel-$version.zip"
dist="$project/dist"
icon="$project/Resources/AppIcon.icns"

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

identity() {
    if [[ -e "$1" || -L "$1" ]]; then
        /usr/bin/stat -f '%d:%i' "$1"
    fi
}

check_dist() {
    [[ ! -L "$dist" && -d "$dist" && "$(identity "$dist")" == "$dist_identity" ]] ||
        fail "Output directory changed: $dist"
}

[[ ! -L "$dist" ]] || fail "Refusing a symbolic link as the output directory: $dist"
mkdir -p "$dist"
dist_identity="$(identity "$dist")"
# Anchor every output operation, including cleanup, to the checked directory.
cd -P "$dist"
check_dist
[[ "$(identity .)" == "$dist_identity" ]] || fail "Output directory changed: $dist"

stage="$(mktemp -d ./.build.XXXXXXXX)"
stage_identity="$(identity "$stage")"
finish() {
    local status="$?" name
    trap - EXIT
    if [[ "$(identity "$stage")" == "$stage_identity" ]]; then
        if [[ "$status" != 0 ]]; then
            for name in "$app_name" "$archive"; do
                if [[ -e "$stage/previous/$name" || -L "$stage/previous/$name" ]]; then
                    /bin/mv -n "$stage/previous/$name" . || true
                    if [[ -e "$stage/previous/$name" || -L "$stage/previous/$name" ]]; then
                        printf 'Previous output preserved in %s/%s/previous\n' "$(pwd -P)" "$stage" >&2
                        exit "$status"
                    fi
                fi
            done
        fi
        /bin/rm -rf "$stage"
    fi
    exit "$status"
}
trap finish EXIT
mkdir "$stage/previous"
app="$stage/$app_name"

verify_app() {
    [[ -d "$1" && ! -L "$1" ]] &&
        /usr/bin/codesign --verify --strict --all-architectures \
            -R='identifier "com.sorcerer-ma.csv-helper"' "$1" &&
        [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$1/Contents/Info.plist")" == CSVHelper &&
           "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIconFile' "$1/Contents/Info.plist")" == AppIcon.icns &&
           -f "$1/Contents/Resources/AppIcon.icns" && ! -L "$1/Contents/Resources/AppIcon.icns" ]]
}

verify_archive() {
    local members member payload
    local extracted="$stage/previous-archive/$app_name"
    [[ -f "$archive" && ! -L "$archive" ]] || return 1
    members="$(/usr/bin/unzip -Z1 "$archive")" || return 1
    # Write only these fixed bundle resources. Archive entry paths are never used for extraction.
    for payload in Contents/Info.plist Contents/MacOS/CSVHelper Contents/_CodeSignature/CodeResources; do
        mkdir -p "$extracted/${payload%/*}" || return 1
        /usr/bin/unzip -p "$archive" "$app_name/$payload" > "$extracted/$payload" || return 1
    done
    while IFS= read -r member; do
        case "$member" in
            "$app_name/"|"$app_name/Contents/"|"$app_name/Contents/MacOS/"|"$app_name/Contents/_CodeSignature/"|"$app_name/Contents/Resources/")
                ;;
            "$app_name/Contents/Info.plist"|"$app_name/Contents/MacOS/CSVHelper"|"$app_name/Contents/_CodeSignature/CodeResources")
                ;;
            "$app_name/Contents/Resources/LICENSE"|"$app_name/Contents/Resources/AppIcon.icns")
                mkdir -p "$extracted/Contents/Resources" || return 1
                /usr/bin/unzip -p "$archive" "$member" > "$extracted/Contents/Resources/${member##*/}" || return 1
                ;;
            __MACOSX/|"__MACOSX/$app_name/"|"__MACOSX/$app_name/._Contents"|"__MACOSX/$app_name/Contents/"|\
            "__MACOSX/$app_name/Contents/._Info.plist"|"__MACOSX/$app_name/Contents/._MacOS"|"__MACOSX/$app_name/Contents/MacOS/"|\
            "__MACOSX/$app_name/Contents/MacOS/._CSVHelper"|"__MACOSX/$app_name/Contents/.__CodeSignature"|\
            "__MACOSX/$app_name/Contents/_CodeSignature/"|"__MACOSX/$app_name/Contents/_CodeSignature/._CodeResources"|\
            "__MACOSX/$app_name/Contents/._Resources"|"__MACOSX/$app_name/Contents/Resources/"|\
            "__MACOSX/$app_name/Contents/Resources/._LICENSE"|"__MACOSX/$app_name/Contents/Resources/._AppIcon.icns")
                ;;
            *) return 1 ;;
        esac
    done <<< "$members"
    chmod 755 "$extracted/Contents/MacOS/CSVHelper" || return 1
    verify_app "$extracted" &&
        [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$extracted/Contents/Info.plist")" == "$version" ]]
}

app_identity="$(identity "$app_name")"
archive_identity="$(identity "$archive")"
if [[ -n "$app_identity" ]]; then
    verify_app "$app_name" || fail "Refusing to replace an unrecognized app: $dist/$app_name"
fi
if [[ -n "$archive_identity" ]]; then
    verify_archive || fail "Refusing to replace an unrecognized archive: $dist/$archive"
fi

[[ -f "$icon" ]] || fail "Missing app icon: $icon"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

build_binary() (
    cd "$project"
    # Bash may disable errexit inside command substitutions.
    swift build --configuration release --product CSVHelper "$@" >&2 || exit "$?"
    bin_path="$(swift build --configuration release --show-bin-path "$@")" || exit "$?"
    printf '%s/CSVHelper\n' "$bin_path"
)

if [[ "${CSV_HELPER_UNIVERSAL:-0}" == 1 ]]; then
    arm="$(build_binary --arch arm64 --scratch-path .build/arm64)"
    intel="$(build_binary --arch x86_64 --scratch-path .build/x86_64)"
    /usr/bin/lipo -create "$arm" "$intel" -output "$app/Contents/MacOS/CSVHelper"
    /usr/bin/lipo "$app/Contents/MacOS/CSVHelper" -verify_arch arm64
    /usr/bin/lipo "$app/Contents/MacOS/CSVHelper" -verify_arch x86_64
else
    binary="$(build_binary)"
    /usr/bin/install -m 755 "$binary" "$app/Contents/MacOS/CSVHelper"
fi

/bin/cp "$project/Info.plist" "$app/Contents/Info.plist"
/bin/cp "$project/LICENSE" "$icon" "$app/Contents/Resources/"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $version" "$app/Contents/Info.plist"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none "$app"
verify_app "$app"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$archive"

save_existing() {
    local name="$1" expected="$2"
    check_dist
    [[ "$(identity "$name")" == "$expected" ]] || fail "Output changed during the build: $dist/$name"
    if [[ -n "$expected" ]]; then
        /bin/mv -n "./$name" "$stage/previous/"
        [[ "$(identity "$stage/previous/$name")" == "$expected" ]] ||
            fail "Output changed during replacement: $dist/$name"
    fi
}

save_existing "$app_name" "$app_identity"
save_existing "$archive" "$archive_identity"
for name in "$app_name" "$archive"; do
    check_dist
    /bin/mv -n "$stage/$name" .
    [[ ! -e "$stage/$name" ]] || fail "Output appeared during publication: $dist/$name"
done
printf 'Built %s\n' "$dist/$app_name" "$dist/$archive"

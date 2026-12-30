#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/open-csv-in-excel-build-test.XXXXXXXX")"
trap 'rm -rf "$fixture"' EXIT
sample="$fixture/project"
baseline="$fixture/original-dist"
version=0.1.1
app_name='Open CSV in Excel.app'
new_executable='OpenCSVInExcel'
old_executable='CSVHelper'
archive="Open-CSV-in-Excel-$version.zip"
mkdir -p "$sample/scripts" "$sample/Resources" "$fixture/bin" "$fixture/swift-output" \
    "$baseline/$app_name/Contents/MacOS" "$baseline/$app_name/Contents/Resources" "$baseline/CSV Helper.app"
/bin/cp "$project/scripts/build.sh" "$project/scripts/bundle.sh" "$sample/scripts/"
/bin/cp "$project/Info.plist" "$project/LICENSE" "$sample/"
/bin/cp "$project/Resources/AppIcon.icns" "$sample/Resources/AppIcon.icns"
/bin/cp "$sample/LICENSE" "$sample/Resources/AppIcon.icns" "$baseline/$app_name/Contents/Resources/"
printf 'previously named app\n' > "$baseline/CSV Helper.app/sentinel"
printf 'previously named ZIP\n' > "$baseline/CSV-Helper-0.1.0.zip"
# Keep the same-version upgrade fixture independent of the project's current version.
baseline_plist="$baseline/$app_name/Contents/Info.plist"
/bin/cp "$sample/Info.plist" "$baseline_plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $old_executable" \
    -c "Set :CFBundleShortVersionString $version" -c "Set :CFBundleVersion $version" "$baseline_plist"
# A failed Swift build can leave an executable behind from an earlier build.
/bin/cp /usr/bin/true "$fixture/swift-output/$new_executable"
/bin/cp /usr/bin/true "$baseline/$app_name/Contents/MacOS/$old_executable"
/usr/bin/codesign --force --sign - --timestamp=none "$baseline/$app_name"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$baseline/$app_name" "$baseline/$archive"
/usr/bin/ditto "$baseline" "$sample/dist"

cat > "$fixture/bin/swift" <<'MOCK'
#!/bin/bash
set -euo pipefail
phase=build
architecture=native
while [[ "$#" -gt 0 ]]; do
    case "$1" in
        --arch) architecture="$2"; shift ;;
        --show-bin-path) phase=path ;;
    esac
    shift
done
call="$architecture:$phase"
printf '%s\n' "$call" >> "$OPEN_CSV_IN_EXCEL_TEST_CALLS"
if [[ "$phase" == path ]]; then
    # Even a stale path printed before an error must never reach the packager.
    printf '%s\n' "$OPEN_CSV_IN_EXCEL_TEST_OUTPUT"
    if [[ -n "${OPEN_CSV_IN_EXCEL_TEST_REDIRECT_DIST:-}" ]]; then
        mv dist previous-dist
        ln -s "$OPEN_CSV_IN_EXCEL_TEST_REDIRECT_DIST" dist
    fi
fi
if [[ "$call" == "$OPEN_CSV_IN_EXCEL_TEST_FAILURE" ]]; then
    if [[ "$phase" == build ]]; then exit 27; fi
    exit 28
fi
MOCK
chmod +x "$fixture/bin/swift"

assert_failure() {
    local universal="$1" failure="$2" expected="$3"
    shift 3
    local calls="$fixture/calls" log="$fixture/build.log" status=0
    local app="$sample/dist/$app_name" zip="$sample/dist/$archive"
    local original_ids
    original_ids="$(/usr/bin/stat -f '%i:%m' "$app" "$zip")"

    : > "$calls"
    PATH="$fixture/bin:$PATH" OPEN_CSV_IN_EXCEL_UNIVERSAL="$universal" \
        OPEN_CSV_IN_EXCEL_TEST_FAILURE="$failure" OPEN_CSV_IN_EXCEL_TEST_CALLS="$calls" \
        OPEN_CSV_IN_EXCEL_TEST_OUTPUT="$fixture/swift-output" \
        /bin/bash "$sample/scripts/build.sh" "$version" > "$log" 2>&1 || status=$?

    if [[ "$status" != "$expected" ]]; then
        printf 'Expected status %s for %s (universal=%s), got %s\n' \
            "$expected" "$failure" "$universal" "$status" >&2
        /bin/cat "$log" >&2
        exit 1
    fi
    /usr/bin/diff -u <(printf '%s\n' "$@") "$calls"
    /usr/bin/diff -r "$baseline" "$sample/dist"
    if [[ "$(/usr/bin/stat -f '%i:%m' "$app" "$zip")" != "$original_ids" ]]; then
        printf 'Existing artifacts changed after %s (universal=%s)\n' "$failure" "$universal" >&2
        exit 1
    fi
    printf 'Passed %s (universal=%s)\n' "$failure" "$universal"
}

assert_failure 0 native:build 27 native:build
assert_failure 0 native:path 28 native:build native:path
assert_failure 1 arm64:build 27 arm64:build
assert_failure 1 arm64:path 28 arm64:build arm64:path
assert_failure 1 x86_64:build 27 arm64:build arm64:path x86_64:build
assert_failure 1 x86_64:path 28 arm64:build arm64:path x86_64:build x86_64:path

# Early rejections must leave unrelated items untouched and never run Swift.
run_build() {
    : > "$fixture/calls"
    PATH="$fixture/bin:$PATH" OPEN_CSV_IN_EXCEL_UNIVERSAL=0 OPEN_CSV_IN_EXCEL_TEST_FAILURE=none \
        OPEN_CSV_IN_EXCEL_TEST_CALLS="$fixture/calls" OPEN_CSV_IN_EXCEL_TEST_OUTPUT="$fixture/swift-output" \
        /bin/bash "$sample/scripts/build.sh" "${1-$version}" > "$fixture/build.log" 2>&1
}

assert_rejected() {
    if run_build; then
        /bin/cat "$fixture/build.log" >&2
        printf 'Protected output was accepted\n' >&2
        exit 1
    fi
    [[ ! -s "$fixture/calls" ]]
}

/bin/mv "$sample/dist" "$fixture/known-outputs"
mkdir -p "$fixture/foreign/$app_name"
printf 'unrelated app\n' > "$fixture/foreign/$app_name/sentinel"
printf 'unrelated ZIP\n' > "$fixture/foreign/$archive"
ln -s "$fixture/foreign" "$sample/dist"
assert_rejected
[[ -L "$sample/dist" ]]
[[ "$(/bin/cat "$fixture/foreign/$app_name/sentinel")" == 'unrelated app' ]]
[[ "$(/bin/cat "$fixture/foreign/$archive")" == 'unrelated ZIP' ]]
printf 'Passed existing dist symlink rejection\n'

/bin/rm "$sample/dist"
/bin/mv "$fixture/known-outputs" "$sample/dist"
/bin/mv "$sample/dist/$app_name" "$fixture/previous-app"
mkdir "$sample/dist/$app_name"
printf 'unrelated app\n' > "$sample/dist/$app_name/sentinel"
assert_rejected
[[ "$(/bin/cat "$sample/dist/$app_name/sentinel")" == 'unrelated app' ]]
/usr/bin/cmp "$baseline/$archive" "$sample/dist/$archive"
printf 'Passed unrelated App rejection\n'

/bin/rm -r "$sample/dist/$app_name"
/bin/mv "$fixture/previous-app" "$sample/dist/$app_name"
/bin/mv "$sample/dist/$archive" "$fixture/previous-archive"
printf 'unrelated file\n' > "$fixture/notes.txt"
/usr/bin/ditto -c -k --keepParent "$fixture/notes.txt" "$sample/dist/$archive"
/bin/cp "$sample/dist/$archive" "$fixture/unrelated.zip"
assert_rejected
/usr/bin/cmp "$fixture/unrelated.zip" "$sample/dist/$archive"
/usr/bin/diff -r "$baseline/$app_name" "$sample/dist/$app_name"
printf 'Passed unrelated ZIP rejection\n'

/bin/rm "$sample/dist/$archive"
/bin/mv "$fixture/previous-archive" "$sample/dist/$archive"
if OPEN_CSV_IN_EXCEL_TEST_REDIRECT_DIST="$fixture/foreign" run_build; then
    printf 'Changed output directory was accepted\n' >&2
    exit 1
fi
/usr/bin/diff -u <(printf '%s\n' native:build native:path) "$fixture/calls"
/usr/bin/diff -r "$baseline" "$sample/previous-dist"
[[ "$(/bin/cat "$fixture/foreign/$app_name/sentinel")" == 'unrelated app' ]]
[[ "$(/bin/cat "$fixture/foreign/$archive")" == 'unrelated ZIP' ]]
printf 'Passed mid-build dist replacement rejection\n'

/bin/rm "$sample/dist"
/bin/mv "$sample/previous-dist" "$sample/dist"
for attempt in first second; do
    if ! run_build; then
        /bin/cat "$fixture/build.log" >&2
        exit 1
    fi
    /usr/bin/unzip -p "$sample/dist/$archive" "$app_name/Contents/Resources/LICENSE" > "$fixture/archived-license"
    /usr/bin/cmp "$project/LICENSE" "$fixture/archived-license"
    /usr/bin/unzip -p "$sample/dist/$archive" "$app_name/Contents/Resources/AppIcon.icns" > "$fixture/archived-icon"
    /usr/bin/cmp "$project/Resources/AppIcon.icns" "$fixture/archived-icon"
    /usr/bin/unzip -p "$sample/dist/$archive" "$app_name/Contents/Info.plist" > "$fixture/archived-plist"
    for plist in "$sample/dist/$app_name/Contents/Info.plist" "$fixture/archived-plist"; do
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")" == "$new_executable" ]]
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == "$version" ]]
    done
    [[ -f "$sample/dist/$app_name/Contents/MacOS/$new_executable" ]]
    [[ ! -e "$sample/dist/$app_name/Contents/MacOS/$old_executable" ]]
    members="$(/usr/bin/unzip -Z1 "$sample/dist/$archive")"
    [[ "$members" == *"$app_name/Contents/MacOS/$new_executable"* && "$members" != *"$old_executable"* ]]
done
printf 'Passed same-version replacement of the legacy executable, then a repeat build\n'
/usr/bin/diff -r "$baseline/CSV Helper.app" "$sample/dist/CSV Helper.app"
/usr/bin/cmp "$baseline/CSV-Helper-0.1.0.zip" "$sample/dist/CSV-Helper-0.1.0.zip"
/usr/bin/ditto -x -k "$sample/dist/$archive" "$fixture/unpacked"
/usr/bin/codesign --verify --strict --all-architectures "$fixture/unpacked/$app_name"
printf 'modified icon\n' >> "$fixture/unpacked/$app_name/Contents/Resources/AppIcon.icns"
if /usr/bin/codesign --verify --strict --all-architectures "$fixture/unpacked/$app_name" 2>/dev/null; then
    printf 'Modified icon passed signature verification\n' >&2
    exit 1
fi
printf 'Passed signed LICENSE, signed icon, and repeated builds with legacy outputs preserved\n'

/bin/mv "$sample/dist/$archive" "$fixture/signed.zip"
mkdir "$fixture/with-extra"
/usr/bin/ditto "$sample/dist/$app_name" "$fixture/with-extra/$app_name"
printf 'preserve this extra file\n' > "$fixture/with-extra/unrelated.txt"
/usr/bin/ditto -c -k --sequesterRsrc "$fixture/with-extra" "$sample/dist/$archive"
/bin/cp "$sample/dist/$archive" "$fixture/with-extra.zip"
assert_rejected
/usr/bin/cmp "$fixture/with-extra.zip" "$sample/dist/$archive"
printf 'Passed ZIP whitelist rejection with a signed app and an unrelated member\n'

# Reject mixing the executable names in either otherwise recognized archive.
for current in "$old_executable" "$new_executable"; do
    if [[ "$current" == "$old_executable" ]]; then
        original="$baseline/$app_name"
        extra="$new_executable"
    else
        original="$sample/dist/$app_name"
        extra="$old_executable"
    fi
    mkdir "$fixture/mixed-$current"
    mixed="$fixture/mixed-$current/$app_name"
    /usr/bin/ditto "$original" "$mixed"
    /bin/cp /usr/bin/true "$mixed/Contents/MacOS/$extra"
    /bin/rm "$sample/dist/$archive"
    /usr/bin/ditto -c -k --keepParent "$mixed" "$sample/dist/$archive"
    /bin/cp "$sample/dist/$archive" "$fixture/mixed.zip"
    assert_rejected
    /usr/bin/cmp "$fixture/mixed.zip" "$sample/dist/$archive"
done
printf 'Passed archive whitelist rejection of mixed executable names\n'

/bin/cp "$fixture/signed.zip" "$sample/dist/$archive"
/bin/mv "$sample/dist/$app_name" "$fixture/current-app"
/usr/bin/ditto "$baseline/$app_name" "$sample/dist/$app_name"
foreign_plist="$sample/dist/$app_name/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.example.unrelated' "$foreign_plist"
/usr/bin/codesign --force --sign - --timestamp=none --identifier com.sorcerer-ma.csv-helper "$sample/dist/$app_name"
/usr/bin/codesign --verify --strict --all-architectures \
    -R='identifier "com.sorcerer-ma.csv-helper"' "$sample/dist/$app_name"
/bin/cp "$foreign_plist" "$fixture/foreign-plist"
assert_rejected
expected_app="$(cd "$sample" && pwd -P)/dist/$app_name"
if ! /usr/bin/grep -Fqx "Refusing to replace an unrecognized app: $expected_app" "$fixture/build.log"; then
    printf 'Expected the signed app to be rejected for its bundle ID\n' >&2
    /bin/cat "$fixture/build.log" >&2
    exit 1
fi
/usr/bin/cmp "$fixture/foreign-plist" "$foreign_plist"
/usr/bin/cmp "$fixture/signed.zip" "$sample/dist/$archive"
printf 'Passed rejection of a signed legacy-shaped app with a different bundle ID\n'

# Verify the project's current default separately from the historical upgrade fixture.
/bin/rm -r "$sample/dist/$app_name"
/bin/mv "$fixture/current-app" "$sample/dist/$app_name"
if ! run_build ""; then
    /bin/cat "$fixture/build.log" >&2
    exit 1
fi
project_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$project/Info.plist")"
project_archive="$sample/dist/Open-CSV-in-Excel-$project_version.zip"
/usr/bin/unzip -p "$project_archive" "$app_name/Contents/Info.plist" > "$fixture/archived-plist"
for key in CFBundleShortVersionString CFBundleVersion; do
    [[ "$(/usr/libexec/PlistBuddy -c "Print :$key" "$fixture/archived-plist")" == "$project_version" ]]
done
printf 'Passed current default version packaging (%s)\n' "$project_version"

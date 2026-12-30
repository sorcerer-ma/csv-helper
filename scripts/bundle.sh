# Shared bundle names and verification for build and installation.
app_name='Open CSV in Excel.app'
app_executable='OpenCSVInExcel'
legacy_executable='CSVHelper'
app_bundle_id='com.sorcerer-ma.csv-helper'

bundle_value() {
    /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"
}

supported_executable() {
    [[ "$1" == "$app_executable" || "$1" == "$legacy_executable" ]]
}

verify_app() {
    local bundle="$1" expected="${2:-}" executable alternate
    [[ -d "$bundle" && ! -L "$bundle" ]] || return 1
    executable="$(bundle_value "$bundle" CFBundleExecutable)" || return 1
    supported_executable "$executable" || return 1
    [[ -z "$expected" || "$executable" == "$expected" ]] || return 1

    alternate="$legacy_executable"
    if [[ "$executable" == "$legacy_executable" ]]; then alternate="$app_executable"; fi
    [[ ! -e "$bundle/Contents/MacOS/$alternate" && ! -L "$bundle/Contents/MacOS/$alternate" ]] || return 1
    [[ -f "$bundle/Contents/MacOS/$executable" && ! -L "$bundle/Contents/MacOS/$executable" &&
       "$(bundle_value "$bundle" CFBundleIdentifier)" == "$app_bundle_id" &&
       "$(bundle_value "$bundle" CFBundleName)" == "${app_name%.app}" &&
       "$(bundle_value "$bundle" CFBundleDisplayName)" == "${app_name%.app}" &&
       "$(bundle_value "$bundle" CFBundleIconFile)" == AppIcon.icns &&
       -f "$bundle/Contents/Resources/AppIcon.icns" && ! -L "$bundle/Contents/Resources/AppIcon.icns" &&
       -f "$bundle/Contents/Resources/LICENSE" && ! -L "$bundle/Contents/Resources/LICENSE" ]] || return 1
    /usr/bin/codesign --verify --strict --all-architectures \
        -R="identifier \"$app_bundle_id\"" "$bundle"
}

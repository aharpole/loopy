#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
repo=aharpole/loopy
app=build/Loopy.app
tools=.build/artifacts/sparkle/Sparkle/bin
profile=${NOTARY_PROFILE:-notarytool}
read_key() { plutil -extract "$1" raw Resources/Info.plist; }
account=$(read_key CFBundleIdentifier)
version=$(read_key CFBundleShortVersionString)
build=$(read_key CFBundleVersion)
tag=v$version
out=build/$tag
url=https://github.com/$repo/releases/download/$tag/
zip=Loopy-$version.zip
previous=$(gh api "repos/$repo/releases" --jq '[.[] | select(.draft == false and .prerelease == false)][0].tag_name // ""')
if [[ -n "$previous" ]]; then
  old=$(curl -fsSL "https://github.com/$repo/releases/download/$previous/appcast.xml" |
    xmllint --xpath 'string(//*[local-name()="version"][1])' -)
  [[ "$old" =~ ^[0-9]+$ && "$build" -gt "$old" && "$tag" != "$previous" ]]
fi
export SIGN_IDENTITY=${SIGN_IDENTITY:-808E1617F7D8A51026DDC464ADF8FAEC457E7C81}
script/build-app.sh
cmp Resources/Info.plist "$app/Contents/Info.plist"
for key in SURequireSignedFeed SUVerifyUpdateBeforeExtraction; do
  [[ $(plutil -extract "$key" raw "$app/Contents/Info.plist") == true ]] || { echo "Missing required Sparkle setting $key" >&2; exit 1; }
done
for arch in arm64 x86_64; do lipo -archs "$app/Contents/MacOS/Loopy" | grep -qw "$arch"; done
[[ $("$tools/generate_keys" --account "$account" -p) == "$(read_key SUPublicEDKey)" ]]
mkdir "$out"
ditto -c -k --keepParent "$app" build/submission.zip
result=$(xcrun notarytool submit build/submission.zip --keychain-profile "$profile" --wait --output-format json)
echo "$result"
if [[ $(plutil -extract status raw - <<<"$result") != Accepted ]]; then
  xcrun notarytool log "$(plutil -extract id raw - <<<"$result")" --keychain-profile "$profile"
  exit 1
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl -a -t exec -vv "$app"
ditto -c -k --keepParent "$app" "$out/$zip"
"$tools/generate_appcast" --account "$account" --download-url-prefix "$url" "$out"
feed="$out/appcast.xml"
verify() { "$tools/sign_update" --account "$account" --verify "$@"; }
verify "$feed"
value() { xmllint --xpath "string($1)" "$feed"; }
[[ $(value '//enclosure/@url') == "$url$zip" ]]
[[ $(value '//enclosure/@length') == "$(stat -f%z "$out/$zip")" ]]
[[ $(value '//*[local-name()="version"]') == "$build" ]]
verify "$out/$zip" "$(value '//enclosure/@*[local-name()="edSignature"]')"
ditto -x -k "$out/$zip" "$out/check"
codesign --verify --deep --strict "$out/check/Loopy.app"
cmp Resources/Info.plist "$out/check/Loopy.app/Contents/Info.plist"
if [[ ${1:-} == --publish ]]; then
  [[ -z $(git status --porcelain) ]]
  gh release create "$tag" "$out/$zip" "$feed" --repo "$repo" --target "$(git rev-parse HEAD)" --title "Loopy $version" --generate-notes --latest
fi

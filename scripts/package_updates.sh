#!/usr/bin/env bash
set -euo pipefail

# Package the same signed app into a DMG and Sparkle ZIP without uploading either.
usage() {
  echo 'Usage: scripts/package_updates.sh [--apple-development | --development] SIGNED_APP RELEASE_NOTES.md NEW_OUTPUT_DIR' >&2
  exit 2
}

fail() { echo "error: $*" >&2; exit 1; }

mode=production
signing=notarized
case ${1:-} in
  --apple-development) signing=apple-development; shift ;;
  --development) mode=test; signing=apple-development; shift ;;
esac
[[ $# == 3 ]] || usage
app=$1
notes=$2
out=$3
bin=${MIUZ_SPARKLE_BIN:?Set MIUZ_SPARKLE_BIN to the pinned Sparkle release bin directory}
plist="$app/Contents/Info.plist"
framework="$app/Contents/Frameworks/Sparkle.framework/Versions/Current"
releases=https://github.com/kains2866/miuz-releases/releases

[[ ${app##*/} == miuz.app && -f $plist ]] || fail 'Expected a signed miuz.app'
[[ -s $notes && $notes == *.md ]] || fail 'Expected nonempty Markdown release notes'
[[ -n $out && ! -e $out && ! -L $out ]] || fail 'Use a new output directory'
for tool in generate_keys generate_appcast sign_update; do
  [[ -x $bin/$tool ]] || fail "Missing Sparkle tool: $tool"
done

read_key() { /usr/bin/plutil -extract "$1" raw -o - "$plist"; }
version=$(read_key CFBundleShortVersionString)
build=$(read_key CFBundleVersion)
account=$(read_key CFBundleIdentifier)
minimum=$(read_key LSMinimumSystemVersion)
feed=$(read_key SUFeedURL)
[[ $version =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ && $build =~ ^[1-9][0-9]*$ ]] \
  || fail 'Expected a stable X.Y.Z version and a positive integer build'
[[ $(read_key MIUZUpdateReleaseChannel) == "$mode" && $(read_key MIUZUpdatePrimaryFeedURL) == "$feed" ]] \
  || fail 'The signed app update channel or appcast is misconfigured'
for key in SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction; do
  [[ $(read_key "$key") == true ]] || fail "Missing Sparkle requirement: $key"
done
[[ $(read_key SUAllowsPackageUpdates) == false ]] || fail 'Disable installer package updates'
[[ $(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$framework/Resources/Info.plist") == 2.11.0 ]] \
  || fail 'Expected Sparkle 2.11.0 in the signed app'
executable=miuz
if [[ $mode == test ]]; then executable=miuz-update-fixture; fi
[[ $(read_key CFBundleExecutable) == "$executable" && $(/usr/bin/lipo -archs "$app/Contents/MacOS/$executable") == arm64 ]] \
  || fail 'Expected the ARM64 miuz executable for this channel'
/usr/bin/codesign --verify --deep --strict --all-architectures "$app"
identity=$(/usr/bin/codesign -dv --verbose=2 "$app" 2>&1 | /usr/bin/sed -n 's/^Authority=//p' | /usr/bin/head -n 1)

channel=()
if [[ $mode == production ]]; then
  [[ $account == com.kains.miuz && $feed == "$releases/latest/download/appcast.xml" ]] \
    || fail 'Expected production bundle identifier and the miuz distribution appcast'
  prefix="$releases/download/v$version/"
  channel+=(--link "$releases/tag/v$version")
  signing_key=(--account "$account")
  public_key=$("$bin/generate_keys" "${signing_key[@]}" -p)
else
  [[ $account == com.kains.miuz.*.test ]] || fail 'Development packaging requires an isolated miuz test bundle'
  [[ $feed =~ ^http://127\.0\.0\.1:[1-9][0-9]*/test/appcast\.xml$ ]] || fail 'Use an isolated loopback test appcast'
  [[ $(read_key MIUZTestUpdatePrimaryFeedURL) == "$feed" && $(read_key MIUZTestUpdatePublicEDKey) == "$(read_key SUPublicEDKey)" ]] \
    || fail 'Expected matching Sparkle test settings'
  prefix=${feed%appcast.xml}
  channel+=(--channel test)
  signing_key=(--ed-key-file "${MIUZ_UPDATE_TEST_KEY_FILE:?Set the disposable Sparkle key file}")
  public_key=$(xcrun swift -e '
    import CryptoKit
    import Foundation
    guard let path = ProcessInfo.processInfo.environment["MIUZ_UPDATE_TEST_KEY_FILE"] else { exit(2) }
    let encoded = try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let seed = Data(base64Encoded: encoded) else { exit(2) }
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    print(key.publicKey.rawRepresentation.base64EncodedString())
  ')
fi
[[ -n $public_key && $public_key == "$(read_key SUPublicEDKey)" ]] || fail 'Signing key does not match the signed app'

if [[ $signing == notarized ]]; then
  [[ $identity == 'Developer ID Application: '* ]] || fail 'Notarized packaging requires Developer ID Application signing'
  : "${MIUZ_UPDATE_NOTARY_PROFILE:?Set MIUZ_UPDATE_NOTARY_PROFILE to the notarytool Keychain profile}"
  xcrun stapler validate "$app"
else
  [[ $identity == 'Apple Development: '* ]] || fail 'Expected Apple Development signing'
fi

mkdir -p "$(dirname "$out")"
work=$(mktemp -d "$(dirname "$out")/.miuz-updates.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/files" "$work/disk"
asset="miuz-$version-macOS-arm64"
archive="$work/files/$asset.zip"
appcast="$work/files/appcast.xml"
/usr/bin/ditto "$app" "$work/disk/miuz.app"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$work/disk/miuz.app" "$archive"
cp "$notes" "$work/files/$asset.md"
"$bin/generate_appcast" "${signing_key[@]}" --maximum-deltas 0 --embed-release-notes \
  --download-url-prefix "$prefix" "${channel[@]}" "$work/files"
"$bin/sign_update" "${signing_key[@]}" --verify "$appcast"
signature=$(python3 - "$appcast" "$archive" "$prefix$asset.zip" "$account" "$version" "$build" "$minimum" "$mode" <<'PY'
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

appcast, archive, url, bundle_id, version, build, minimum, mode = sys.argv[1:]
namespace = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
channel, = ET.parse(appcast).findall("./channel")
item, = channel.findall("item")
enclosure, = item.findall("enclosure")
signature = enclosure.get(namespace + "edSignature")
expected = [
    ("bundle identifier", channel.findtext(namespace + "bundleIdentifier"), bundle_id),
    ("version", item.findtext(namespace + "shortVersionString"), version),
    ("build", item.findtext(namespace + "version"), build),
    ("minimum system", item.findtext(namespace + "minimumSystemVersion"), minimum),
    ("architecture", item.findtext(namespace + "hardwareRequirements"), "arm64"),
    ("update channel", item.findtext(namespace + "channel"), "test" if mode == "test" else None),
    ("archive URL", enclosure.get("url"), url),
    ("archive length", enclosure.get("length"), str(Path(archive).stat().st_size)),
]
for field, actual, wanted in expected:
    if actual != wanted:
        sys.exit(f"Appcast {field} mismatch: {actual!r} != {wanted!r}")
if item.find(namespace + "deltas") is not None or not signature or not item.findtext("description", "").strip():
    sys.exit("Expected a signed full archive with embedded release notes")
print(signature)
PY
)
"$bin/sign_update" "${signing_key[@]}" --verify "$archive" "$signature"
rm "$work/files/$asset.md"

ln -s /Applications "$work/disk/Applications"
dmg="$work/files/$asset.dmg"
/usr/bin/hdiutil create -quiet -volname miuz -srcfolder "$work/disk" -format UDZO "$dmg"
if [[ $signing == notarized ]]; then
  /usr/bin/codesign --sign "$identity" --timestamp "$dmg"
  xcrun notarytool submit "$dmg" --keychain-profile "$MIUZ_UPDATE_NOTARY_PROFILE" --wait
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
elif [[ $mode == production ]]; then
  /usr/bin/codesign --sign "$identity" --timestamp=none "$dmg"
fi
if [[ $mode == production ]]; then
  /usr/bin/codesign --verify --strict "$dmg"
fi
/usr/bin/hdiutil verify -quiet "$dmg"
(cd "$work/files" && shasum -a 256 "$asset.dmg" "$asset.zip" appcast.xml > "$asset.sha256")
# Reserve the target name, then replace the empty reservation as one rename.
mkdir "$out"
if ! python3 -c 'import os, sys; os.rename(sys.argv[1], sys.argv[2])' "$work/files" "$out"; then
  rmdir "$out" || true
  fail "Could not move the verified release files into $out"
fi
printf '%s\n' "$out"

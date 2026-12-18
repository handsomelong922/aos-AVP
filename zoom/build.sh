#!/usr/bin/env bash
set -euo pipefail
[[ $# == 2 ]] || { echo "Usage: $0 NEW_SOURCE_DIR NEW_OUTPUT_DIR" >&2; exit 2; }
root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
src="$(realpath -m "$1")"
out="$(realpath -m "$2")"
[[ ! -e "$src" && ! -e "$out" && "$src" != "$out" ]] || { echo 'Source and output paths must be distinct and unused' >&2; exit 2; }
mkdir "$src" "$out"
sdk=$(bash "$root/provision-sdk.sh" "$src/.android-sdk")
export ANDROID_HOME="$sdk" ANDROID_SDK_ROOT="$sdk"
python3 "$root/inputs.py" prepare "$root" "$src"
for p in Video MediaLib FileCoreLibrary; do
    git -C "$src/$p" apply "$root/patches/packaging-overlay-$p.patch"
done
git -C "$src/Video" apply "$root/patches/Video-subtitle-delay.patch"
git -C "$src/Video" apply "$root/patches/Video-subtitle-memory-discovery.patch" "$root/patches/Video-subtitle-memory-selection.patch"
git -C "$src/Video" apply "$root/patches/Video-zoom-renderer-fix.patch" "$root/patches/Video-tv-zoom-controls.patch" "$root/patches/Video-tv-playback-clock.patch" "$root/patches/Video-tv-format-navigation.patch" "$root/patches/Video-tv-usb-progress.patch" "$root/patches/Video-legacy-browser-dpad.patch"
git -C "$src/Video" apply "$root/patches/Video-tv-smooth-zoom.patch" "$root/patches/Video-tv-dpad-seek.patch"
git -C "$src/Video" apply "$root/patches/Video-tv-clock-eta.patch"
(
    cd "$src/Video"
    jvm=$(mktemp -d "$src/test.XXXXXX")
    pkg=src/main/java/com/archos/mediacenter/video/player
    android_jar="$sdk/platforms/android-37.0/android.jar"
    javac -cp "$android_jar" -d "$jvm" \
        "$pkg/SubtitleDelayPreference.java" "$pkg/SubtitleMemoryPolicy.java" "$pkg/LegacyTvManualZoom.java" "$pkg/TvDpadSeek.java" \
        "$pkg/../browser/subtitlesmanager/LocalSubtitleMatch.java" \
        test/SubtitleDelayPreferenceTest.java test/SubtitleMemoryPolicyTest.java test/LegacyTvManualZoomTest.java test/TvDpadSeekTest.java
    java -cp "$jvm:$android_jar" com.archos.mediacenter.video.player.SubtitleDelayPreferenceTest
    java -cp "$jvm:$android_jar" com.archos.mediacenter.video.player.SubtitleMemoryPolicyTest
    java -cp "$jvm:$android_jar" com.archos.mediacenter.video.player.LegacyTvManualZoomTest
    java -cp "$jvm:$android_jar" com.archos.mediacenter.video.player.TvDpadSeekTest
    # Upstream Robolectric 4.18 dropped API 23. Keep both full multi-SDK
    # suites, including the original three Marshmallow cases, on 4.17.
    bash ./gradlew --no-daemon --max-workers=4 --console=plain -Psponsor -PnovaLegacyRouteTests \
        testNoamazonDebugUnitTest --tests "*.PlaybackRouteRecoveryTest" --tests "*.TvSpeakerPassthroughTest" \
        -x :FileCoreLibrary:ndkBuild -x :MediaLib:ndkBuild
    python3 - <<'PYTEST'
from pathlib import Path
import xml.etree.ElementTree as ET

required = {
    "PlaybackRouteRecoveryTest": (39, {"externalSwitchWorksOnApi23"}),
    "TvSpeakerPassthroughTest": (14, {
        "advertisedSpeakerReplacesCachedLegacyProbeWithoutKeepingItsCodecsOrModeLimits",
        "advertisedAc3SpeakerWorksAcrossApisAndDoesNotEnablePassthroughWhenOff[23]",
    }),
}
for suite, (minimum, methods) in required.items():
    report, = Path("build/test-results/testNoamazonDebugUnitTest").glob("TEST-*." + suite + ".xml")
    cases = ET.parse(report).findall("testcase")
    passed = {c.attrib["name"] for c in cases if not any(c.find(k) is not None for k in ("failure", "error", "skipped"))}
    if len(passed) < minimum or not methods <= passed:
        raise SystemExit(f"{suite}: incomplete route coverage ({len(passed)} passed; missing {methods - passed})")
    print(f"{suite}: {len(passed)} passed including API 23")
PYTEST
    # Check Android 9 TV clock, renderer, startup authorities, and subtitle routing.
    bash ./gradlew --no-daemon --max-workers=4 --console=plain -Psponsor testNoamazonDebugUnitTest --tests "*.StartupProviderApi28Test" --tests "*.TvPlaybackClockApi28Test" --tests "*.TvFormatNavigationApi28Test" --tests "*.LegacyBrowserDpadFocusApi28Test" --tests "*.FolderPlaybackProgressTest" --tests "*.ExternalFolderPosterProgressTest" --tests "*.VideosInFolderLoaderProgressTest" --tests "*.LegacyTvManualZoomApi28Test" --tests "*.SubtitleTrackSelectionPolicyTest" --tests "*.TvDpadSeekApi28Test" --tests "*.SurfaceGeometryTest" --tests "*.TvArtworkProviderTest" --tests "*.VideoPreferencesSubScreenTest" :MediaLib:testDebugUnitTest --tests "*.VideoStoreImportNotificationTest.cleanupDuringImportPreservesPendingRemount" -x :FileCoreLibrary:ndkBuild -x :MediaLib:ndkBuild
    bash ./gradlew --no-daemon --max-workers=4 --console=plain -Psponsor assembleNoamazonRelease lintNoamazonRelease -x :FileCoreLibrary:ndkBuild -x :MediaLib:ndkBuild
)
ver=$(sed -nE 's/^VERSION = "v([0-9]+\.[0-9]+\.[0-9]+)"$/\1/p' "$root/inputs.py")
[[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
shopt -s nullglob
build="$src/Video/build/outputs/apk/noamazon/release"
apks=("$build"/*.apk)
[[ ${#apks[@]} == 2 ]]
for abi in armeabi-v7a arm64-v8a; do
    bin=("$build"/*-"$abi"-*unsigned.apk)
    [[ ${#bin[@]} == 1 ]]
    apk="$out/NOVA-Zoom-v$ver-$abi-unsigned.apk"
    "$sdk/build-tools/37.0.0/zipalign" -P 16 -f 4 "${bin[0]}" "$apk"
    "$sdk/build-tools/37.0.0/zipalign" -c -P 16 4 "$apk"
    "$sdk/build-tools/37.0.0/aapt" dump badging "$apk" > "$out/badging-$abi.txt"
    grep -Fq "package: name='org.courville.nova.zoom.next'" "$out/badging-$abi.txt"
    grep -Fq "versionName='$ver-" "$out/badging-$abi.txt"
    code=$(sed -nE "s/^package:.*versionCode='([0-9]+)'.*/\1/p" "$out/badging-$abi.txt")
    (( code > 2677682 ))
    [[ -z ${previous_abi_code:-} || "$code" == "$previous_abi_code" ]]
    previous_abi_code=$code
    grep -Fq 'leanback-launchable-activity:' "$out/badging-$abi.txt"
    grep -Fxq "native-code: '$abi' " "$out/badging-$abi.txt" || grep -Fxq "native-code: '$abi'" "$out/badging-$abi.txt"
    ! grep -Eq '^(application-debuggable|split:)' "$out/badging-$abi.txt"
    python3 "$root/inputs.py" verify-startup "$apk" "$sdk/build-tools/37.0.0/aapt"
    python3 "$root/inputs.py" verify "$src" "$apk" "$abi"
done
(cd "$out"; sha256sum *.apk > SHA256SUMS)

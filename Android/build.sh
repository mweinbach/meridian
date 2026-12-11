#!/usr/bin/env bash
# Build one installable, debug-signed APK. Requires the configured Swift Android
# SDK, Android SDK platform 36, build-tools 36.0.0, JDK, and zip. No Gradle/JNI.
# Project directories and manifests get their own launcher name and application ID.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    echo "Usage: $0 [arm64-v8a|x86_64] [PROJECT|SCENE] [OUTPUT.apk] [--max-texture PIXELS]"
    echo "PROJECT is a directory or Meridian.project.json. Set MERIDIAN_ANDROID_APP_ID to override its generated ID."
}
abi=${1:-arm64-v8a}
case "$abi" in
    arm64-v8a) arch=aarch64 ;;
    x86_64) arch=x86_64 ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
input=${2:-}
if [[ -d $input ]]; then input="${input%/}/Meridian.project.json"; fi
if [[ -n $input && ! -f $input ]]; then echo "No project or scene at $input" >&2; exit 2; fi
shift "$(( $# < 2 ? $# : 2 ))"
apk=
if (( $# )) && [[ $1 != --* ]]; then apk=$1; shift; fi
if (( $# )) && [[ $# != 2 || $1 != --max-texture || ! ${2:-} =~ ^[1-9][0-9]*$ || -z $input ]]; then
    usage >&2
    exit 2
fi
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:?Set ANDROID_HOME to the Android SDK}}
tools="$sdk/build-tools/${ANDROID_BUILD_TOOLS:-36.0.0}"
if [[ -n ${JAVA_HOME:-} ]]; then export PATH="$JAVA_HOME/bin:$PATH"; fi

swift=(swiftly run +6.3.3 swift)
swift_sdk=swift-6.3.3-RELEASE_android
triple=$arch-unknown-linux-android28
config=$("${swift[@]}" sdk configure "$swift_sdk" "$triple" --show-configuration)
sysroot=$(sed -n 's/^sdkRootPath: //p' <<<"$config")
resources=$(sed -n 's/^swiftResourcesPath: //p' <<<"$config")
if [[ ! -d $sysroot/usr/include || ! -d $resources/android ]]; then
    echo 'Configure the Swift Android SDK with its scripts/setup-android-sdk.sh first.' >&2
    exit 1
fi
# Prefer the NDK selected by setup-android-sdk.sh, even if the shell points at
# a newer one. A copied (rather than linked) sysroot needs ANDROID_NDK_HOME.
include=$(cd "$sysroot/usr/include" && pwd -P)
case "$include" in
    */toolchains/llvm/prebuilt/*) ndk=${include%/toolchains/llvm/prebuilt/*} ;;
    *) ndk=${ANDROID_NDK_HOME:?Set ANDROID_NDK_HOME to the matching NDK} ;;
esac
bins=("$ndk"/toolchains/llvm/prebuilt/*/bin)
llvm=${bins[0]}
out="$PWD/.build/android"
mkdir -p "$out"
stage=$(mktemp -d "$out/package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
manifest=Android/AndroidManifest.xml
if [[ ${input##*/} == Meridian.project.json ]]; then
    manifest="$stage/AndroidManifest.xml"
    package=$(swift Android/ProjectManifest.swift "$input" "$manifest")
    apk=${apk:-$out/$package-$abi.apk}
fi

# Match the exact target; this SDK shares a single artifact ID across all ABIs and API levels.
build=("${swift[@]}" build --scratch-path "$out/swiftpm" --swift-sdk "$triple"
       -j 4 -Xswiftc -num-threads -Xswiftc 4 -c release --product MeridianAndroid
       -Xcc "-I$ndk/sources/android/native_app_glue")
"${build[@]}"
bin=$("${build[@]}" --show-bin-path)
libs="$stage/lib/$abi"
mkdir -p "$libs"

# Resolve only the Swift runtime libraries actually required by this product.
# Android system libraries are represented by stubs under the API directory;
# libc++_shared is not a system library and must ship in the APK.
platform="$sysroot/usr/lib/$arch-linux-android"
package_library() {
    local path=$1 dest="$libs/${1##*/}" needed lib
    if [[ -f $dest ]]; then return; fi
    "$llvm/llvm-strip" --strip-unneeded -o "$dest" "$path"
    needed=$("$llvm/llvm-readelf" -d "$path" | awk '/\(NEEDED\)/ { print substr($NF, 2, length($NF)-2) }')
    for lib in $needed; do
        if [[ -f $resources/android/$lib ]]; then
            package_library "$resources/android/$lib"
        elif [[ $lib == libc++_shared.so ]]; then
            package_library "$platform/$lib"
        elif [[ ! -f $platform/28/$lib ]]; then
            echo "Unresolved Android dependency of $path: $lib" >&2
            exit 1
        fi
    done
}
package_library "$bin/libMeridianAndroid.so"
if ! "$llvm/llvm-nm" -D --defined-only "$libs/libMeridianAndroid.so" | grep ' T ANativeActivity_onCreate$' >/dev/null; then
    echo 'Missing NativeActivity entry point' >&2
    exit 1
fi

link=("$tools/aapt2" link -I "$sdk/platforms/android-36/android.jar" --manifest "$manifest" -o "$stage/base.apk")
if [[ ${input##*/} == Meridian.project.json && -f $(dirname "$input")/Icon.png ]]; then
    mkdir -p "$stage/res/drawable-nodpi"
    cp "$(dirname "$input")/Icon.png" "$stage/res/drawable-nodpi/game_icon.png"
    "$tools/aapt2" compile --dir "$stage/res" -o "$stage/drawables.zip"
    link+=("$stage/drawables.zip")
fi
"${link[@]}"
entries=("lib/$abi")
if [[ -n $input ]]; then
    swift run -j 4 -c release meridian bundle "$input" "$stage/assets" "$@"
    if [[ ${input##*/} == Meridian.project.json && -f $(dirname "$input")/CREDITS.md ]]; then
        cp "$(dirname "$input")/CREDITS.md" "$stage/assets/CREDITS.md"
    fi
    entries+=(assets)
fi
(cd "$stage" && zip -q -r -0 base.apk "${entries[@]}")
"$tools/zipalign" -P 16 4 "$stage/base.apk" "$stage/aligned.apk"
key="$out/debug.keystore"
if [[ ! -f $key ]]; then
    keytool -genkeypair -keystore "$key" -storepass android -keypass android -alias androiddebugkey \
        -keyalg RSA -keysize 2048 -validity 10000 -dname 'CN=Android Debug,O=Android,C=US'
fi
apk="${apk:-$out/Meridian-$abi.apk}"
mkdir -p "$(dirname "$apk")"
"$tools/apksigner" sign --ks "$key" --ks-pass pass:android --ks-key-alias androiddebugkey \
    --out "$apk" "$stage/aligned.apk"
"$tools/apksigner" verify "$apk"
"$tools/zipalign" -c -P 16 4 "$apk"
printf 'Signed APK: %s\n' "$apk"

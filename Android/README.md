# Android NativeActivity

From the repository root, pass a project folder or its `Meridian.project.json`
to build the configured entry scene. For example, this creates a debug-signed
arm64 APK with smaller textures for mobile GPUs.

```sh
Android/build.sh arm64-v8a Examples/Breakwater dist/Breakwater-arm64-v8a.apk --max-texture 512
```

The launcher label comes from the project name. Breakwater gets the application
ID `org.meridian.games.breakwater`, so it can coexist with the generic player.
Set `MERIDIAN_ANDROID_APP_ID` to keep a stable ID across renames, distinguish
projects with the same normalized name, or supply an ID for a non-Latin name.
With no output path, the APK goes under `.build/android/`.

Passing a standalone scene keeps the original `org.meridian.engine` identity.
For example, this packages Stormwatch in the build directory.

```sh
Android/build.sh arm64-v8a Examples/stormwatch.scene.json .build/android/Stormwatch.apk
```

The optional texture limit applies to supported surface maps and the height
of 2:1 skies in the staged copy. Omitting it preserves source assets. The
NativeActivity extracts packaged resources into private storage for import,
then removes them. Allow space for that temporary copy. Large activity saves
use one private file and a small reference in the Android state bundle.
If that file has gone missing or been replaced, the packaged level still opens.

The build uses Swiftly with Swift 6.3.3 and its configured Swift Android SDK
and NDK, a host Swift toolchain, `ANDROID_HOME` with platform 36 and build-tools
36.0.0, a JDK, and `zip`. The script verifies the native entry point, APK
signature and ZIP alignment. Test launch, GLES rendering, audio, input and
activity recreation separately on target hardware.

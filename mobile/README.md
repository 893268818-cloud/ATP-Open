# ATP for Android and iPadOS

The mobile apps bundle the ATP catalog UI and connect to the online source from the device. No desktop ATP process is required. Both apps support recommendations, catalog filters, search and suggestions, episode details, local playback history, and manual or automatic line selection. The Sources screen also opens an HTTPS video address or a local video file supported by the device player.

When an episode has matching lines, ATP races up to four of them and chooses the first to load video data. It gives the race 6.5 seconds, then tries the originally selected line if the race has no winner. A manual line selection plays that line immediately. Playback progress is kept on the current device.

## Shared preparation

From this directory, using Node.js 22 or later:

```sh
npm ci
npm test
npm run sync
```

`npm run sync` regenerates each platform's bundled copy of the web assets from `server/static` and `mobile/src`.

## Android

Build with JDK 21 and Android SDK Platform 36. Set `JAVA_HOME` and `ANDROID_HOME` to their installation directories. On Windows, use a checkout path with ASCII characters for Gradle.

```powershell
cd android
.\gradlew.bat assembleDebug
```

The test package is `android/app/build/outputs/apk/debug/app-debug.apk`. To publish or produce packages that can be upgraded across machines, use a release signing key instead of the Android debug key.

## iPadOS

Open `ios/App/App.xcodeproj` in Xcode on macOS. Select the `App` scheme and an iPad running iPadOS 16 or later. To build an unsigned iPad simulator app:

```sh
xcodebuild -project ios/App/App.xcodeproj -scheme App \
  -configuration Release -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath ios/DerivedData CODE_SIGNING_ALLOWED=NO build
```

The **Build iPadOS simulator** workflow in GitHub Actions runs the same build on a hosted Mac when manually started. An iPad simulator build is for Xcode's simulator. For installation on a physical iPad, the device build needs Apple signing and a supported distribution route such as TestFlight.

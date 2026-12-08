# ATP for iPadOS development

Run `npm ci`, `npm run build`, and `npx cap sync ios` from the `mobile` directory.

Open `ios/App/App.xcodeproj` in Xcode on macOS and select the `App` scheme. The project targets iPadOS 16 or later. To build an unsigned app for the Xcode simulator, run this command from `mobile`.

```sh
xcodebuild -project ios/App/App.xcodeproj -scheme App \
  -configuration Release -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath ios/DerivedData CODE_SIGNING_ALLOWED=NO build
```

The **Build iPadOS simulator** GitHub Actions workflow runs the same simulator build on a hosted Mac. Installing on a physical iPad requires a device build with Apple signing and a supported distribution route such as TestFlight.

# Betternotes

Betternotes is a free handwritten note-taking app for iPad, iPhone and Mac, without subscriptions, accounts or a
server of its own. It is on the [App Store](https://apps.apple.com/app/id6836231051) for all three. This repository holds its source code under the Mozilla Public License 2.0.

## What is here

- `App/`: the app (Swift 6, SwiftUI and UIKit, with its own Metal ink engine). One target, `Nib` (the project's
  codename), builds for iPad, iPhone and the Mac through Mac Catalyst. Minimum OS 26.
- `NibKit/`: a Swift package with the notebook format, storage, rendering, ink, search and editing logic. It builds
  and tests on a Mac without a simulator.
- `Widgets/`, `Share/`, `QuickLook/`: the Home Screen widgets, the share extension and the Finder and Files previews.
- `Vendor/SwiftMath/`: math typesetting for Markdown notes, vendored (see its `VENDORED.md`).
- `docs/FORMAT.md`: the notebook file format, so your notes stay readable without the app.

Each release of the app is published here as one commit. Development happens elsewhere, so this repository has no
history before that commit.

## Not in this repository

- The importer for backups from other note apps. Builds from this repository leave it out: the import screens stay,
  and they refuse picked files with a message (`App/Library/ImportEngine+Unavailable.swift`).

## Building

You need a Mac with Xcode 27.2 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen). No Apple account,
signing identity or secret is needed for the simulator.

```sh
brew install xcodegen
xcodegen generate                       # creates Nib.xcodeproj from project.yml
xcodebuild -project Nib.xcodeproj -scheme Nib -configuration Debug \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
cd NibKit && swift test                 # the package's tests, on the Mac
```

Or open `Nib.xcodeproj` in Xcode and run the `Nib` scheme on an iPad simulator.

Notebooks stay on the device in these builds. iCloud Drive storage needs your own Apple Developer team and iCloud
container: copy `Config/iCloud.xcconfig.example` to `Config/iCloud.xcconfig`, fill in your values, and set your team
in `project.yml`.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Security issues: [SECURITY.md](SECURITY.md).

## License

[Mozilla Public License 2.0](LICENSE). Third-party code and fonts keep their own licences; see [NOTICE](NOTICE).

Product names are trademarks of their owners. Betternotes is not affiliated with or endorsed by any company named in
this repository.

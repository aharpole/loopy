<img src="Resources/Loopy.png" width="128" alt="Loopy icon">

# Loopy

Loopy is a small, native macOS SwiftUI app for turning a video moment into a looping GIF.

[Download Loopy for Mac](https://github.com/aharpole/loopy/releases/latest) · macOS 13 or later · Apple silicon and Intel

Unzip the download and drag Loopy into Applications. Choose **Loopy → Check for Updates…** to check manually. Sparkle asks before enabling automatic checks.

Loopy is free and open source under the [MIT license](LICENSE). See [Releasing](RELEASING.md) for distribution instructions.

## Build and run

Requires macOS 13 or later and Xcode 26 or later for Icon Composer support. The build script will find the standard Xcode install even when Command Line Tools are selected globally; set `DEVELOPER_DIR` if Xcode is installed somewhere nonstandard.

```sh
script/build-app.sh          # builds build/Loopy.app
open build/Loopy.app
```

You can also build just the SwiftPM executable with `swift build` (or `swift build -c release`).
That direct SwiftPM command requires Xcode to be selected as the active developer directory. Open `Package.swift` in Xcode to build and run from the IDE.

## Use

1. Choose a video or drop it onto the window.
2. Drag the lime timeline handles to set the in/out points.
3. Choose **Make my GIF**. Loopy selects a frame rate and maximum image size based on the selected duration, favoring smoothness and detail for short clips and a smaller file for longer ones.
4. Drag the animated preview into another app, or click **Export GIF** to save it.

Video processing and GIF generation are performed locally using AVFoundation and Image I/O.

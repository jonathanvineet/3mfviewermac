# 3MF Viewer: Quick Look for .3mf on macOS

macOS has no built-in preview for 3MF files. This adds one: select any `.3mf` in Finder and press **Space** to get an interactive 3D view. Finder icons show the model too.

- Works with 3MF files from Bambu Studio, Orca Slicer, PrusaSlicer, Cura and others. It handles multi-part production files and multiple plates.
- Uses filament colours from Bambu Studio and Orca Slicer, plus colours stored in the 3MF itself.
- Shows the slicer's plate picture instantly, then swaps in the 3D model. It loads about 2 million triangles in about 3 seconds.
- Shows the model size in mm and the triangle count.
- Universal (Apple Silicon and Intel), macOS 12 or later. Native Swift and SceneKit, no dependencies.

## Install

```sh
brew install --cask jonathanvineet/tap/3mf-viewer
```

Then select any `.3mf` file in Finder and press Space.

No preview? Turn on **3MF Viewer** in System Settings → General → Login Items & Extensions → Quick Look, then relaunch Finder.

Uninstall: `brew uninstall --cask 3mf-viewer`

## Build from source

Requires Xcode command-line tools (Swift 5.9 or later). No Xcode project is needed.

```sh
./build.sh install   # build for this Mac and install to /Applications
./release.sh 1.1     # universal release zip + Homebrew cask in dist/
```

### Publishing a release

1. `./release.sh <version>` builds `dist/3MF-Viewer-<version>.zip` and `dist/3mf-viewer.rb`.
2. Create a GitHub release tagged `v<version>` and attach the zip.
3. Copy `dist/3mf-viewer.rb` to `Casks/3mf-viewer.rb` in [jonathanvineet/homebrew-tap](https://github.com/jonathanvineet/homebrew-tap) and push.

## Layout

| Path | Purpose |
|---|---|
| `Sources/Shared/Zip.swift` | Minimal ZIP reader that maps the file into memory (stored and deflate, ZIP64) |
| `Sources/Shared/ThreeMF.swift` | Fast byte-level 3MF parser: core spec, production extension, materials, slicer metadata |
| `Sources/Shared/SceneFactory.swift` | Builds the SceneKit scene and the shared viewer view |
| `Sources/Preview` | Quick Look preview extension (Space bar) |
| `Sources/Thumbnail` | Quick Look thumbnail extension (Finder icons) |
| `Sources/App` | Host app, which also opens files in a window |

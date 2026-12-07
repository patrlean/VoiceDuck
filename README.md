# VoiceDuck

**English** · [简体中文](README.zh-CN.md)

## Motivation

Voice is a native way to interact with AI. Dictation leaves your MacBook's speaker volume unchanged. VoiceDuck turns it down automatically when you start dictating.

## Usage

- Choose mute, 12.5%, or 25% as the speaker volume limit while speaking.
- VoiceDuck leaves headphone volume alone. If it misidentifies a device, set its type in the current output device menu.
- VoiceDuck reads microphone activity through Core Audio. It does not record or upload audio.

## Build from source

Requires macOS 14.2 or later and the Xcode Command Line Tools. Clone the repository and run these commands from its root.

```sh
build_dir="$(mktemp -d -t voiceduck)"
app="$build_dir/VoiceDuck.app"
mkdir -p "$app/Contents/MacOS"
cp -X Info.plist "$app/Contents/Info.plist"
MACOSX_DEPLOYMENT_TARGET=14.2 xcrun swiftc -O \
  VoiceDuckApp.swift CoreAudioSystem.swift DuckingController.swift OutputKind.swift \
  -o "$app/Contents/MacOS/VoiceDuck"
codesign --force --sign - "$app"
printf '%s\n' "$app"
open "$app"
```

## Test

The routing test uses simulated audio devices to check device classification, switching outputs during a fade, and headphone volume protection.

```sh
mkdir -p build
xcrun swiftc CoreAudioSystem.swift DuckingController.swift OutputKind.swift \
  Tests/CheckOutputRouting.swift -o build/CheckOutputRouting
./build/CheckOutputRouting
```

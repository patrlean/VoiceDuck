# VoiceDuck（语音降音）

[English](README.md) · **简体中文**

## Motivation

我用 AI 写代码时，直接把想做的改动说出来，比敲键盘快得多。我会用豆包输入法、微信输入法，或者基于 Whisper 的工具。但如果 Mac 正在外放，麦克风也会收到扬声器的声音，干扰语音识别。每次开口前先调低音量，说完再调回来，说话省下来的时间又被打断了。

所以我做了 VoiceDuck。它待在 macOS 菜单栏里，检测到麦克风开始使用后，自动压低扬声器音量，等我说完再恢复。我可以接着听原来在播的东西，也可以随时开口给 AI 交代下一步。

## 使用

- 在菜单栏选择静音、12.5% 或 25% 作为语音输入时的音量上限。
- 耳机保持原音量。如果设备识别有误，可以在「当前输出设备」里手动指定输出类型。
- 通过 Core Audio 读取麦克风使用状态，无需录制或上传音频。

## 从源码构建

需要 macOS 14.2 或更新版本，以及 Xcode 命令行工具。克隆仓库后，在项目根目录运行：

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

## 测试

输出路由测试使用模拟音频设备，覆盖设备分类、降音期间切换输出和耳机音量保护。

```sh
mkdir -p build
xcrun swiftc CoreAudioSystem.swift DuckingController.swift OutputKind.swift \
  Tests/CheckOutputRouting.swift -o build/CheckOutputRouting
./build/CheckOutputRouting
```

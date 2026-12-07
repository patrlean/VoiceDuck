# VoiceDuck（语音降音）

[English](README.md) · **简体中文**

## Motivation

语音输入是 AI native 的输入方式。MacBook 外放时，语音输入不会自动降低音量。所以做了个小工具，开口时自动调低外放。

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

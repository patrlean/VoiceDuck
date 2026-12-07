# VoiceDuck（语音降音）

VoiceDuck 是一个 macOS 菜单栏工具。开始语音输入时，它会自动降低扬声器的音量，让正在播放的内容少打扰你。麦克风停用后，音量恢复到原来的水平。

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

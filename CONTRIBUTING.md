# 参与开发

README 只讲怎么用；从源码构建、跑测试这些放这里。

## 从源码构建

```bash
flutter pub get
```

```bash
# Android，按 ABI 拆分
flutter build apk --release --split-per-abi

# 其余平台
flutter build ios --release --no-codesign
flutter build macos --release
flutter build windows --release
flutter build linux --release
flutter build web --release
```

全部平台的发布包由 `.github/workflows/build.yml` 完成，也可以在 Actions 里手动触发并只选一个平台。

Windows 本地打包用 `scripts/package_windows.bat`。直接执行 `flutter build windows` 前先 `chcp 65001`：Flutter 3.50 在 936 代码页下解码子进程输出会崩溃。

在 Mac 上双击 `scripts/package_macos.command` 或执行 `sh scripts/package_macos.sh`，即可把 Apple 芯片版（ARM64）打包到桌面。脚本从 `pubspec.yaml` 读取版本，重新打包成功后会替换同版本的 ARM64 ZIP。

## 检查与测试

```bash
flutter analyze
flutter test
```

`test/` 覆盖播放状态、缓存、会话恢复、窗口行为和主要界面流程。接入真实服务端的联调测试通过 `CROON_SERVER` 环境变量指定地址。

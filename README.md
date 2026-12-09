# 沐声（Croon）

自托管的有声书与音乐播放器。客户端负责听，`croon_server` 负责把你的文件、WebDAV 目录和播客源整理成媒体库，两端同步播放进度。

图标是一枚 C 形的耳朵——声音进来的地方。

## 功能

**播放**
- 有声书按集续播，暂停过久后再听会回退一段，避免听丢上下文
- 自动缓存后续章节，可只在 Wi-Fi 下进行；缓存页显示进度与占用，可单独移除某一集
- 倍速、定时停止、睡眠定时
- 网络音源加载失败时保留本地缓存，不丢进度

**内容**
- 书架、专辑、歌单、收听历史与最近播放
- 书架封面底部显示听书进度，按集数计算
- 播客页内导航，音乐与有声书共用一套播放队列

**桌面端**
- 正常窗口、迷你窗、微缩三种窗口模式
- 自定义关闭行为：每次询问、直接退出、最小化到任务栏
- 任务栏菜单直接退出或切歌

**其它**
- 10 种界面语言：简体中文、繁体中文、英语、西班牙语、印地语、阿拉伯语、法语、葡萄牙语、俄语、日语、德语
- 播放设备来源区分显示（沐声客户端 / VS Code / JetBrains / 未知识别）
- 账号切换与多服务器

## 支持的平台

Android、iOS、macOS、Windows、Linux、Web，以及 HarmonyOS（通过 Flutter OHOS 构建）。

## 下载

在 [Releases](https://github.com/sliencio/croon_client/releases) 里按平台取用。

Android 安装包按 ABI 拆分，请按设备架构选择：

| 文件 | 适用 |
|---|---|
| `croon-client-arm64-v8a.apk` | 绝大多数手机 |
| `croon-client-armeabi-v7a.apk` | 较老的 32 位设备 |
| `croon-client-x86_64.apk` | 模拟器与少数平板 |

> APK 使用测试签名；iOS 的 IPA 未签名，需要自行签名后安装；macOS 应用未公证，首次打开请右键选择「打开」；HarmonyOS 的 HAP 未签名，需在 DevEco Studio 中做设备签名。

## 连接服务端

首次启动填写服务端地址与账号密码。服务端可以是自建的 `croon_server`，也可以是别人分享给你的实例。地址支持带路径前缀，例如 `https://example.com/croon`。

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

构建全部平台的发布包由 `.github/workflows/build.yml` 完成，也可以在 Actions 里手动触发并选择单个平台。

在 Mac 上双击 `scripts/package_macos.command` 或执行 `sh scripts/package_macos.sh`，即可把 Apple 芯片版（ARM64）打包到桌面。脚本从 `pubspec.yaml` 读取版本，重新打包成功后会替换同版本的 ARM64 ZIP。

## 应用内反馈

在「设置 → 更多设置 → 问题反馈」填写问题描述。Android、iOS、macOS 和装有 WebView2 Runtime 的 Windows 可在应用内填写并提交表单，也可以用浏览器打开。客户端自动附带应用版本和平台。反馈由 [沐声反馈表单](https://tally.so/r/RW0VAd) 接收。

自定义构建可以替换默认表单。替换后的 Tally 表单需要配置 `app_version` 和 `platform` 两个隐藏字段。

```bash
flutter run --dart-define=CROON_TALLY_FORM_URL=https://tally.so/r/FORM_ID
```

## 开发

```bash
flutter analyze
flutter test
```

`test/` 覆盖播放状态、缓存、会话恢复、窗口行为和主要界面流程。接入真实服务端的联调测试通过 `CROON_SERVER` 环境变量指定地址。

## 项目结构

```
lib/
  main.dart              应用入口与主界面
  src/
    api.dart             服务端接口
    client_state.dart    播放与账号状态
    audio_cache.dart     音频缓存与预取
    media_controls.dart  系统媒体控制与通知
    desktop_window.dart  桌面窗口模式与关闭行为
    mini_windows.dart    桌面迷你窗
    library_pages.dart   书架、专辑、歌单
    podcast_page.dart    播客
    cache_page.dart      缓存管理
    session_pages.dart   登录与账号
    appearance.dart      主题与外观
    localization.dart    语言解析
    messages.dart        界面文案与翻译
```

## 相关仓库

- [`croon_server`](https://github.com/sliencio/croon_server) — 自托管服务端，含 Web 界面
- [刮削插件下载](https://github.com/sliencio/croon_scraper_releases/releases) — 官方元数据插件
- [`croon_vscode`](https://github.com/sliencio/croon_vscode) — VS Code 客户端

## 命名

沐声，取「沐浴于声」——人泡在声音里，不必盯着屏幕。英文名 Croon 是低声吟唱：一个是被声音包住，一个是有人轻声唱给你听。

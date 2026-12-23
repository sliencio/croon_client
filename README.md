# 沐声（Croon）

[![最新版本](https://img.shields.io/github/v/release/sliencio/croon_client?style=flat-square)](https://github.com/sliencio/croon_client/releases)
![平台](https://img.shields.io/badge/平台-Android%20·%20iOS%20·%20macOS%20·%20Windows%20·%20Linux%20·%20Web%20·%20HarmonyOS-blue?style=flat-square)

**一本书，从上一句继续。**

自托管有声书与音乐播放器。Android、iOS、macOS、Windows、Linux、Web 和 HarmonyOS 用的是同一个账号、同一个库；服务端整理文件，它负责把声音递到耳边——并且记住你在哪一句停下。

<p align="center">
  <img src="docs/library-audiobooks.png" width="300" alt="有声书书架，封面底部带听书进度">
  <img src="docs/library-music.png" width="300" alt="音乐专辑列表">
</p>

## 适合谁

- 通勤、睡前、做家务时在听，需要一个真会把进度记下来的播放器，而不是每次都手动找位置
- 文件在自己手里，想在手机、电脑、浏览器之间随手切换，接着刚才那句往下听
- 用自建服务端，不愿意被会员涨价和曲库下架牵着走

## 功能

**听书**
- 按集续播：中断多久回来都接着听，暂停太久会往回退一小段，免得接不上剧情
- 自动预取后续章节，可限定只在 Wi-Fi 下进行；缓存页看得到进度和占了多少空间，也能一集一集删
- 网络音源加载失败时回落到本地缓存，进度不丢
- 倍速播放、定时停止与睡眠定时

**内容**
- 书架、专辑、歌单、收听历史与最近播放
- 书架封面底部直接显示听书进度，按集数算
- 播客页内导航；音乐、有声书、播客共用一套播放队列

**桌面端**
- 正常窗口、迷你窗、微缩三种窗口模式
- 自定义关闭行为：每次询问、直接退出、最小化到任务栏
- 任务栏菜单直接切歌或退出

**账号与协作**
- 多服务器与账号切换：自建的、别人分享的实例都能连，地址支持 `https://example.com/croon` 这类路径前缀
- 播放记录区分设备来源（沐声客户端 / VS Code / JetBrains / 未识别）

**界面**
- 简体中文、繁体中文、英语、西班牙语、印地语、阿拉伯语、法语、葡萄牙语、俄语、日语、德语

## 支持的平台

Android、iOS、macOS、Windows、Linux、Web，以及 HarmonyOS（Flutter OHOS 构建）。

## 下载

在 [Releases](https://github.com/sliencio/croon_client/releases) 按平台取用。Android 安装包按 ABI 拆分：

| 文件 | 适用 |
|---|---|
| `croon-client-arm64-v8a.apk` | 绝大多数手机 |
| `croon-client-armeabi-v7a.apk` | 较老的 32 位设备 |
| `croon-client-x86_64.apk` | 模拟器与少数平板 |

> 新版 APK 使用固定正式签名，旧测试签名用户请先同步进度、备份本地数据，再卸载旧版安装；iOS 的 IPA 未签名，需要自行签名后安装；macOS 应用未公证，首次打开请右键选择「打开」；HarmonyOS 的 HAP 未签名，需在 DevEco Studio 中做设备签名。

### Windows x64

推荐下载 `Croon-Setup-x64.exe`，默认安装到当前用户的 `%LOCALAPPDATA%\Programs\Croon`。在「设置 → 关于 → 检查更新」下载新版并点击「安装更新」后，客户端会保存播放进度并退出，安装完成后自动启动。首次从便携版迁移时，原解压目录会保留，后续请从开始菜单打开沐声。

如需免安装，请完整解压 `Croon-Windows-x64.zip` 后运行 `croon_client.exe`。继续使用便携版时，请手动下载新版 ZIP。

## 连接服务端

首次启动填写服务端地址与账号密码，服务端可以是自建的 `croon_server`，也可以是别人分享给你的实例。

## 应用内反馈

「设置 → 更多设置 → 问题反馈」可直接填写提交，客户端自动附带应用版本和平台，也可改用浏览器打开。反馈由[沐声反馈表单](https://tally.so/r/RW0VAd)接收；自定义构建可用 `--dart-define=CROON_TALLY_FORM_URL=...` 换掉表单，替换的表单需要 `app_version` 和 `platform` 两个隐藏字段。

## 自行构建

从源码编译、跑测试与本地联调见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 相关仓库

- [`croon_server`](https://github.com/sliencio/croon_server) — 自托管服务端，含 Web 界面
- [刮削插件下载](https://github.com/sliencio/croon_scraper_releases/releases) — 官方元数据插件
- [`croon_vscode`](https://github.com/sliencio/croon_vscode) — VS Code 客户端

## 特别鸣谢

<a href="https://github.com/JI99999"><img src="https://github.com/JI99999.png?size=128" width="64" height="64" alt="JI99999 的 GitHub 头像"></a>

特别感谢 [@JI99999](https://github.com/JI99999)。从日常使用中的细节到新功能的体验，他一直积极提出建议，也花了不少时间参与测试、反馈问题。谢谢你陪着沐声一点点变得更好！

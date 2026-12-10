# 安全说明

## 报告问题

请通过 GitHub 的私密漏洞报告（Security → Advisories → Report a vulnerability）提交，
不要在公开 issue 里贴出可复现的攻击细节。收到后会先确认影响范围，再一起商量修复和披露时间。

## 数据与网络

- 客户端只连接你填写的服务端地址，不向其他服务端发送任何内容。
- 登录令牌与服务器会话保存在系统安全存储里（Windows 凭据管理器 / macOS Keychain / libsecret / Android Keystore），不上传到任何第三方。
- 不含统计和崩溃上报 SDK；应用本身不收集使用数据。
- 「问题反馈」默认打开 `tally.so` 上的表单，只有你主动进入并提交时才会跳转，内容由你自己填写。

## 分发与签名

发布产物都明确未签名或使用测试签名：

| 平台 | 状态 |
|---|---|
| Android APK | 测试签名 |
| iOS IPA | 未签名，需自行注入签名 |
| macOS | 未签名公证，首次打开需右键「打开」或去掉隔离属性 |
| HarmonyOS HAP | 未签名 |

这意味着系统层面无法校验来源。请只从本仓库的 Release 下载，不要使用第三方转存或二次打包的安装包。

## 支持范围

安全问题针对 `main` 分支的最新代码和最新 Release 修复，旧版本不单独回补。
服务端侧的安全说明见 [croon_server/SECURITY.md](https://github.com/sliencio/croon_server/blob/main/SECURITY.md)。

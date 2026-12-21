**中文** | [English](README.md)

# KeeStone

[![Release](https://img.shields.io/github/v/release/lyj404/keestone)](https://github.com/lyj404/keestone/releases/latest)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20macOS%20%7C%20Android-lightgrey)](#安装)

基于 Flutter 的跨平台 KeePass 兼容密码管理器。

<p align="center">
  <img src="assets/images/screenshot.png" width="600" alt="桌面端">
</p>

## 功能

- KDBX 3.x / 4.x 全兼容（读写、合并同步）
- 支持 WebDAV、Git（GitHub、Gitee、GitLab）和 S3 兼容对象存储的云同步
- TOTP、指纹解锁、Key File 双因素认证
- CSV / KDBX 导入导出，兼容 Chrome、1Password、LastPass、Bitwarden 等
- 文件附件、条目历史、自定义字段、标签与分组
- 密码生成器、自动锁定/保存、剪贴板自动清除、过期提醒
- 本地密码健康审计（弱/重复/过期密码，不联网）
- 可选的 Have I Been Pwned 密码泄露检查
- Android 浏览器和应用自动填充，Windows 和 Linux（X11）支持 AutoType 自动输入
- [Chrome / Chromium 浏览器扩展](#浏览器扩展)，支持填充和保存网站账号、复制 TOTP 验证码及生成密码
- 收藏与置顶、条目模板、用户名自动提示
- 系统托盘、键盘快捷键、亮暗主题、中英文

## 安装

请前往[最新稳定版发布页](https://github.com/lyj404/keestone/releases/latest)，按平台和架构下载安装包。发布页提供各安装包的直接下载链接。

| 平台 | 下载 |
| --- | --- |
| Windows | 安装程序（`-setup.exe`）或便携 ZIP，支持 x64 和 ARM64 |
| Debian / Ubuntu | DEB，支持 amd64 和 arm64 |
| 其他 Linux 发行版 | 便携 tar.gz，支持 x64 和 arm64 |
| Arch Linux | `yay -S keestone-bin` 或 `paru -S keestone-bin` |
| macOS | PKG 或 ZIP，支持 Apple Silicon（arm64）和 Intel（x64） |
| Android | APK，支持 arm64-v8a、armeabi-v7a 和 x86_64 |

**Chrome / Chromium 浏览器扩展** · [![最新版扩展（ZIP）](https://img.shields.io/github/v/release/lyj404/keestone-browser-extension?label=ZIP)](https://github.com/lyj404/keestone-browser-extension/releases/latest) · [安装与配对](#浏览器扩展)

macOS 构建在真实设备上的测试有限。欢迎通过
[GitHub Issues](https://github.com/lyj404/keestone/issues) 反馈问题。

### 检查更新

Windows、Linux、macOS 和 Android 用户可在「关于 → 检查更新」查看新版本。
通过安装程序安装的 Windows 版本和 Android 发布版可以在应用内下载并校验匹配的安装包，再确认安装。
其他安装方式可通过发布页下载新版，或使用相应的包管理器更新。

## 从源码构建

使用 Flutter 3.47.x 和 Dart 3.13.x。

```bash
git clone https://github.com/lyj404/keestone
cd keestone
flutter pub get
flutter run -d windows    # 或 linux / macos / android
```

## 技术栈

[Flutter](https://flutter.dev) · [Riverpod](https://pub.dev/packages/flutter_riverpod) · [go_router](https://pub.dev/packages/go_router) · [kpasslib](https://pub.dev/packages/kpasslib) · [WebDAV](https://pub.dev/packages/webdav_client) · [local_auth](https://pub.dev/packages/local_auth)

## 日志

反馈 Bug 时附上日志文件能帮助快速定位。KeeStone 记录 **warning 和 error**
级别的日志，单文件 2 MB 滚动轮转，最多保留 5 代（共 10 MB），超限自动删除
最旧的文件。

日志文件名为 `keestone-error.log`（以及更早的 `.1`–`.4` 代），位置：

| 平台 | 位置 |
| ---- | ---- |
| Windows | `C:\Users\<用户名>\Documents\KeeStone\logs\`¹ |
| Linux | `~/Documents/KeeStone/logs/` |
| macOS | `~/Library/Containers/com.keestone.keestone/Data/Documents/KeeStone/logs/`（应用沙盒内） |
| Android | `/storage/emulated/0/Android/data/com.keestone.keestone/files/KeeStone/logs/` |

¹ 跟随系统的「文档」文件夹，若该文件夹被重定向则路径不同。

**macOS 和 Android** 上路径不易手动访问，可使用
**设置 → 通用 → 导出日志**，将日志保存到指定位置。

## 密码健康

在**工具**、更多菜单或**设置**中打开「密码健康」（桌面端与移动端均可）。常规扫描完全在本地进行。

| 检查项 | 说明 |
| ------ | ---- |
| 空密码 | 条目未设置密码 |
| 弱 / 一般密码 | 强度评分为弱或一般 |
| 重复密码 | 同一密码被两条及以上条目共用 |
| 已过期 | 过期时间已过 |
| 即将过期 | 7 天内过期 |

结果按严重度排序，点击可直接打开条目修改。报告中不会出现明文密码。

可选的「检查泄露」操作在确认后联网查询 Have I Been Pwned 的 Pwned Passwords
服务。查询采用 k-匿名方式：仅发送密码 SHA-1 哈希的前 5 位，完整哈希和明文密码
保留在本机。网络失败会单独提示，不会视为未发现泄露。

## 浏览器扩展

KeeStone 浏览器扩展可将 Chrome 或 Chromium 连接到 Windows、Linux 或 macOS 上的 KeeStone 桌面端。扩展可填充匹配的网站账号、复制 TOTP 验证码和生成密码。

1. 到[扩展最新发布页](https://github.com/lyj404/keestone-browser-extension/releases/latest)下载 ZIP 并解压。打开 `chrome://extensions`，启用「开发者模式」，选择「加载已解压的扩展程序」，选中包含 `manifest.json` 的目录。
2. Windows 安装程序、macOS PKG、Linux DEB 和 AUR 包会注册宿主。ZIP 或 tar.gz 用户请按[原生宿主安装说明](native/keestone-browser-host/README.md)运行内附注册脚本。解锁密码库后，到 KeeStone 的「设置 → 通用」开启「浏览器集成」，在扩展弹窗中输入配对码。
3. 在扩展弹窗开启「为已保存的网站自动填充」，一次性授予 HTTPS 网站访问权限。解锁密码库后，点击网页上的账号框或密码框，从下拉框选择已保存的账号，登录由你提交。

开启「登录成功后询问是否保存」并授予相应访问权限后，可在受支持的 HTTP 或 HTTPS 网站上核对并保存账号。也可以先为当前网站生成密码，在完成登录或注册后保存新账号。桌面端未连接时，可通过兼容的原生宿主从弹窗「启动 KeeStone」，解锁密码库后刷新弹窗。更多操作见[浏览器扩展使用说明](https://github.com/lyj404/keestone-browser-extension/blob/main/README_ZH.md)。

## 自动填充与 AutoType

在 Android 上，先在 KeeStone 设置中启用「自动填充」，再将 KeeStone 选为系统
自动填充服务。解锁数据库后，在支持的应用或浏览器中选择提示的条目。条目的 URL
字段请填写完整地址，例如 `https://example.com/login`；Android 应用包名可写为
`androidapp://com.example.app`。填充时需要设备身份验证，与应用内的生物识别解锁
开关相互独立。

为 Android 应用配置条目的步骤：

1. 找到应用的包名。对于 Google Play 上架的应用，可查看商店页面链接中 `id` 参数的值；
   也可开启手机 USB 调试并连接电脑，运行 `adb shell pm list packages -3`，列出已安装的第三方应用包名。
2. 编辑条目，在 **URL** 字段填写 `androidapp://com.example.app`，将其中的
   `com.example.app` 替换为实际包名。同一条目同时用于网站和应用时，可用分号或换行分隔，
   例如 `https://example.com/login; androidapp://com.example.app`。
3. 保存条目并解锁数据库，打开目标应用的登录页面，点击用户名或密码输入框，选择 KeeStone
   的填充提示并按提示完成身份验证。目标应用需要向 Android 自动填充服务提供登录输入框。

在受支持的 Android 应用中手动选择条目时，可以勾选「记住此应用」，让下次自动填充时
匹配该条目。

Windows 和 Linux（X11）默认可使用 **Ctrl+Alt+A** 选择条目并向先前聚焦的窗口自动输入。
可在「设置 → 通用」修改快捷键，也可为条目自定义 KeePass AutoType 序列。
macOS 和 Wayland 暂不支持 AutoType。

源码中还包含 iOS 凭据提供程序扩展，但需要 Apple Developer 签名和设备配置，
尚不能作为已验证的发布功能使用。详见 [iOS 配置与验证说明](ios/CredentialProvider/README.md)。

## 条目整理

可将条目收藏或置顶，桌面端和移动端均提供收藏视图。新建条目时可选择登录、银行账户、
银行卡、安全笔记、服务器、身份和软件许可证等内置模板。用户名自动提示来自当前数据库，
可在设置中关闭。

## 云同步

在「设置 → 同步」中选择一个同步后端。同一时间只启用一种。

- **WebDAV** — 任意标准服务器（Nextcloud、坚果云等）。
- **Git** — 数据库存储为私密代码片段：GitHub / Gitee 走 Gist，GitLab（含自建）走
  Snippet。无需创建仓库：首次同步自动创建片段，之后的同步都是更新它。需要具备
  Gist/代码片段读写权限的个人访问令牌。
- **S3** — 将 KDBX 文件同步到 AWS S3 或 MinIO 等 S3 兼容服务中的已有存储桶。
  配置端点、区域、存储桶、Access Key ID 和 Secret Access Key。可以指定远程目录和文件名，
  启用路径样式寻址，或为临时凭据填写会话令牌。

上传时如果检测到云端版本已变更，KeeStone 会保留本地修改并提示冲突。可查看冲突后
选择下载云端版本，或用本地版本覆盖云端。上传失败后，可用已保存的本地版本重试。

## 友链

- [LINUX DO 社区](https://linux.do/)

## 开源协议

[Apache License 2.0](LICENSE)

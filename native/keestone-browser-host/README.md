# KeeStone 浏览器原生宿主

原生宿主负责在 Chrome 或 Chromium 扩展与 KeeStone 桌面端之间转发消息。桌面端未连接时，可在[浏览器扩展](https://github.com/lyj404/keestone-browser-extension)弹窗点击「启动 KeeStone」。这个按钮需要支持启动功能的扩展和原生宿主，打开密码库仍需在桌面端解锁。

## 从桌面发布包安装

Windows 安装程序、macOS PKG、Linux DEB 和 AUR 包会随应用安装并注册宿主。便携版解压后，按所用平台运行内附脚本，然后在 KeeStone 的「设置 → 通用 → 浏览器集成」启用并配对。

| 发布包 | 注册命令 |
| --- | --- |
| Windows ZIP | 在解压目录运行 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\register-browser-host.ps1` |
| macOS ZIP | 将应用移到「应用程序」，在终端运行 `sh /Applications/keestone.app/Contents/Resources/register-browser-host.sh` |
| Linux tar.gz | 在解压目录以当前桌面用户运行 `sh ./register-browser-host.sh` |

Windows ZIP 使用同一脚本的 `-Uninstall` 参数撤销注册。macOS ZIP 脚本会把宿主复制到当前用户的浏览器配置目录。Linux tar.gz 脚本直接注册解压目录中的宿主，移动目录后需要重新运行脚本。若之前手动注册过旧宿主，可运行对应便携脚本刷新用户级注册。

Linux tar.gz 用户改用 DEB 或 AUR 包时，请先在原解压目录以同一桌面用户运行 `sh ./register-browser-host.sh --unregister`。Chrome 和 Chromium 会优先读取用户级清单，注销后即可使用系统软件包安装的清单。若原目录已经删除或移动，可从新版解压目录运行 `sh ./register-browser-host.sh --unregister "/原解压目录的绝对路径"`。请沿用注册时的 `XDG_CONFIG_HOME` 和 `CHROME_CONFIG_HOME` 设置。注销只删除与该便携版匹配的用户级清单。

## 构建和注册

在 KeeStone 桌面仓库根目录用 Rust 编译本机宿主。如果已经拿到对应平台的宿主可执行文件，可以直接用 Node.js 20 或更新版本进行注册。

```bash
cargo build --release --locked --manifest-path native/keestone-browser-host/Cargo.toml
```

Windows（PowerShell）

```powershell
node native/keestone-browser-host/native-host.mjs install --binary native/keestone-browser-host/target/release/keestone-browser-host.exe
```

Linux 和 macOS

```bash
node native/keestone-browser-host/native-host.mjs install --binary native/keestone-browser-host/target/release/keestone-browser-host
```

在运行 KeeStone 的同一系统和用户账号下执行注册。默认注册 Chrome 和 Chromium，可用 `--browser chrome` 或 `--browser chromium` 只注册一个浏览器。Windows 在当前用户的注册表中注册。Linux 和 macOS 在浏览器的 `NativeMessagingHosts` 目录注册，使用独立浏览器配置时可以同时指定 `--browser` 和 `--user-data-dir`。

要测试从扩展启动，请使用上面的桌面发布包注册方式。Windows 宿主从同一目录启动 `keestone.exe`，Linux 宿主从同一目录或 `/opt/keestone` 启动应用，macOS 通过应用的 Bundle ID 启动。

Linux 上的 KeeStone 与宿主使用当前用户的 `XDG_RUNTIME_DIR`。Snap 或 Flatpak 浏览器的沙盒可能限制套接字访问或宿主启动。

## 卸载

```text
node native/keestone-browser-host/native-host.mjs uninstall
```

如果安装时指定了 `--browser` 或 `--user-data-dir`，卸载时传入相同参数。

## 开发检查

```bash
cargo test --locked --manifest-path native/keestone-browser-host/Cargo.toml
flutter test test/browser_integration_test.dart
```

将 `KEESTONE_TEST_BROWSER_HOST` 设为已构建的宿主可执行文件的绝对路径，可通过真实宿主验证配对、凭据读取和锁定。Rust 宿主和注册脚本共用本目录的 `extension-id.txt`，其内容需要与浏览器扩展的 ID 一致。

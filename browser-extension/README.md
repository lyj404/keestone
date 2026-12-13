# KeeStone 浏览器扩展

在 Linux 上通过 Chrome 或 Chromium 使用正在运行的 KeeStone。扩展支持按当前站点匹配账号、手动填充登录表单、复制 TOTP 和生成密码。桌面端负责解锁和维护 KDBX。已配对的扩展可以在密码库锁定时生成密码。

## 构建和安装

从仓库根目录运行以下命令。需要 Node.js、npm、Rust、Python 3，以及包含浏览器集成功能的 KeeStone Linux 桌面构建。

```bash
npm --prefix browser-extension ci
npm --prefix browser-extension run build
cargo build --release --locked --manifest-path native/keestone-browser-host/Cargo.toml
python3 browser-extension/scripts/native-host.py install \
  --binary native/keestone-browser-host/target/release/keestone-browser-host
```

1. 打开 Chrome 或 Chromium 的 `chrome://extensions`，启用开发者模式，选择「加载已解压的扩展程序」，选中 `browser-extension/dist`。
2. 启动 KeeStone，打开并解锁密码库。进入「设置 → 通用」，开启「浏览器集成」，创建并复制配对码。
3. 打开扩展弹窗，粘贴配对码并点击「配对」。打开登录页后再次打开弹窗，选择匹配条目并点击「填充」。

主机安装脚本默认注册到 Chrome 和 Chromium 的当前用户配置目录。可用 `--browser chrome` 或 `--browser chromium` 只注册一个浏览器。通过 `--user-data-dir` 启动的独立配置可在注册时传入同一路径和对应的 `--browser`。首版针对原生 Linux 浏览器包，沙盒打包版本需要能访问本机套接字和已安装的主机程序。

## 填充条件

在 KDBX 条目的 URL 字段中保存带 `https://` 的地址，多个地址可用换行或分号分隔。每个地址按主机名和端口独立匹配。国际化域名使用浏览器的 ASCII（Punycode）形式。

填充支持顶层页面中可明确识别、通过 POST 提交给当前站点的登录表单。扩展填入用户名和密码，由用户提交。切换或重载页面后请重新打开弹窗。弹窗的「刷新」可在桌面端解锁或重新启动后恢复连接。

## 卸载

在 KeeStone 中撤销配对，在浏览器中移除扩展，并运行 `python3 browser-extension/scripts/native-host.py uninstall` 删除主机注册及对应的可执行文件。安装时如果指定了 `--browser` 或 `--user-data-dir`，卸载时传入相同参数。

## 自动检查

```bash
npm --prefix browser-extension test
cargo test --locked --manifest-path native/keestone-browser-host/Cargo.toml
flutter test test/browser_integration_test.dart
```

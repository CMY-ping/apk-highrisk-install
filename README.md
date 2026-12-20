# apk-highrisk-install

在 OPPO / 一加 / realme（ColorOS）手机上，通过 USB 安装被系统提示「高风险应用」「发现高危病毒，系统已禁止安装」「暂时无法安装」的 APK 的 Agent Skill。

An Agent Skill that installs APKs blocked by ColorOS / OPPO / OnePlus / realme "high-risk app" install interception over USB (adb).

## 它做什么

一条命令完成整套绕过流程（实测于 ColorOS 16 / Android 16），并支持后续版本覆盖安装：

1. 拉取 APK（电脑路径，或手机上的 `/sdcard/...` 路径）
2. 用**固定调试密钥**重签名（改变 APK 哈希/签名，让系统缓存的「高危」判定对不上；同一把密钥保证以后更新可覆盖安装）
3. 自动打开**飞行模式**（让系统联网检测失败，改走「继续安装」分支）
4. 后台 `adb install -r -d`，同时用 `uiautomator dump` 轮询界面，**自动点击「继续安装」**
5. 安装完成后恢复网络
6. 若已安装的是不同签名版本（如官方原签名），自动识别并提示，可用 `-Uninstall` 卸载旧版后重装

## 安装到你的 Agent

把本仓库放到 Agent 的 skills 目录即可，仓库根目录就是 skill 目录（含 `SKILL.md`）：

```bash
git clone https://github.com/<你的用户名>/apk-highrisk-install.git
# 然后把 apk-highrisk-install 整个文件夹放进 Agent 的 skills 目录
```

支持 `SKILL.md`（YAML frontmatter：`name` + `description`）的 Agent 都能识别，例如 Claude Code、Chatbox 等。

## 手动使用

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "scripts\Install-HighRiskApk.ps1" -ApkPath "<APK路径>"
```

参数：

| 参数 | 说明 |
|---|---|
| `-ApkPath` | 电脑上的 APK 路径，或手机上的路径（以 `/` 开头，如 `/sdcard/Download/QQ/xxx.apk`） |
| `-Serial` | 多设备时指定 adb 序列号 |
| `-SkipResign` | 不重签名（仅当 APK 没被缓存判定时有用） |
| `-Uninstall` | 已安装版本签名不一致时，先卸载旧版再装（会丢失应用数据） |
| `-KeepAirplane` | 安装完不恢复飞行模式 |
| `-ToolsDir` | 工具目录，默认 `%LOCALAPPDATA%\ChatboxApkTools` |

首次运行会自动下载约 100 MB 工具到工具目录（只需一次）：

- [platform-tools (adb)](https://dl.google.com/android/repository/platform-tools-latest-windows.zip)
- [Adoptium JRE 17](https://api.adoptium.net/v3/binary/latest/17/ga/windows/x64/jre/hotspot/normal/eclipse)
- [uber-apk-signer 1.3.0](https://github.com/patrickfav/uber-apk-signer/releases/download/v1.3.0/uber-apk-signer-1.3.0.jar)
- 固定签名密钥：从 uber-apk-signer 内置的 `debug.keystore` 提取到工具目录（别名 `androiddebugkey`，密码 `android`，证书 SHA256 `1e08a903…`），之后每次签名都用它

## 手机端前置条件

1. 设置 → 关于手机 → 连点「版本号」7 次，开启开发者选项
2. 开发者选项 → 打开「USB 调试」和「USB 安装」（OPPO 可能需要登录账号验证）
3. 数据线连电脑，手机弹「允许 USB 调试吗？」点「始终允许」（重启手机后需重新授权）
4. 手机保持解锁

## 原理与实测结论

- 拦截来自系统安装器 + 手机管家（`com.oplus.safecenter`，界面显示为「安全中心」），安装器会查它的 `SafeProvider`，云端判定「高危病毒」后界面只剩「退出安装 / 取消安装」。
- **不要停用** `com.oplus.safecenter` / `com.oplus.appdetail` / `com.coloros.securityguard`：停用后 `SafeProvider` 查不到，安装器会 fail-closed 直接判高危；`pm clear` 也被 OPPO 禁止（`OplusClearDataProtectManager`）。
- 实测有效路径：**重签名**（缓存判定对不上）+ **断网**（云端检测失败）→ 界面变为「联网检测失败，请谨慎安装」+「继续安装」→ 点击即可安装。
- 全新「包名 + 调试签名」+ 飞行模式会弹确认框；同一签名再次安装/更新时系统已放行，不弹框。
- **更新/覆盖安装**：脚本每次用同一把固定调试密钥重签名，新版本与已安装版本签名一致，`adb install -r -d` 直接覆盖安装，**应用数据保留**，无需卸载。
- 首次从官方原签名版迁移时签名不同，adb 报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`，脚本会识别并提示用 `-Uninstall` 或手动卸载旧版后重装。
- App 内自更新 / 手动点官方新版 APK 安装会因签名不同失败，属正常现象——下载新版后用脚本装即可。
- `uiautomator dump` 偶尔报 `null root node returned by UiTestAutomationBridge`，属正常抖动，脚本下一轮会重试。
- 飞行模式可用 `adb shell cmd connectivity airplane-mode enable|disable` 切换，无需手动。

## 注意

- 重签名版用的是固定调试密钥：以后**更新请用本脚本装新版**（同签名可覆盖安装，数据保留）；直接手动装官方新版或 App 内自更新会因签名不同失败，属正常现象。只有从官方原签名版首次迁移时才需 `-Uninstall`（丢数据）。
- 本工具只绕过 OPPO 的安装拦截，**不验证 APK 是否安全**。只对可信来源（官方 GitHub Release 等）的 APK 使用；安装后只给必要权限，不要给无障碍 / 短信 / 通讯录 / 设备管理。

## License

[MIT](LICENSE)

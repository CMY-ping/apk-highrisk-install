---
name: apk-highrisk-install
description: 在 OPPO / 一加 / realme（ColorOS）手机上通过 USB 安装被系统提示「高风险应用」「发现高危病毒，系统已禁止安装」「暂时无法安装」的 APK。当用户要求安装被拦截的 APK、想绕过 ColorOS 安装校验、或提到 adb 安装 / 重签名安装时使用。脚本自动完成：拉取 APK → 调试密钥重签名 → 开飞行模式 → adb 安装 → 自动点击手机上的「继续安装」→ 恢复网络。
---

# APK 高危拦截绕过安装（ColorOS / OPPO / 一加 / realme）

## 背景原理（已实测，ColorOS 16 / Android 16）

- 拦截来自系统安装器 + 手机管家（`com.oplus.safecenter`，界面显示为「安全中心」）。
  安装器会查它的 `SafeProvider`，云端判定「高危病毒」后界面只剩「退出安装 / 取消安装」。
- **不要停用 `com.oplus.safecenter`、`com.oplus.appdetail`、`com.coloros.securityguard`**：
  停用后 `SafeProvider` 查不到，安装器会 fail-closed 直接判高危；恢复后又会读到缓存的判定。
  `pm clear` 也被 OPPO 禁止（`OplusClearDataProtectManager`），清不掉缓存。
- 实测有效的路径：**给 APK 重新签名**（改变哈希/签名，让本地缓存的判定对不上）+ **断网**（飞行模式）。
  系统联网检测失败后只提示「联网检测失败，请谨慎安装」，并给出「继续安装」按钮，点击即可安装。
- 界面必须有人点「继续安装」，脚本用 `uiautomator dump` + `input tap` 自动完成。

## 用法

脚本在本 skill 目录：`scripts/Install-HighRiskApk.ps1`

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill目录>\scripts\Install-HighRiskApk.ps1" -ApkPath "<APK路径>"
```

参数：
- `-ApkPath`：电脑上的 APK 路径，或手机上的路径（以 `/` 开头，如 `/sdcard/Download/QQ/xxx.apk`，脚本会自动 pull）
- `-Serial`：多设备时指定 adb 序列号
- `-SkipResign`：不重签名（仅当 APK 本身没被缓存判定时有用）
- `-KeepAirplane`：安装完不恢复飞行模式
- `-ToolsDir`：工具目录，默认 `%LOCALAPPDATA%\ChatboxApkTools`

首次运行会自动下载到工具目录（约 100 MB，只需一次）：
- platform-tools（adb）：`https://dl.google.com/android/repository/platform-tools-latest-windows.zip`
- 便携 JRE 17：`https://api.adoptium.net/v3/binary/latest/17/ga/windows/x64/jre/hotspot/normal/eclipse`
- uber-apk-signer 1.3.0：`https://github.com/patrickfav/uber-apk-signer/releases/download/v1.3.0/uber-apk-signer-1.3.0.jar`

## 前置条件（手机端）

1. 设置 → 关于手机 → 连点「版本号」7 次，开启开发者选项
2. 开发者选项 → 打开「USB 调试」和「USB 安装」（OPPO 可能需要登录账号验证）
3. 数据线连电脑，手机弹「允许 USB 调试吗？」点「始终允许」
   （如果重启过手机，需要解锁后重新授权）
4. 手机保持解锁状态（安装界面要点按钮）

## 排查

- `unauthorized`：手机上没点允许，或重启后授权失效 → 解锁手机重新允许
- 脚本卡在「无法通过 adb 打开飞行模式」：按提示手动开飞行模式后回车
- 点完「继续安装」仍失败：看手机当前界面截图（`adb exec-out screencap -p` 或 `adb shell screencap` + pull），
  常见是出现了新的确认页（脚本会识别 继续安装 / 仍要安装 / 仍然安装 / 继续 / 忽略风险安装 / 确定安装 / 安装）
- 手机界面显示「联网检测失败」但没有可点按钮：确认 uiautomator dump 正常（部分页面需等 1-2 秒再 dump）
- 安装成功后如果界面停在「安装完成」，不用处理，按 Home 即可

## 实测记录（ColorOS 16 / Android 16 / PHU110）

- 全新「包名 + 调试签名」+ 飞行模式：弹出「联网检测失败，请谨慎安装」+「继续安装」，脚本自动点击后 Success
- 同一签名再次安装 / 更新安装：系统已放行，不弹框，直接 Success
- 原始签名 APK：命中缓存判定，界面只有「退出安装 / 取消安装」，重签名后才能走通
- 实测中 `uiautomator dump` 偶尔报 `null root node returned by UiTestAutomationBridge`，属正常抖动，脚本下一轮会重试
- 飞行模式可用 `adb shell cmd connectivity airplane-mode enable|disable` 切换，无需手动

## 重要提醒（回复用户时必须说明）

- 重签名版用的是调试密钥，**以后官方更新不能直接覆盖安装**，需要先卸载（丢数据）或用本脚本对新版重新签名安装
- 本工具只绕过 OPPO 的安装拦截，**不验证 APK 是否安全**。只对可信来源（官方 GitHub Release 等）的 APK 使用；
  安装后只给必要权限，不要给无障碍 / 短信 / 通讯录 / 设备管理
- 安装完成后把飞行模式恢复、不要停用任何系统安全组件

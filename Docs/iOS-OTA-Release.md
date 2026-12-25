# 小白助手 iOS Ad Hoc OTA 构建、发布与交接指南

本文档记录「小白助手」（`mobile-dive`，Bundle ID：`com.fight.mobiledive`）的**签名规范、豆包密钥配置、Ad Hoc OTA 固定安装链接发布 SOP 及双人共用开发者账号交接避坑要点**。

---

## 1. 应用标识与签名速查

| 项目 | 值 | 说明 |
| :--- | :--- | :--- |
| **App 显示名称** | `小白助手` | 含主 App、本地通道 VPN 扩展、灵动岛/控制中心扩展 |
| **Apple Team ID** | `LGDY87T9R4` | 与「小白工作台」共用同一付费开发者账号 |
| **主 App Bundle ID** | `com.fight.mobiledive` | 主界面、豆包全链路与聊天记录 |
| **本地通道扩展 ID** | `com.fight.mobiledive.route` | Network Extension 本地回环 VPN |
| **灵动岛与控制中心 ID** | `com.fight.mobiledive.widget` | ActivityKit 实时活动 + ControlWidget |
| **分发方式** | `Ad Hoc`（`release-testing`） | 仅限 Team `LGDY87T9R4` 已登记 UDID 的 iPhone，Safari 直接覆盖升级 |
| **OTA 发布脚本** | `scripts/ota/publish-ota.sh` | 单线程 Archive → Ad Hoc 导出 → 3 包签名/UDID 校验 → 上传并公网复核 |

---

## 2. 新电脑 / 接手开发者首次准备（5 分钟）

### 2.1 登录 Apple 开发者账号（严禁吊销证书）
1. 在 Mac 打开 **Xcode → Settings → Accounts**，登录 Team `LGDY87T9R4` 对应的 Apple 开发者账号（网页登录不能代替 Xcode 登录）。
2. `iOS/project.yml` 已开启 `CODE_SIGN_STYLE: Automatic` 与 `DEVELOPMENT_TEAM: LGDY87T9R4`，Xcode 会自动拉取并管理 3 个 Target 的 Ad Hoc 描述文件。
3. **⚠️ 绝对红线：严禁手动吊销（Revoke）现有 `Apple Distribution` 证书**！单个付费账号最多并存 3 张分发证书，吊销会导致另一台 Mac 打包失效；若已满 3 张，从主开发机钥匙串导出 `.p12` 导入即可。

### 2.2 配置本地豆包密钥（Git 已忽略，绝不提交）
在仓库内创建 `iOS/LocalSecrets.xcconfig.local`（已被 `.gitignore` 忽略），填入火山引擎方舟与语音密钥：

```xcconfig
VOLC_ARK_API_KEY = <你的火山方舟 API Key>
VOLC_SPEECH_API_KEY = <你的豆包语音 v3 API Key>
VOLC_SPEECH_APP_ID = <你的豆包语音 App ID>
VOLC_SPEECH_SPEAKER = zh_female_vv_uranus_bigtts
```

> 说明：打包时脚本会自动通过 `-xcconfig iOS/LocalSecrets.xcconfig.local` 将密钥打进安装包，两部手机安装后开箱即用、无需手动输入密钥。

### 2.3 配置私有 OTA 发布环境（Git 已忽略，绝不提交）
1. 确保本机 `~/.ssh/config` 已配置可免密访问托管服务器的 SSH 别名（与「小白工作台」复用同一台服务器，例如 `xiaobai-hub-prod`）。
2. 复制模板并填写私有固定随机通道与需校验的两台 iPhone UDID：
   ```bash
   cp scripts/ota/release.env.example .ota-release.env
   ```
   > **隔离红线**：`OTA_CHANNEL_PATH` 必须使用小白助手专属的独立长随机路径（例如 `ota-xb-assistant-xxxxxxxx`），严禁覆盖小白工作台的 `/ios-ota.html`、`/app.html` 或 `var/config.json`。

### 2.4 首次准备底层引擎与依赖（仅首次或 Rust 引擎变动时需要）
发布脚本检测到缺少 `build/TestFlight/src/libroamrun_device.a` 或 `WebRTC.xcframework` 时会自动执行 `make prepare`；也可手动先执行一次：

```bash
make prepare
make test
```

---

## 3. 日常一键发布 OTA 更新 SOP

1. **完成代码修改并通过单测**：
   ```bash
   make test
   ```
2. **提交并推送到 `origin/main`**（发布脚本强制要求工作区干净且本地 `HEAD == origin/main`）：
   ```bash
   git push origin main
   ```
3. **一键打包、校验并发布到固定 OTA 链接**：
   ```bash
   # 可选：通过 OTA_RELEASE_NOTES 自定义展示在安装页的更新说明
   scripts/ota/publish-ota.sh
   ```
4. 脚本会自动完成以下全部动作并在结尾打印**固定安装页链接**与 **SHA-256**：
   - 同步源码并用 `xcodegen` 生成最新工程；
   - 单线程（`-jobs 1`）执行 `Release` Archive（自动生成递增构建号 `yyyyMMddHHmm`）；
   - 以 `release-testing`（Ad Hoc）方式重签导出 `.ipa`；
   - 解包严格校验 **主 App + 本地通道扩展 + 灵动岛扩展** 3 个包：
     - `codesign --verify --deep --strict` 通过；
     - `get-task-allow` 为 `false`（确认为正式 Ad Hoc 分发包，而非开发版）；
     - 3 份 `embedded.mobileprovision` 均包含 `.ota-release.env` 中配置的全部目标 iPhone UDID；
   - 生成 `index.html`、`manifest.plist`（带 `?v=<build>` 防 iOS 缓存）、57/512 图标与 `release.json`；
   - 上传至服务器独立目录并校验远端 SHA-256 及公网 HTTPS `200` 可下载。

---

## 4. 两部 iPhone 安装与日常覆盖注意事项

1. **使用系统 Safari 打开固定链接**：微信 / QQ 内置浏览器会拦截 `itms-services://` 协议，需点右上角 `···` →「在默认浏览器（Safari）中打开」，再点蓝色「Safari 一键安装 / 覆盖升级」按钮，确认弹窗后回桌面查看进度。
2. **首次从 USB 开发版切到 Ad Hoc 直装版**：
   - 因为签名类型从 `Apple Development` 切换为 `Apple Distribution`，**首次**覆盖若出现桌面灰标或转圈无法安装，只需卸载一次旧开发版再点 OTA 链接安装即可；
   - **从第二次起**每次发布新版均可在 Safari 直接一键覆盖升级，**保留全部聊天记录、模型偏好和本机配对**。
3. **新增 / 更换测试 iPhone 时**：
   - 登录 [Apple Developer → Devices](https://developer.apple.com/account/resources/devices/list)（Team `LGDY87T9R4`）录入新机 UDID；
   - 将新 UDID 加入 `.ota-release.env` 的 `OTA_REQUIRED_UDIDS`，重新运行 `scripts/ota/publish-ota.sh` 即可（Xcode `-allowProvisioningUpdates` 会自动刷新 3 份 Ad Hoc 描述文件）。
4. **开启开发者模式**：每台首次使用小白助手的 iPhone 需在系统「设置 → 隐私与安全性 → 开发者模式」保持开启，并完成一次本机 Wi-Fi 配对。
5. **科学上网代理共存与户外 5G 启动**：详见 [本地通道 VPN、代理共存与蜂窝网络使用指南](VPN-And-Network-Guide.md)。

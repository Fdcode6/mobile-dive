#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
config_file="${OTA_CONFIG_FILE:-$repo_root/.ota-release.env}"

fail() {
    printf 'OTA 发布失败：%s\n' "$1" >&2
    exit 1
}

for cmd in git xcodebuild xcodegen security plutil ditto unzip shasum ssh scp curl python3 codesign sips rsync; do
    command -v "$cmd" >/dev/null 2>&1 || fail "缺少依赖命令：$cmd"
done

[[ -f "$config_file" ]] || fail "缺少私有配置 $config_file，请先复制 scripts/ota/release.env.example 为 .ota-release.env 并填写"
# shellcheck disable=SC1090
source "$config_file"

: "${OTA_SSH_HOST:?缺少 OTA_SSH_HOST}"
: "${OTA_REMOTE_WEB_ROOT:?缺少 OTA_REMOTE_WEB_ROOT}"
: "${OTA_PUBLIC_BASE_URL:?缺少 OTA_PUBLIC_BASE_URL}"
: "${OTA_CHANNEL_PATH:?缺少 OTA_CHANNEL_PATH}"
: "${OTA_TEAM_ID:?缺少 OTA_TEAM_ID}"
: "${OTA_REQUIRED_UDIDS:?缺少 OTA_REQUIRED_UDIDS}"

[[ "$OTA_SSH_HOST" =~ ^[A-Za-z0-9._-]+$ ]] || fail "OTA_SSH_HOST 含非法字符"
[[ "$OTA_REMOTE_WEB_ROOT" =~ ^/[A-Za-z0-9._/-]+$ ]] || fail "OTA_REMOTE_WEB_ROOT 必须是绝对路径"
[[ "$OTA_PUBLIC_BASE_URL" =~ ^https://[A-Za-z0-9._:-]+$ ]] || fail "OTA_PUBLIC_BASE_URL 必须是无尾部斜杠的 HTTPS 域名"
[[ "$OTA_CHANNEL_PATH" =~ ^[A-Za-z0-9._-]{16,}$ ]] || fail "OTA_CHANNEL_PATH 必须是至少 16 位的安全随机路径"
[[ "$OTA_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || fail "OTA_TEAM_ID 格式不正确"

cd "$repo_root"

mkdir -p "$repo_root/.ota-build"
lock_dir="$repo_root/.ota-build/.lock"
mkdir "$lock_dir" 2>/dev/null || fail "已有 OTA 构建或发布任务正在运行（$lock_dir）"
trap 'rmdir "$lock_dir" 2>/dev/null || true' EXIT

if [[ "${OTA_ALLOW_DIRTY:-0}" != "1" ]]; then
    # 忽略本地敏感文档 Docs/Doubao-Plan.md（如果存在）
    dirty="$(git status --porcelain | grep -v 'Docs/Doubao-Plan.md' || true)"
    [[ -z "$dirty" ]] || fail "工作区存在未提交改动，请先提交并推送后再发布：\n$dirty"
    branch="$(git branch --show-current)"
    [[ "$branch" == "main" ]] || fail "当前分支是 $branch，正式 OTA 仅允许从 main 分支发布"
    git fetch --quiet origin main
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || fail "本地 HEAD 与 origin/main 不一致，请先 git push origin main"
fi

secrets_xcconfig="$repo_root/iOS/LocalSecrets.xcconfig.local"
if [[ "${OTA_REQUIRE_SECRETS:-1}" == "1" && ! -f "$secrets_xcconfig" ]]; then
    fail "缺少 $secrets_xcconfig（豆包内置密钥配置）；如需无内置密钥打包，请设置 OTA_REQUIRE_SECRETS=0"
fi

source_commit="$(git rev-parse HEAD)"
short_commit="$(git rev-parse --short=7 "$source_commit")"
commit_subject="$(git log -1 --pretty=%s "$source_commit")"
marketing_version="$(awk -F': *' '/MARKETING_VERSION:/ { gsub(/[[:space:]\x27\"]/, "", $2); print $2; exit }' iOS/project.yml)"
[[ -n "$marketing_version" ]] || fail "无法从 iOS/project.yml 读取 MARKETING_VERSION"
build_number="${OTA_BUILD_NUMBER:-$(date '+%Y%m%d%H%M')}"
[[ "$build_number" =~ ^[0-9]{1,18}$ ]] || fail "OTA_BUILD_NUMBER 必须是 1~18 位数字"

release_id="${marketing_version}-${build_number}-${short_commit}"
build_root="$repo_root/.ota-build/$release_id"
archive_path="$build_root/MobileDive.xcarchive"
derived_data="$build_root/DerivedData"
export_path="$build_root/export"
site_path="$build_root/site"
mkdir -p "$build_root" "$export_path" "$site_path"

printf '=== 小白助手 Ad Hoc OTA 发布 ===\n'
printf '版本：%s（Build %s）\n' "$marketing_version" "$build_number"
printf '提交：%s %s\n' "$short_commit" "$commit_subject"

# 1. 确保底层 Rust 库与 WebRTC.xcframework 就绪，并同步最新源码到 build/TestFlight/src
src_dir="$repo_root/build/TestFlight/src"
if [[ ! -f "$src_dir/libroamrun_device.a" || ! -e "$src_dir/WebRTC.xcframework" ]]; then
    printf '首次构建：正在执行 make prepare 准备 WebRTC 与底层引擎…\n'
    make prepare
fi
rsync -a --delete iOS/App/ "$src_dir/App/"
rsync -a --delete iOS/Live/ "$src_dir/Live/"
rsync -a --delete iOS/Shared/ "$src_dir/Shared/"
rsync -a --delete iOS/Route/ "$src_dir/Route/"
cp iOS/Native/*.h "$src_dir/App/"
cp iOS/project.yml iOS/Flight.entitlements "$src_dir/"
(cd "$src_dir" && xcodegen generate >/dev/null)

# 2. 单线程 Release Archive（防止 16GB 内存峰值过高）
xcconfig_args=()
if [[ -f "$secrets_xcconfig" ]]; then
    xcconfig_args=(-xcconfig "$secrets_xcconfig")
fi

printf '开始单线程 Release Archive…\n'
xcodebuild \
    -project "$src_dir/MobileDive.xcodeproj" \
    -scheme MobileDive \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$archive_path" \
    -derivedDataPath "$derived_data" \
    -jobs 1 \
    COMPILER_INDEX_STORE_ENABLE=NO \
    CURRENT_PROJECT_VERSION="$build_number" \
    DEVELOPMENT_TEAM="$OTA_TEAM_ID" \
    "${xcconfig_args[@]}" \
    -allowProvisioningUpdates \
    archive > "$build_root/archive.log" 2>&1 || {
        tail -n 30 "$build_root/archive.log" >&2
        fail "xcodebuild archive 失败，详见 $build_root/archive.log"
    }

# 3. 导出 Ad Hoc (release-testing) IPA
cat > "$build_root/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>destination</key><string>export</string>
<key>method</key><string>release-testing</string>
<key>signingStyle</key><string>automatic</string>
<key>teamID</key><string>${OTA_TEAM_ID}</string>
<key>stripSwiftSymbols</key><true/>
<key>thinning</key><string>&lt;none&gt;</string>
</dict></plist>
EOF

printf '正在以 Ad Hoc（release-testing）方式导出 IPA…\n'
xcodebuild \
    -exportArchive \
    -archivePath "$archive_path" \
    -exportPath "$export_path" \
    -exportOptionsPlist "$build_root/ExportOptions.plist" \
    -allowProvisioningUpdates > "$build_root/export.log" 2>&1 || {
        tail -n 30 "$build_root/export.log" >&2
        fail "xcodebuild -exportArchive 失败，详见 $build_root/export.log"
    }

ipa_source="$(find "$export_path" -maxdepth 1 -type f -name '*.ipa' -print -quit)"
[[ -n "$ipa_source" ]] || fail "导出目录中未找到 .ipa 文件"
ipa_versioned="xiaobai-assistant-${marketing_version}-${build_number}-${short_commit}.ipa"
cp "$ipa_source" "$site_path/$ipa_versioned"
cp "$ipa_source" "$site_path/xiaobai-assistant-adhoc.ipa"

# 4. 严格校验主 App + VPN 扩展 + 灵动岛扩展 3 个包的签名、Ad Hoc 属性及两台目标设备 UDID
validation_dir="$build_root/validation"
rm -rf "$validation_dir"
mkdir -p "$validation_dir"
ditto -x -k "$site_path/$ipa_versioned" "$validation_dir"
app_path="$validation_dir/Payload/MobileDive.app"
[[ -d "$app_path" ]] || fail "IPA 中缺少 Payload/MobileDive.app"

codesign --verify --deep --strict "$app_path" || fail "IPA 深度代码签名校验失败"

expiration_date="$(python3 - "$app_path" "$OTA_TEAM_ID" "$OTA_REQUIRED_UDIDS" "$marketing_version" "$build_number" <<'PY'
import plistlib, subprocess, sys
from pathlib import Path

app_path = Path(sys.argv[1])
team_id = sys.argv[2]
required_udids = [u.strip() for u in sys.argv[3].split(",") if u.strip()]
expected_ver = sys.argv[4]
expected_build = sys.argv[5]

targets = [
    ("主 App", app_path, "com.fight.mobiledive"),
    ("本地通道扩展", app_path / "PlugIns" / "MobileDiveRoute.appex", "com.fight.mobiledive.route"),
    ("灵动岛扩展", app_path / "PlugIns" / "MobileDiveLive.appex", "com.fight.mobiledive.widget"),
]

expirations = []
for label, bundle, expected_bid in targets:
    if not bundle.exists():
        sys.exit(f"缺少内嵌组件：{label} ({bundle})")
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    bid = info.get("CFBundleIdentifier")
    ver = str(info.get("CFBundleShortVersionString", ""))
    bld = str(info.get("CFBundleVersion", ""))
    if bid != expected_bid:
        sys.exit(f"{label} Bundle ID 不匹配：期望 {expected_bid}，实际 {bid}")
    if ver != expected_ver or bld != expected_build:
        sys.exit(f"{label} 版本不匹配：期望 {expected_ver} ({expected_build})，实际 {ver} ({bld})")
    prov = bundle / "embedded.mobileprovision"
    if not prov.exists():
        sys.exit(f"{label} 缺少 embedded.mobileprovision")
    raw_plist = subprocess.check_output(["security", "cms", "-D", "-i", str(prov)], stderr=subprocess.DEVNULL)
    profile = plistlib.loads(raw_plist)
    ent = profile.get("Entitlements", {})
    app_id = ent.get("application-identifier", "")
    if app_id != f"{team_id}.{expected_bid}":
        sys.exit(f"{label} application-identifier 不匹配：{app_id}")
    if ent.get("get-task-allow") is True:
        sys.exit(f"{label} 仍为 Development 签名（get-task-allow=true），非 Ad Hoc 正式分发包")
    devices = set(profile.get("ProvisionedDevices", []))
    missing = [u for u in required_udids if u not in devices]
    if missing:
        sys.exit(f"{label} 描述文件缺少目标设备 UDID：{', '.join(missing)}")
    exp = profile.get("ExpirationDate")
    if exp:
        expirations.append(exp.strftime("%Y-%m-%d"))

print(min(expirations) if expirations else "unknown")
PY
)" || fail "包内签名与多设备 UDID 校验未通过"

ipa_sha256="$(shasum -a 256 "$site_path/$ipa_versioned" | awk '{print $1}')"
ipa_size="$(stat -f '%z' "$site_path/$ipa_versioned")"
ipa_mb="$(python3 -c "print(f'{int($ipa_size)/1024/1024:.1f} MB')")"
device_count="$(python3 -c "print(len([u for u in '$OTA_REQUIRED_UDIDS'.split(',') if u.strip()]))")"

# 5. 生成图标、manifest.plist、安装页 index.html 与 release.json
cp iOS/App/Assets.xcassets/AppIcon.appiconset/Icon.png "$site_path/icon-57.png"
cp iOS/App/Assets.xcassets/AppIcon.appiconset/Icon.png "$site_path/icon-512.png"
sips -z 57 57 "$site_path/icon-57.png" >/dev/null
sips -z 512 512 "$site_path/icon-512.png" >/dev/null

release_url="${OTA_PUBLIC_BASE_URL}/${OTA_CHANNEL_PATH}"
ipa_url="${release_url}/xiaobai-assistant-adhoc.ipa?v=${build_number}"
manifest_url="${release_url}/manifest.plist?v=${build_number}"
encoded_manifest_url="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$manifest_url")"
published_at="$(date '+%Y-%m-%d %H:%M')"
release_notes="${OTA_RELEASE_NOTES:-$commit_subject}"
escaped_notes="$(python3 -c 'import html,sys; print(html.escape(sys.argv[1]))' "$release_notes")"

cat > "$site_path/manifest.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>items</key>
  <array>
    <dict>
      <key>assets</key>
      <array>
        <dict>
          <key>kind</key>
          <string>software-package</string>
          <key>url</key>
          <string>${ipa_url}</string>
        </dict>
        <dict>
          <key>kind</key>
          <string>display-image</string>
          <key>needs-shine</key>
          <false/>
          <key>url</key>
          <string>${release_url}/icon-57.png</string>
        </dict>
        <dict>
          <key>kind</key>
          <string>full-size-image</string>
          <key>needs-shine</key>
          <false/>
          <key>url</key>
          <string>${release_url}/icon-512.png</string>
        </dict>
      </array>
      <key>metadata</key>
      <dict>
        <key>bundle-identifier</key>
        <string>com.fight.mobiledive</string>
        <key>bundle-version</key>
        <string>${marketing_version}</string>
        <key>kind</key>
        <string>software</string>
        <key>platform-identifier</key>
        <string>com.apple.platform.iphoneos</string>
        <key>title</key>
        <string>小白助手</string>
      </dict>
    </dict>
  </array>
</dict>
</plist>
EOF

plutil -lint "$site_path/manifest.plist" >/dev/null

cat > "$site_path/index.html" <<EOF
<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
  <meta name="robots" content="noindex,nofollow">
  <title>小白助手 · iOS 内部直装</title>
  <link rel="apple-touch-icon" sizes="180x180" href="icon-512.png">
  <style>
    :root{color-scheme:light dark;--bg:#ffffff;--card:#f5f6f8;--border:#e6e8ec;--ink:#181a1f;--sub:#6b7280;--blue:#3388ff;--blue-soft:#edf4ff}
    @media(prefers-color-scheme:dark){:root{--bg:#111214;--card:#1d1f24;--border:#2d3038;--ink:#f2f4f7;--sub:#9ca3af;--blue:#3b90ff;--blue-soft:#182a44}}
    *{box-sizing:border-box}
    body{margin:0;font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;background:var(--bg);color:var(--ink)}
    .wx-tip{display:none;background:#181a1f;color:#fff;padding:12px 16px;font-size:13px;line-height:1.5}
    .wx-tip strong{display:block;font-size:14px;margin-bottom:2px}
    main{max-width:460px;margin:0 auto;padding:44px 20px 48px;text-align:center}
    .icon{width:88px;height:88px;border-radius:22px;border:1px solid var(--border);display:block;margin:0 auto}
    h1{margin:16px 0 6px;font-size:24px;letter-spacing:-.02em}
    .badge{display:inline-block;padding:4px 10px;border-radius:999px;background:var(--blue-soft);color:var(--blue);font-size:12px;font-weight:600}
    .card{margin-top:22px;background:var(--card);border:1px solid var(--border);border-radius:20px;padding:18px 18px 20px;text-align:left}
    .meta{font-size:13px;color:var(--sub);line-height:1.7;margin:0}
    .meta b{color:var(--ink);font-weight:600}
    .btn{display:block;margin-top:20px;padding:15px 18px;border-radius:999px;background:var(--blue);color:#fff;text-decoration:none;text-align:center;font-size:16px;font-weight:600}
    .btn:active{opacity:.86}
    ol{margin:18px 0 0;padding-left:18px;font-size:13px;color:var(--sub);line-height:1.75}
    ol li+li{margin-top:6px}
    .foot{margin-top:20px;font-size:11px;color:var(--sub);word-break:break-all;opacity:.85}
  </style>
</head>
<body>
  <div id="wxTip" class="wx-tip">
    <strong>微信 / QQ 内无法直接唤起 iOS 安装</strong>
    请点击右上角 <b>···</b> 选择「在默认浏览器（Safari）中打开」，再点下方蓝色按钮。
  </div>
  <main>
    <img class="icon" src="icon-512.png" alt="小白助手">
    <h1>小白助手</h1>
    <span class="badge">v${marketing_version} (${build_number}) · Ad Hoc 直装</span>
    <section class="card">
      <p class="meta">
        <b>更新内容：</b>${escaped_notes}<br>
        <b>发布时间：</b>${published_at}<br>
        <b>安装包：</b>${ipa_mb} · Git <code>${short_commit}</code><br>
        <b>已核验授权：</b>${device_count} 台主力 iPhone（有效期至 ${expiration_date}）
      </p>
      <a class="btn" href="itms-services://?action=download-manifest&amp;url=${encoded_manifest_url}">Safari 一键安装 / 覆盖升级</a>
      <ol>
        <li>请使用 iPhone 自带 <b>Safari</b> 打开本页，点上方蓝色按钮并在系统弹窗中选「安装」，回桌面查看进度。</li>
        <li>若手机此前装的是 USB 电脑直装开发版，首次切到本直装包时若出现灰标，先卸载旧开发版再点一次安装；之后每次更新均可直接覆盖、保留聊天记录与本机配对。</li>
        <li>保持「设置 → 隐私与安全性 → 开发者模式」处于开启状态即可正常语音控屏。</li>
      </ol>
    </section>
    <p class="foot">SHA-256: ${ipa_sha256}</p>
  </main>
  <script>
    if (/MicroMessenger|QQ\//i.test(navigator.userAgent)) {
      document.getElementById('wxTip').style.display = 'block';
    }
  </script>
</body>
</html>
EOF

cat > "$site_path/release.json" <<EOF
{"app":"小白助手","bundle_id":"com.fight.mobiledive","version":"${marketing_version}","build":"${build_number}","git_commit":"${source_commit}","git_short":"${short_commit}","published_at":"${published_at}","notes":$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1], ensure_ascii=False))' "$release_notes"),"ipa":"${ipa_versioned}","ipa_bytes":${ipa_size},"sha256":"${ipa_sha256}","profile_expiration":"${expiration_date}","verified_device_count":${device_count}}
EOF
python3 -m json.tool "$site_path/release.json" >/dev/null

# 6. 上传到既有 HTTPS 服务器（独立私密随机目录，绝不改动小白工作台的任何文件与 config.json）
remote_dir="${OTA_REMOTE_WEB_ROOT}/${OTA_CHANNEL_PATH}"
remote_tmp="/tmp/xiaobai-assistant-ota-${build_number}"

printf '正在上传至 %s:%s …\n' "$OTA_SSH_HOST" "$remote_dir"
ssh "$OTA_SSH_HOST" "rm -rf '$remote_tmp' && mkdir -p '$remote_tmp'"
scp -q "$site_path/index.html" "$site_path/manifest.plist" "$site_path/release.json" \
    "$site_path/icon-57.png" "$site_path/icon-512.png" \
    "$site_path/xiaobai-assistant-adhoc.ipa" "$site_path/$ipa_versioned" \
    "$OTA_SSH_HOST:$remote_tmp/"

ssh "$OTA_SSH_HOST" "set -eu
  sudo mkdir -p '$remote_dir'
  sudo mv '$remote_tmp/index.html' '$remote_dir/index.html'
  sudo mv '$remote_tmp/manifest.plist' '$remote_dir/manifest.plist'
  sudo mv '$remote_tmp/release.json' '$remote_dir/release.json'
  sudo mv '$remote_tmp/icon-57.png' '$remote_dir/icon-57.png'
  sudo mv '$remote_tmp/icon-512.png' '$remote_dir/icon-512.png'
  sudo mv '$remote_tmp/xiaobai-assistant-adhoc.ipa' '$remote_dir/xiaobai-assistant-adhoc.ipa'
  sudo mv '$remote_tmp/$ipa_versioned' '$remote_dir/$ipa_versioned'
  sudo chown -R www:www '$remote_dir'
  sudo chmod 755 '$remote_dir'
  sudo chmod 644 '$remote_dir/'*
  rm -rf '$remote_tmp'
"

remote_sha="$(ssh "$OTA_SSH_HOST" "sha256sum '$remote_dir/xiaobai-assistant-adhoc.ipa' | awk '{print \$1}'")"
[[ "$remote_sha" == "$ipa_sha256" ]] || fail "服务器 IPA SHA-256 校验不一致"

# 7. 公网 HTTPS 复核
index_url="${release_url}/index.html"
for check_url in "${index_url}" "${manifest_url}" "${ipa_url}"; do
    code="$(curl -s -o /dev/null -w '%{http_code}' -I "$check_url")"
    [[ "${code}" == "200" ]] || fail "公网验收失败（HTTP ${code}）：${check_url}"
done
remote_len="$(curl -sI "$ipa_url" | awk 'BEGIN{IGNORECASE=1}/^content-length:/{gsub(/\r/,"",$2); print $2; exit}')"
[[ "${remote_len}" == "${ipa_size}" ]] || fail "公网 IPA 大小不匹配（本地 ${ipa_size} vs 远端 ${remote_len}）"

# 8. 公网验收全部通过后，回收当次中间构建缓存并仅保留最近 2 版历史归档
rm -rf "$derived_data" "$validation_dir"
python3 - "$repo_root/.ota-build" "$build_root" <<'PY'
import shutil, sys
from pathlib import Path

ota_root = Path(sys.argv[1])
current_dir = Path(sys.argv[2]).resolve()
candidates = [
    p for p in ota_root.iterdir()
    if p.is_dir() and not p.is_symlink() and not p.name.startswith(".")
]
candidates.sort(key=lambda p: p.stat().st_mtime, reverse=True)
kept = 0
for p in candidates:
    if p.resolve() == current_dir or kept < 2:
        kept += 1
        continue
    shutil.rmtree(p, ignore_errors=True)
PY

cat <<EOF

========================================
小白助手 OTA 发布成功！
版本：v${marketing_version}（Build ${build_number}）
Git：${short_commit} ${commit_subject}
大小：${ipa_mb}（${ipa_size} 字节）
SHA-256：${ipa_sha256}
已核验授权设备：${device_count} 台（3 个组件签名均通过，有效期至 ${expiration_date}）
固定安装链接（Safari 打开）：
${index_url}
========================================
EOF

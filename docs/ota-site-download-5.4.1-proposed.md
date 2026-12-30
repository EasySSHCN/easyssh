# EasySSH 官网下载页 5.4.1 拟定稿（PROPOSED，未应用）

- 性质：**只提议、不改实际文件**。`site-server/site/download.html`、`site-server/site/en/download.html` 本轮**未修改**（核对时 `git status --porcelain --` 两文件无输出，无既有未提交改动）。
- 应用时机：**stable 5.4.1 获批并部署成功、回读门禁通过后**才能应用以下改动；当前 stable 5.4.1 暂缓（待 LB 裁定系统安装闭环），线上 mobile 清单仍为 stable=5.3.10 + beta=5.4.1，**不得提前把页面指向尚未上线的 5.4.1 stable 直链/清单**。
- 回读后如需应用：只改移动端下载区块（中文页当前 L90-111），不要改 `site.js`、桌面端四卡片、其他板块；应用后按既有部署流程发布页面并回读。

## 一、中文页 `site-server/site/download.html`

### 当前内容（待替换区块：L90-111，移动端下载表）
- Android 行（L95-101）：OTA 链接指向旧 `/ota/android/manifest.json`；备选直链 `/ota/android/EasySSH-android-5.3.10.apk`；SHA256 `3cab7c37…10c3`；约 15.7 MB。
- HarmonyOS 行（L103-109）：暂不提供下载（签名升级中）。

### 拟改内容（stable 5.4.1 上线后替换 L95-108 两个 `<td>` 所在行；L90-94、L109-111 结构保持）
```html
          <tr style="border-bottom:1px solid var(--border);">
            <td style="padding:12px 10px;white-space:nowrap;color:var(--c-text-dim);width:150px;">🤖 Android</td>
            <td style="padding:12px 10px;">
              <a href="/ota/mobile/manifest.json" style="color:var(--c-accent,#34d399);font-weight:600;font-family:Consolas,monospace;font-size:13px;word-break:break-all;">检查更新（统一 OTA 清单 manifest.json）</a>
              <div style="font-size:12px;color:var(--c-text-dim);margin-top:4px;">直链（stable 5.4.1）：<a href="/ota/mobile/android/EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk" style="color:var(--c-accent,#34d399);word-break:break-all;">EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk</a></div>
              <div style="font-size:12px;color:var(--c-text-dim);margin-top:4px;word-break:break-all;">SHA256: 4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697</div>
              <div style="font-size:12px;color:var(--c-text-dim);margin-top:2px;">约 15.77 MB（16,532,779 B）· release 签名版（证书 SHA-256 6616979d…c475），安装需允许未知来源；stable 5.4.1 通过统一 OTA 清单分发（/ota/mobile/manifest.json），beta 渠道在应用内开启后可见；旧版客户端继续使用 /ota/android/manifest.json</div>
            </td>
          </tr>
          <tr style="border-bottom:1px solid var(--border);">
            <td style="padding:12px 10px;white-space:nowrap;color:var(--c-text-dim);">📱 HarmonyOS</td>
            <td style="padding:12px 10px;">
              暂不提供下载（签名升级中）
              <div style="font-size:12px;color:var(--c-text-dim);margin-top:2px;">鸿蒙版暂停提供：当前包为调试签名（device-ids 白名单），普通设备不可安装；待正式证书重签并通过 release 验签后恢复</div>
            </td>
          </tr>
```

### 说明
- 主入口从旧 `/ota/android/manifest.json` 改为统一清单 `/ota/mobile/manifest.json`（新客户端默认入口；清单内含 stable/beta、ABI、versionCode、minVersion、SHA/size 等）。
- 直链改为唯一文件名 `EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk`（与 beta 文件名不同；禁止把 stable/beta 混用同名），SHA256 与尺寸来自 5.4.1 release APK（`dist/release/EasySSH-android-5.4.1.apk`，16,532,779B）。
- 保留“旧版客户端继续使用 `/ota/android/manifest.json`”文案；legacy 入口当前未改、仍为旧 5.3.10，legacy 5.4.1 更新属单独待批项。
- HarmonyOS 行保持“暂不提供下载（签名升级中）”，只补充“并通过 release 验签后恢复”，不出现任何 debug HAP 链接。
- 若 stable 5.4.1 最终未获批或长期暂缓：**保持当前 5.3.10 页面不变**，不要应用本拟定稿。

## 二、英文页 `site-server/site/en/download.html`

### 当前状态
- 现有英文页**没有移动端下载区块**（按本次检索，`Android`/`Harmony`/`mobile` 在该文件无匹配；`dl-cards` 四卡片后直接进入 L90 的 “New v5 Engine” 板块）。

### 建议：补充移动端说明区块（stable 5.4.1 上线后插入 L88 之后、L90 之前）
```html
      <!-- MOBILE-DL-5.4.1 (proposed; apply only after stable 5.4.1 is approved & deployed) -->
      <h2 class="prose" id="mobile" style="margin-top:48px;"># Mobile Downloads (Android / HarmonyOS)</h2>
      <div style="max-width:900px;margin-top:16px;">
        <table style="width:100%;border-collapse:collapse;font-size:14px;">
          <tr style="border-bottom:1px solid var(--border);">
            <td style="padding:12px 10px;white-space:nowrap;color:var(--c-text-dim);width:150px;">🤖 Android</td>
            <td style="padding:12px 10px;">
              <a href="/ota/mobile/manifest.json" style="color:var(--c-accent,#34d399);font-weight:600;font-family:Consolas,monospace;font-size:13px;word-break:break-all;">Check for updates (unified OTA manifest manifest.json)</a>
              <div style="font-size:12px;color:var(--c-text-dim);margin-top:4px;">Direct link (stable 5.4.1): <a href="/ota/mobile/android/EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk" style="color:var(--c-accent,#34d399);word-break:break-all;">EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk</a></div>
              <div style="font-size:12px;color:var(--c-text-dim);margin-top:4px;word-break:break-all;">SHA256: 4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697</div>
              <div style="font-size:12px;color:var(--c-text-dim);margin-top:2px;">~15.77 MB (16,532,779 B) · release-signed (certificate SHA-256 6616979d…c475); allow installation from unknown sources. Stable 5.4.1 is delivered through the unified OTA manifest (/ota/mobile/manifest.json); the beta channel is visible after enabling it in the app. Legacy clients keep using /ota/android/manifest.json</div>
            </td>
          </tr>
          <tr style="border-bottom:1px solid var(--border);">
            <td style="padding:12px 10px;white-space:nowrap;color:var(--c-text-dim);">📱 HarmonyOS</td>
            <td style="padding:12px 10px;">
              Not available for download yet (signing upgrade in progress)
              <div style="font-size:12px;color:var(--c-text-dim);margin-top:2px;">HarmonyOS builds are paused: the current packages are debug-signed (device-ids allowlist) and cannot be installed on regular devices. Downloads will return after re-signing with a release certificate and passing release-profile verification.</div>
            </td>
          </tr>
        </table>
      </div>
```

### 说明
- 英文页建议**补移动端区块**（与中文页 `id="mobile"` 对应），内容为中文页的英文对照；同样只在 stable 5.4.1 上线后应用；Harmony 行不提供下载链接，不链接 debug HAP。
- 路径使用站内绝对路径 `/ota/mobile/...`，与英文页位于 `/en/` 子目录无关；若实际站点部署前缀不同，以线上 `/ota/...` 可达为准（stable 上线后 `curl -I` 回读确认）。
- 不需要改 `site.js`（移动端表格为静态 HTML，不依赖 `dl-card-*` 渲染）；不要改动英文页既有 SHA256 说明、桌面端卡片与其它文案。
- 应用后回读清单：`curl -fsS https://easyssh.cn/ota/mobile/manifest.json | sha256sum` 应等于 `8e127bef…a988`；页面应只在 stable 5.4.1 回读 PASS 后更新，避免页面出现 404 直链。

## 三、本轮未做
- 未修改 `site-server/site/download.html`、`site-server/site/en/download.html`（仅读取并拟稿）；未改 `site.js`、未部署官网、未联网、未构建/发布。
- 官网是否上传 `SHA256SUMS.txt` 未包含在本提议中（当前 `SHA256SUMS.txt` 只在 `dist/ota/mobile-stable-pending/` 与 `dist/ota/android-541/` 本地生成）。

# EasySSH 官网 SEO 审计与修复报告

- 日期：2026-11-28
- 范围：`site-server/site`（简中根目录 + `en/` 英文版 + `manual/` 中文操作手册）
- 域名：https://easyssh.cn

---

## 一、问题清单（按严重度）

### 严重（P0）
1. **站点目录散落 43 个 `.bak*` 备份文件**（HTML/PHP/JS/JSON），可被爬虫直接抓取，存在重复内容与源码泄露风险。已全部迁出站点目录（见下文"备份文件去向"）。
2. **sitemap.xml 与实际页面不对齐**：
   - 经全文核实：sitemap 中每个 URL 仅出现一次，**不存在成对重复的 `<url>` 条目**（任务所述"疑似重复"未复现），但存在更实质的问题——
   - 缺少 `x-default` hreflang（全部条目）；
   - `manual/` 19 页中仅收录 2 页（index、gateway）；
   - `lastmod` 停留在 2026-11-18/20/21。
   - 已重写：43 个 URL 全部唯一、去重校验通过，统一 `lastmod 2026-11-28`，XML 解析合法。

### 高（P1）
3. **全站 26 个中/英页面均缺失 `hreflang="x-default"`** → 已逐页补齐（指向简中版）。
4. **manual/ 18+1 页缺失 hreflang、Open Graph、twitter 卡片与结构化数据** → 已逐页补齐：canonical 自指、`zh-CN` 自指 + `x-default` 自指、完整 OG 全套、`twitter:card=summary_large_image`、`BreadcrumbList`（首页 → 用户操作手册 → 当前页）JSON-LD。
5. **features.html / en/features.html 完全缺失 OG/twitter 标签** → 已补齐全套。
6. **features.html、download.html（中英 4 页）缺失 SoftwareApplication JSON-LD** → 已补齐（`applicationCategory=developer_tools`、`operatingSystem`、`offers price=0 CNY`）。
7. **首页（中/英）JSON-LD `applicationCategory` 为 `UtilitiesApplication`** → 已改为 `developer_tools`。

### 中（P2）
8. **apply.html**：`<meta name="robots" content="noindex, nofollow">` 重复两次 → 已去重；缺失 canonical 与 hreflang → 已补齐（自指 + `x-default` 自指；该页无英文版，维持 noindex）。
9. **360-guide.html / en/360-guide.html**：缺失 meta description、canonical、hreflang → 已补齐；页面本身保持 `noindex,nofollow`（站方有意为之，符合其用途）。
10. **robots.txt 中 `Disallow: /360-guide.html` 与页面 noindex 互相矛盾**（禁止抓取会导致 noindex 指令无法被发现）→ 已移除该行，允许抓取以便爬虫读到 noindex；同时补充 `Disallow: /gw-admin.html`（网关后台）。保留 `/admin.html`、`/feedback-admin.html`、`/api/`。
11. **404.html / en/404.html**：存在错误的多余 hreflang 指向与重复 meta description → 已清理；确认两页均 `noindex, follow`。

### 低（P3，核实为无问题项）
12. title 唯一性：全站 51 个 title 无重复；本次统一了中/英标准页的 title 后缀格式：
    - 简中：`<页名> - EasySSH（跨平台 SSH 客户端）`，首页为 `EasySSH 官网 — 跨平台 SSH 客户端（Windows 绿色版免费下载）`
    - 英文：`<Name> - EasySSH (Cross-Platform SSH Client)`，首页为 `EasySSH Official Site — Cross-Platform SSH Client (Portable, Free Download)`
    - manual 页保留自有后缀 `— EasySSH 用户操作手册`，apply/admin 保持原状。
13. meta description：全站可索引页均有唯一 description（49 个去重通过），长度落在 70~160 字符区间。
14. `<html lang>`：zh 页 `zh-CN`、en 页 `en`、manual 页 `zh-CN`，全部正确。
15. h1：所有可索引页恰好 1 个 h1（`feedback-admin.html` 为无 h1 的迁移跳转占位页，已 noindex，属预期）。
16. img alt：全站 `<img>` 均带 alt，无缺失。
17. 站内死链：全站内部链接扫描，未发现死链；仅 `downloads/SHA256SUMS` 指向站点服务器上的下载目录（本仓库不含该目录，线上应存在，见"剩余事项"）。

---

## 二、修复明细

| 项 | 文件数 | 内容 |
|---|---|---|
| title 规范化 | 24 | 12 个简中标准页 + 12 个英文标准页统一品牌后缀 |
| x-default hreflang | 24 | 全部中/英标准页补 `x-default` 指向简中版 |
| OG/twitter 补齐 | 21 | features 中英 2 页 + manual 19 页 |
| SoftwareApplication JSON-LD | 4 | features/download 中英 4 页新增；首页中英 2 页改 category |
| BreadcrumbList JSON-LD | 19 | manual 全部页面 |
| manual 头部补齐 | 19 | canonical（已有则保留）+ hreflang + OG + twitter |
| apply.html | 1 | 去重 robots meta、补 canonical/hreflang |
| 360-guide 中英 | 2 | 补 description/canonical/hreflang（维持 noindex） |
| 404 中英 | 2 | 清理错误 hreflang 与重复 description，确认 noindex |
| sitemap.xml | 1 | 重写：43 URL、去重、x-default、manual 全量、lastmod=2026-11-28 |
| robots.txt | 1 | 移除 360-guide 禁抓、新增 gw-admin 禁抓、保留 Sitemap 行 |

校验结果：43 个 sitemap `<loc>` 全部唯一；全站 JSON-LD `ConvertFrom-Json` 全部合法；title/description/canonical 无重复；可索引页 x-default 覆盖率 100%。

## 三、备份文件去向

共迁移 **43 个** `.bak*` 文件至站点目录之外：
`EasySSH\site-server\seo-bak-20261128\`（保留原有相对目录结构，如 `en\`、`api\stats\`、`assets\js\` 等），逐个 `Move-Item` 完成并核对路径。包括：
- 根目录 `*.html.bak-fbfooter-20261128`（13 个）、`admin.html.bak-*`（3 个）、`download.html.bak-origin-20261115`
- `en\*.html.bak-fbfooter-20261128`（13 个）
- `api\stats\*.bak-*`（7 个）、`api\visit\*.bak-origin-20261115`（3 个）
- `assets\js\site.js.bak-*`（3 个）、`assets\data\site-updates.json.bak-20261128`

## 四、剩余事项（需站方确认）

1. `https://easyssh.cn/downloads/SHA256SUMS`：download/360-guide 页引用该地址，本仓库目录中无 `downloads/` 目录，请确认线上已部署（若 404 建议补文件或改链接）。
2. `gw-admin.html`、`feedback-admin.html`、`admin.html` 均已 noindex 且 robots Disallow（admin/feedback-admin/gw-admin），如这些后台仅内网使用，可考虑进一步加 HTTP 认证。
3. en 版暂无 `apply.html`/`gw-admin` 对应页，两页 hreflang 已按"仅简中"处理（zh-CN 自指 + x-default 自指）。
4. og-image.png 建议确认为 1200×630（社交分享最佳比例）；本次未改动图片资源。
5. 如后续新增页面，请同步维护 sitemap.xml（每 URL 带 zh-CN/en/x-default 三条 alternate + lastmod）。

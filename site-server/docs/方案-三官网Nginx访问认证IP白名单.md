# 方案-三官网 Nginx 访问认证 IP 白名单管理（IPWL-20261203 / v2: IPWL-20261204）

> 需求：EasySSH(easyssh.cn) / EasyRDP(easyrdp.cn) / XDownload(xdownload.cn) 三官网已上线的
> Nginx 访问认证（auth_basic "Admin Area"）增加 **IP 白名单层**；白名单须能在各站
> `/admin.html` 后台管理；并**自动将 home.7xm.net 的解析 IP 定时刷新**进白名单。
> **v2（2026-12-04）**：DDNS 从单一硬编码域名升级为**可增删改的域名列表**（≤20 个，每个域名
> 独立解析/启停/改名/删除），手动 IP 条目新增**编辑**功能（改 IP 与备注）。
> 状态：**2026-12-03 v1 三站部署验证；2026-12-04 v2 三站部署验证通过**。

## v2 数据结构与接口

```json
{ "version": 2,
  "entries": [ {"ip","note","added_at"} ],
  "ddns": [ {"domain","ip","enabled","last_check","last_error","fail_count","added_at"} ] }
```
- v1 的 `ddns` 对象在 load 时自动转换为单元素数组（三站 home.7xm.net 已无损迁移）
- 动作：`add / update{ip,new_ip,note} / remove`（手动条目）；`ddns_add / ddns_update{domain,new_domain} / ddns_toggle{domain,enabled} / ddns_remove / refresh_dns{domain?}`（DDNS 列表）；`list`
- 渲染：每个启用且有解析 IP 的 DDNS 域名各一行 + 手动条目；include 产物保持字节级稳定（不含时间戳）
- 后台 UI：「IP 白名单」页 DDNS 域名表格（域名/当前解析/上次解析/改名/刷新/停用启用/删除）+ 添加域名输入框 + 手动条目表（编辑 ✏️ / 删除 🗑），编辑用 prompt 弹窗
- admin.html v2 部署方式：恢复 `admin.html.bak-ipwl-20261203` 基线 → `patch-admin2.php`（面板直接插在 `.admin-tabs` 关闭后，一步到位避免层级坑）；v2 前状态留档 `.bak-ipv2pre-20261204`
- **后台页禁缓存收尾（2026-12-04）**：la/easyrdp 的 `location = /admin.html` 增加 `add_header Cache-Control "no-cache, must-revalidate" always`（location 级 add_header 覆盖 server 级，XFO/nosniff/RP/CSP/HSTS 已在该 location 内重复，401 响应头实测齐全）；xdownload 已有全局 `no-store` 无需处理。备份 `*.conf.bak-noCache-20261204`

## 验证补充（v2，三站各 13 项全过）

- list / ddns_add / ddns_update(生效断言) / ddns_toggle / ddns_remove(生效断言) / add / update(新旧 IP 断言) / remove / refresh_dns 全部 / 未登录 401
- 测试域名用 `.invalid` 保留 TLD（永不解析，验证"解析失败保留待刷新"路径），验后全数清除
- **偶发 curl rc=52（Empty reply，http=000，~20ms）结论**：撞上 cron 的 nginx reload 瞬时窗口（部署测试期 reload 频繁所致），后端执行不受影响；verify 脚本已加自动重试一次；生产 reload 低频无需处理

## 机制（三站统一）

```
admin.html「🔒 IP 白名单」标签页
   └─ POST api/admin/ipwhitelist.php（会话鉴权=后台登录同源 fb_check_token）
        ├─ 权威数据：<站点数据目录>/ipwhitelist/<域名>.json（手动条目 + DDNS 状态，webroot 外）
        └─ 渲染产物：<同目录>/<域名>.ips（nginx geo include，字节级稳定）
root cron（每 2 分钟）php <站点webroot>/api|API/admin/ipwhitelist.php --cron
   ├─ dig/gethostbyname 解析 home.7xm.net（失败保留旧 IP，fail_count+1）
   ├─ 无条件重渲染 .ips（幂等；JSON 未变则字节不变 → sha 相同）
   └─ sha(<ips>) ≠ sha(<loaded.sha256>) 时：nginx -t && nginx -s reload（失败不 reload，写日志）
```

nginx 侧 geo 块（http 级，vhost conf 顶部）：

```nginx
geo $admin_ip {
    default          0;
    104.233.200.122  1;   # 内部服务器(固定)
    127.0.0.1        1;
    include <数据目录>/ipwhitelist/<域名>.ips;   # IPWL-20261203 动态条目
}
```

门禁语义（与 2026-11-19 admin guard 一致）：白名单外一律 **404**；白名单内进入
auth_basic（Basic 认证）→ 后台登录（会话）。三层不变，白名单只决定"能否走到认证"。

## 三站落点

| 站点 | 服务器 | vhost conf | 数据目录 | 管理接口 | admin.html API 路径 |
|---|---|---|---|---|---|
| easyssh.cn | la.trae.show:4685 | `/www/server/panel/vhost/nginx/easyssh.cn.conf` | `/www/wwwroot/data/ipwhitelist/` | `/api/admin/ipwhitelist.php` | `api/admin/ipwhitelist.php` |
| easyrdp.cn | 198.2.231.95(us) | `easyrdp.cn.conf` | `/www/wwwroot/easyrdp-data/ipwhitelist/` | `/api/admin/ipwhitelist.php` | 同左 |
| xdownload.cn | 198.2.231.95(us) | `xdownload.cn.conf` | `/www/wwwroot/xdownload-data/ipwhitelist/` | `/API/admin/ipwhitelist.php`（小写 `/api/` rewrite 兼容） | `API/admin/ipwhitelist.php` |

- cron（root crontab，均已替换旧的 `ddns-whitelist-sync.sh <conf>` 行）：
  - la: `*/2 * * * * /usr/bin/php /www/wwwroot/easyssh.cn/api/admin/ipwhitelist.php --cron >> /var/log/ipwl-cron.log 2>&1`
  - us: easyrdp/xdownload 各一条（`flock -n /run/ipwl-rdp.lock` / `/run/ipwl-xd.lock`）
- 日志：`/var/log/ipwl-<域名>.log`（reload 记录）、`/var/log/ipwl-cron.log`
- 数据文件：`.json`（权威）、`.ips`（geo include 产物）、`.loaded.sha256`（最近 reload 快照）、
  `.apply.json`（渲染/reload 时间，供后台显示「待生效/已生效」）

## 后台 UI（三站 admin.html 新增「🔒 IP 白名单」标签页）

- 手动条目：IPv4/IPv6/CIDR（前缀 ≥1，禁全零全通配），≤100 条，可加备注，可删
- DDNS 自动条目：home.7xm.net 当前解析 IP、上次解析时间、解析失败提示；可停用/启用、可「立即刷新解析」
- 生效状态：变更后 ≤2 分钟由 cron `nginx -t` 校验并 reload；显示上次 reload 时间
- 当前出口 IP 显示（点击输入框快捷填入），方便把自己当前 IP 加白

## 部署时踩坑与修正

1. **la 的 `tools/deploy.sh` 已停用**（ROOTFIX-20261128，rsync 回灌风险）——webroot 即直接部署目标；
   本次 easyssh.cn 直接改 webroot，权威源 `/opt/dsh/workspace/easyssh-site/site/` 副本同步更新仅作留档。
2. **xdownload.cn 的 BT `enable-php-82.conf` 坑**：它在 server 顶部展开为通用 PHP regex location，
   按「配置出现顺序」先于门禁 location 命中 → 后台 API 门禁被短路（GET/POST 都直达 PHP）。
   修复：把三个门禁 location 移到 `include enable-php-82.conf;` 之前（`fix-xd-apigate.php`，
   备份 `xdownload.cn.conf.bak-ipwl2-20261203`）。la/easyrdp 的 enable-php 在文件尾部，无此问题。
3. 渲染产物必须**字节级稳定**（时间戳取条目自身时间而非当前时间），否则 JSON 未变也会每 2 分钟无谓 reload。
4. **admin.html 面板插入锚点教训**：最初把 `tab-ipwl` 面板插在 `</main>` 前（容器 wrapper 之外）→ 内容区比标签按钮区更宽；
   改按 `id="tab-gaudit"` div 计数定位又因"从 id 起算漏掉行首 `<div` 开标签"而提前归零、误插进 gaudit 面板内部（切换时会不可见）。
   **最终正确做法**：提取整块（div 平衡）后插在 `.admin-tabs` 按钮容器关闭之后——该处与所有 `.tab-panel` 同级，宽度/切换逻辑天然一致
   （`fix-panel-pos2.php`，备份 `admin.html.bak-ipwlmove2-20261203`；la 结构里 gaudit 嵌套在 updates 内，插入点须避开）。

## 行为口径变化（须知）

- **xdownload.cn /gw-admin.html（云网关用户服务台）**：此前任意 IP 可达（仅 Basic 认证），
  现与 easyssh.cn / easyrdp.cn 的 2026-11-19 admin guard 口径一致——**白名单外 404**。
  如需临时放开：删除 xdownload.cn.conf 中 `location = /gw-admin.html` 块内的
  `if ($admin_ip = 0) { return 404; }` 行后 `nginx -t && nginx -s reload`。
- geo 固定条目保留在 conf：`127.0.0.1`、`104.233.200.122`（sv 内部机）；动态条目全部走 include。
- 旧脚本 `/usr/local/bin/ddns-whitelist-sync.sh`（改 conf 内 DDNS-HOME 行）已从 cron 摘除但文件保留；
  防火墙/fail2ban 层的白名单仍由 `/root/bin/ddns-whitelist.sh` 与 `ddns-f2b-sync.sh` 每 5 分钟维护，未受影响。

## 验证记录（2026-12-03 08:0x-08:2x）

- localhost（白名单内）：三站 /admin.html、/gw-admin.html → **401**（放行进入 Basic 认证层）；IPWL API GET → 405/401 JSON（到达 PHP）
- gz 出口（非白名单）：三站 admin.html / gw-admin.html / 后台 API（含大小写路径）→ **全部 404**
- 后台 API 端到端（临时会话，验后清理）：list / add(198.51.100.77) / remove / refresh_dns / 未登录 401 → 三站全过
- DDNS 自愈演练：json.ddns.ip 置假值 203.0.113.99 → 下一轮 cron 解析回 175.43.221.173 并 reload ✓
- 真实 cron 两轮（08:14:01 / 08:16:01）三站 reload 正常；v2 字节稳定渲染后无变化轮不再产生 reload
- admin.html 三站：补丁标记/标签页/JS `node --check` 通过；站点功能回归（update 接口/首页/下载页/验证码）200

## 回滚

```bash
# 任一服务器（conf/admin.html 均有 .bak-ipwl-20261203；xdownload conf 另有 .bak-ipwl2-20261203）
cp <vhost>.conf.bak-ipwl-20261203 <vhost>.conf
cp <admin.html>.bak-ipwl-20261203 <admin.html>   # webroot 内
crontab -l | grep -v ipwhitelist.php | crontab -  # 摘 cron
nginx -t && nginx -s reload
```

## 运维备忘

- 工具与部署脚本留档（两台服务器）：`/root/ipwl-tools-20261203/`（endpoint 模板 ipwhitelist.php、
  patch-admin.php、patch-nginx.php、verify-ipwl.php、ddns-drill.php、install/finish 脚本）
- 手动加白后想立即生效：后台点「立即刷新解析」旁等待 ≤2 分钟；或 CLI
  `php <webroot>/api|API/admin/ipwhitelist.php --cron`
- 后台接口鉴权与后台登录同源（12h 会话，admin-sessions.json）；IPWL 接口自身也在白名单门禁内
  （la/easyrdp: burst=10 限速复用 adminlogin；xdownload: adminlogin_xd 60r/m）
- open_basedir 已放行三站对应数据目录（la `/www/wwwroot/data/`；us easyrdp-data / xdownload-data）

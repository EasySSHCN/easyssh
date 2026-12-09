---
title: "官网线上漂移纪律与后台掉线根因（裸 fetch 漏 r.json()）"
author: DSH
date: 2026-12-09
branch: main
id: l-28005a3c
scope: repo
status: active
src: agent
touches:
  - site-server/site/admin.html
  - site-server/site/api/feedback/common.php
---

## Decided
官网 easyssh.cn 的发布纪律与本次故障定案：①发布/排障前后必须比对线上与仓库指纹（md5sum /www/wwwroot/easyssh.cn/<file> vs 本地 site-server/site/<file>）——多个会话会以 root 直接热改线上（本次 ab-captcha 反机器人层：login.php/ab_events.php/ab-*.js/nginx conf 均为 2026-12-08~09 直接落服务器，仓库原本没有），形成"幽灵部署"，仅按仓库发布会静默回滚他人的线上安全层，仅按线上排障会找不到源码。②排障 curl 必须加 --resolve easyssh.cn:443:127.0.0.1 直连源站，绕开 CDN 干扰（环回裸测会拿到 CDN 边缘的 nginx 默认 404，误导判断）。

## 故障根因（2026-12-09 后台登录即掉线）
线上 admin.html 登录处理被改写为裸 `fetch("api/feedback/login.php",...).then(function(j){...})`，漏掉 `r.json()`：`j.ok` 变 HTTP 层 true（登录显示成功），`j.token`=undefined，sessionStorage 存入字符串 "undefined"，后续 fb_check_token 因 token 长度 9≠64 恒 401 → loadList 即 logout，形成"一登录成功一刷新就退出"。热修：line 3798 改为 `.then(function(r){ return r.json(); }).then(function(j){`，已上线并回灌仓库 site-server/site/admin.html（连同 ab 层 7 文件一并回灌：admin.html、api/feedback/login.php、api/feedback/ab_events.php、ab-captcha.js、ab-admin-events.js、ab-pow.worker.js、ab-sensor.js）。

## Watch out
- admin.html 内所有 API 调用必须经 post()/fbApi 封装（内建 r.json()），禁止裸 fetch 新增调用点——post() 已正确解析，绕过即埋雷。
- ab-captcha 票据门契约：nginx auth_request 只拦 `location = /api/feedback/login.php`（需 X-AB-Ticket，sidecar 127.0.0.1:18127 /ab/redeem）；admin.php/stats/admin.php/visit/admin.php/ab_events.php 不设票据，走 PHP fb_check_token（会话文件 /www/wwwroot/data/admin-sessions.json，12h TTL）。login.php 是薄转发（require admin.php），改动登录逻辑仍只动 admin.php。
- nginx conf（/www/server/panel/vhost/nginx/easyssh.cn.conf）是服务器侧资产、不入仓库；/admin.html 有 auth_basic+IP 白名单（$admin_ip）双重门，排障先确认这两层。
- 服务器上 admin.html.bak-* 历史备份是排障回滚点（nginx 已拦 .bak 外泄）。

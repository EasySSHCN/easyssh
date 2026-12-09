---
title: "运行时凭据不得随 deploy.sh 同步"
author: DSH
date: 2026-12-05
branch: main
id: l-d4060d16
scope: repo
status: active
src: agent
touches:
  - site-server/site/api/feedback/keys.php
---

api/feedback/keys.php（后台账号密码）是运行时凭据，只允许 webroot 为唯一权威：deploy.sh 已将其加入 rsync exclude、cp 回退保护、chmod 排除。2026-11-16 用户在后台改的用户名被 5 分钟 rsync 回滚导致次日无法登录。管理员元数据存 webroot 外 /www/wwwroot/data/admin-meta.json。

---
title: "官网发布走 intake-release.sh，勿直写 webroot"
author: DSH
date: 2026-12-05
branch: main
id: l-b76f5d02
scope: repo
status: active
src: agent
touches:
  - site-server/tools/intake-release.sh
  - site-server/publish-site.sh
---

官网 webroot 由服务器侧定时 rsync 从权威源覆盖（约 5 分钟周期）：历史上直接写 webroot 的改动被旧源回滚（2026-11-15 admin.html 分页上线后消失事故）。现行发布链 = site-server/tools/intake-release.sh（intake 上线）+ site-server/publish-site.sh；旧 deploy.sh 已归档为 deploy.sh.fixed-20261117。运行时凭据 api/feedback/keys.php 以 webroot 为唯一权威、不随发布同步。部署后必须 curl 线上确认改动标记存在。

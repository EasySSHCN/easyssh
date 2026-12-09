#!/usr/bin/env bash
# bump-20261203-gwlabel.sh —— 2026-12-03 官网 v2.7.1 版本 bump（网关代下管理台口径统一）
set -e
cd /mnt/b/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/site-server
python3 tools/bump-site-version.py \
  --ver 2.7.1 --date 2026-12-03 \
  --summary "网关审计入口链接与跳转页标题统一为「网关代下管理台」口径" \
  --item "admin.html 网关审计入口链接统一（2026-12-03）：网关审计标签页右上角链接文字与悬停提示由「🖥 网关服务台 / EasySSH 网关管理台」改为「🖥 网关代下管理台 / EasySSH 网关代下管理台」，href 保持 gw-admin-console.html 新窗口打开。" \
  --item "gw-admin-console.html 跳转页标题统一（2026-12-03）：跳转页 <title> 由「EasySSH 网关管理台」改为「EasySSH 网关代下管理台」；页面内「正在进入 EasySSH 网关服务台」为对用户服务台 gw-admin.html 的指向描述，保持不变。" \
  --item "新增 api/gateway/console.php 统一代理（2026-12-03）：站长会话鉴权的网关管理面统一代理（status/audit/audit_delete/audit_clear/audit_csv/issue/revoke/res_register/res_delete/static_register），转发 X-Admin-Client-IP；Admin Key 不出服务器。" \
  --item "gw-admin-console.html 升级为真实网关代下管理台（2026-12-03）：单文件自包含管理台——网关审计（服务端过滤/删除选中/按用户清空/CSV 导出）、token 签发与吊销黑名单、动态资源列表/登记/删除、静态资源运行时注册、10 秒自动轮询；复用站长后台会话（sessionStorage fb_user/fb_token 自动携带）。"

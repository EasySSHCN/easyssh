# EasySSH 路径结构（2026-11-28 重组）

统一规范：`项目\端名\版本号\产物`

- 软件端\v<版本>\产物\   ← EasySSH-<ver>-portable.exe / -update.exe / -source.zip / -win32-x64-portable.zip（原 dist 根部与 dist\EasySSH-<ver> 目录，33 个版本）
- 网关端\v<版本>\产物\   ← EasySSH-<ver>-gateway-deploy.zip
- 网站端\current\产物\   → junction → site-server\site（发布脚本 publish-site.sh 引用实路径，保持不动）

- dist\ 只保留运行时文件（config.json/config.key/incoming-v5.*/WebView2Data/bak/_MOVED-TO.md）
- release-backup\、legacy-electron-v4\、源码仓库不动
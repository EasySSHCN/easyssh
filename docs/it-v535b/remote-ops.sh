#!/bin/bash
# ops reorganize + SUMS line fix (ASCII only)
set -e
cd /www/wwwroot/easyssh.cn/downloads
TS=$(date +%Y%m%d-%H%M%S)
echo "=== TS=$TS ==="
echo "=== 1) move root gateway -> ops (overwrite identical) ==="
echo "pre-root-sha=$(sha256sum EasySSH-5.3.10-gateway-deploy.zip | cut -d' ' -f1)"
echo "pre-ops-sha=$(sha256sum ops/EasySSH-5.3.10-gateway-deploy.zip | cut -d' ' -f1)"
mv -f EasySSH-5.3.10-gateway-deploy.zip ops/EasySSH-5.3.10-gateway-deploy.zip
if [ -e EasySSH-5.3.10-gateway-deploy.zip ]; then echo "root_copy=YES"; else echo "root_copy=NO"; fi
echo "post-ops-sha=$(sha256sum ops/EasySSH-5.3.10-gateway-deploy.zip | cut -d' ' -f1)"
echo "=== 2) backup SUMS ==="
cp -p SHA256SUMS SHA256SUMS.bak-$TS
echo "backup=SHA256SUMS.bak-$TS backup_lines=$(wc -l < SHA256SUMS.bak-$TS)"
echo "=== 3) rewrite gateway line to ops/ prefix ==="
sed -i 's|^\([a-f0-9]\{64\}  \)EasySSH-5\.3\.10-gateway-deploy\.zip$|\1ops/EasySSH-5.3.10-gateway-deploy.zip|' SHA256SUMS
chown www:www SHA256SUMS
echo "sums_lines=$(wc -l < SHA256SUMS)"
echo "--- grep gateway ---"
grep -n gateway SHA256SUMS
echo "=== 4) ops dir final ==="
ls -l --time-style=long-iso ops/
echo "=== 5) listed vs actual hash ==="
echo -n "listed="; grep 'ops/EasySSH-5.3.10-gateway-deploy.zip' SHA256SUMS | awk '{print $1}'
echo -n "actual="; sha256sum ops/EasySSH-5.3.10-gateway-deploy.zip | awk '{print $1}'
echo "=== 6) stat ops files ==="
stat -c '%n|%s|%z' ops/EasySSH-5.3.10-gateway-deploy.zip ops/README.txt

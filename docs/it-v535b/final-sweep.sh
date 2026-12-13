#!/bin/bash
echo "=== FINAL SWEEP $(date '+%F %T %Z') ==="
cd /www/wwwroot/easyssh.cn/downloads
echo -n "sums_lines="; wc -l < SHA256SUMS
echo "--- new lines ---"
grep -n 'EasySSH-5.3.10-source.zip\|gateway' SHA256SUMS
echo -n "ops_listing: "; ls -1 ops/ | tr '\n' ' '; echo
if [ -e EasySSH-5.3.10-gateway-deploy.zip ]; then echo "root_gateway=PRESENT"; else echo "root_gateway=ABSENT"; fi
python3 -c "import json;print('latestVersion='+json.load(open('/www/wwwroot/easyssh.cn/data/site-data.json',encoding='utf-8'))['latestVersion'])"
python3 -c "
import json
v=json.load(open('/www/wwwroot/easyssh.cn/data/site-data.json',encoding='utf-8'))['latestVersion']
print(('SITE-DATA-SYNC=PASS' if v=='5.3.10' else 'SITE-DATA-SYNC=FAIL')+' latestVersion='+v+' url=/www/wwwroot/easyssh.cn/data/site-data.json')
"
echo "--- stat Change ---"
stat -c '%n|%s|%z' /www/wwwroot/easyssh.cn/data/site-data.json /www/wwwroot/easyssh.cn/downloads/SHA256SUMS /www/wwwroot/easyssh.cn/downloads/EasySSH-5.3.10.exe
echo "--- vhost backed up ---"
ls -1 /www/server/panel/vhost/nginx/easyssh.cn.conf.bak-nocache-* 2>/dev/null

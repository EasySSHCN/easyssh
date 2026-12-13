#!/bin/bash
# readback evidence: site-data sync judge, stat change times, SUMS lines
echo "=== NOW: $(date '+%F %T %Z') ==="
echo "=== site-data.json latestVersion ==="
python3 - <<'PYEOF'
import json
p='/www/wwwroot/easyssh.cn/data/site-data.json'
d=json.load(open(p,encoding='utf-8'))
def dig(o):
    for k in ('latestVersion','version','latest','ver'):
        if isinstance(o,dict) and k in o:
            return k,o[k]
    return None,None
k,v=dig(d)
if v is None and isinstance(d,dict):
    for kk,vv in d.items():
        if isinstance(vv,dict):
            k2,v2=dig(vv)
            if v2 is not None:
                k,v=kk+'.'+k2,v2
                break
print('json_key=%s raw_value=%r' % (k,v))
if str(v)=='5.3.10':
    print('SITE-DATA-SYNC=PASS latestVersion=%s url=/www/wwwroot/easyssh.cn/data/site-data.json' % v)
else:
    print('SITE-DATA-SYNC=FAIL latestVersion=%r expected=5.3.10 url=/www/wwwroot/easyssh.cn/data/site-data.json' % (v,))
    raise SystemExit(9)
PYEOF
echo "site_data_sync_exit=$?"
echo "=== stat -c %z (Change) three files ==="
stat -c '%n|size=%s|Change=%z|Modify=%y' \
  /www/wwwroot/easyssh.cn/data/site-data.json \
  /www/wwwroot/easyssh.cn/downloads/SHA256SUMS \
  /www/wwwroot/easyssh.cn/downloads/EasySSH-5.3.10.exe
echo "=== SUMS wc -l ==="
wc -l /www/wwwroot/easyssh.cn/downloads/SHA256SUMS
echo "=== SUMS full ==="
cat /www/wwwroot/easyssh.cn/downloads/SHA256SUMS
echo "=== vhost diff vs backup ==="
diff -u /www/server/panel/vhost/nginx/easyssh.cn.conf.bak-nocache-20261213-123027 /www/server/panel/vhost/nginx/easyssh.cn.conf | head -60
echo "=== grep location nocache ==="
grep -n 'CACHE-NOCACHE-20261213\|location = /data/site-data.json\|location = /downloads/SHA256SUMS' /www/server/panel/vhost/nginx/easyssh.cn.conf

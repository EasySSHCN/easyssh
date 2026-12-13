#!/usr/bin/env python3
# Add Cache-Control: no-cache to exact locations /data/site-data.json and /downloads/SHA256SUMS
# Repeats server-level add_header set inside each new location block (nginx location-level
# add_header REPLACES inherited ones), mirroring the existing admin.html convention.
import re, sys, shutil, os, time

CONF = '/www/server/panel/vhost/nginx/easyssh.cn.conf'
TS = time.strftime('%Y%m%d-%H%M%S')
BAK = CONF + '.bak-nocache-' + TS

src = open(CONF, encoding='utf-8').read()
lines = src.split('\n')

srv = [l.strip() for l in lines if re.match(r'^    add_header ', l)]
if len(srv) != 6:
    print('FAIL server-level add_header count=%d expected=6' % len(srv))
    for h in srv:
        print('  got: ' + h)
    sys.exit(2)
print('server-level headers found=%d' % len(srv))
for h in srv:
    print('  inherit: ' + h)

inner = ['        add_header Cache-Control "no-cache, must-revalidate" always;']
inner += ['        ' + h for h in srv]

def block(loc):
    return ['    ' + loc + ' {'] + inner + ['    }']

OLD = '    location = /data/site-data.json { }'
if OLD not in lines:
    print('FAIL marker not found: ' + OLD)
    sys.exit(3)
if any('CACHE-NOCACHE-20261213' in l for l in lines):
    print('SKIP already patched (marker CACHE-NOCACHE-20261213 present)')
    sys.exit(0)

i = lines.index(OLD)
comment = [
    '    #CACHE-NOCACHE-20261213: version/manifest entry files must not be cached',
    '    #  location-level add_header overrides server-level -> security headers repeated here',
]
new = lines[:i] + comment + block('location = /data/site-data.json') + \
      block('location = /downloads/SHA256SUMS') + lines[i+1:]

shutil.copy2(CONF, BAK)
print('backup=' + BAK)
out = '\n'.join(new)
assert out.count('location = /data/site-data.json {') == 1
assert out.count('location = /downloads/SHA256SUMS {') == 1
open(CONF, 'w', encoding='utf-8').write(out)
print('patched=OK bytes_before=%d bytes_after=%d' % (len(src), len(out)))

import json, subprocess, time, sys, os
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(root)
subprocess.run([sys.executable, 'tools/esshbak-tool.py', 'open',
                'tools/davroot/easyssh-backup.esshbak', 'test1234',
                'docs/it-v535b/payload-remote.json'], check=True)
j = json.load(open('docs/it-v535b/payload-remote.json', encoding='utf-8'))
now = int(time.time())
for s in j['data']['config']['sessions']:
    s['name'] = 'c03-remote'
    s['updatedAt'] = now - 120   # 远端已变，但比本地改名时刻更早 => 应登记冲突
    print('remote session ->', s['name'], s['updatedAt'])
j['createdAt'] = now
j['device'] = 'PC-Test'
json.dump(j, open('docs/it-v535b/payload-remote.json', 'w', encoding='utf-8'), ensure_ascii=False)
subprocess.run([sys.executable, 'tools/esshbak-tool.py', 'seal',
                'docs/it-v535b/payload-remote.json', 'test1234',
                'docs/it-v535b/pack-c03-remote2.esshbak'], check=True)
print('sealed')

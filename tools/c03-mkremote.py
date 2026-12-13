import os, sys, json, time, subprocess
age = int(sys.argv[1]) if len(sys.argv) > 1 else 0
name = sys.argv[2] if len(sys.argv) > 2 else 'c03-r2'
passphrase = sys.argv[3] if len(sys.argv) > 3 else 'test1234'
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(root)
subprocess.run([sys.executable, 'tools/esshbak-tool.py', 'open', 'tools/davroot/easyssh-backup.esshbak', passphrase, 'docs/it-v535b/_m.json'], check=True)
j = json.load(open('docs/it-v535b/_m.json', encoding='utf-8'))
now = int(time.time())
for s in j['data']['config']['sessions']:
    s['name'] = name
    s['updatedAt'] = now - age
    print('session ->', s['name'], s['updatedAt'], 'age', age)
j['createdAt'] = now
j['device'] = 'PC-Test'
json.dump(j, open('docs/it-v535b/_m.json', 'w', encoding='utf-8'), ensure_ascii=False)
subprocess.run([sys.executable, 'tools/esshbak-tool.py', 'seal', 'docs/it-v535b/_m.json', passphrase, 'docs/it-v535b/_m.esshbak'], check=True)
print('sealed')

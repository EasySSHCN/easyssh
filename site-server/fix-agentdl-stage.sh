#!/usr/bin/env bash
set -e
BASE=/mnt/b/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH
mkdir -p "$BASE/site-server/site/downloads"
cp "$BASE/dist/easyssh-agent-v0.1.0/"easyssh-agent-v0.1.0-*.tar.gz "$BASE/dist/easyssh-agent-v0.1.0/easyssh-agent-v0.1.0-win-x64.zip" "$BASE/site-server/site/downloads/"
sed 's/\r$//' /mnt/c/Users/ZhenAn/AppData/Local/Temp/ezssh-SHA256SUMS-online.txt > "$BASE/site-server/site/downloads/SHA256SUMS"
cat "$BASE/dist/easyssh-agent-v0.1.0/SHA256SUMS.txt" >> "$BASE/site-server/site/downloads/SHA256SUMS"
ls -la "$BASE/site-server/site/downloads/"
echo '=== merged SHA256SUMS line count ==='
wc -l "$BASE/site-server/site/downloads/SHA256SUMS"

# -*- coding: utf-8 -*-
"""台账申请区追加 EasySSH 内测复测窗口（CH-A，LB 直批授权覆盖）。"""
import io

P = r'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\真机通道监管.md'
ROW = (
    '| [EasySSH主线+17:05] | EasySSH 手机版主线会话 | CH-A | '
    '**内测复测窗口申请（LB 17:00 指令：内测-复审-发布，非必要不人工介入；依据 AGENTS.md 第十节 LB 直批授权）**：'
    'v5.3.2 发布后 3 项未闭环复验——①SFTP 远程列表（疑 paramiko 测试 server 兼容）：经 adb reverse 隧道'
    '（APP 内目标 127.0.0.1，**不触 .25**，红线合规）+ 新版 dev server；②断线重连自动路径（杀/重启 server 验黄条倒计时→绿字）；'
    '③四语繁体渲染复核（API31 平台限制，只验繁体/英文/韩文渲染与持久化）。装机用当前最新 APK（15:41 含 OTA 版），'
    '完成即释放 + 三步收尾。 | ≤1h | 自批（LB 直批覆盖） |'
)

t = io.open(P, encoding='utf-8').read()
if 'EasySSH主线+17:05' in t:
    print('SKIP already applied')
else:
    i = t.find('## lead 批复记录')
    seg = t[:i]
    lines = seg.split('\n')
    last = None
    for idx in range(len(lines) - 1, -1, -1):
        if lines[idx].strip().startswith('|'):
            last = idx
            break
    lines.insert(last + 1, ROW)
    io.open(P, 'w', encoding='utf-8').write('\n'.join(lines) + t[i:])
    print('OK inserted after row %d' % last)

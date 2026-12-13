# -*- coding: utf-8 -*-
"""台账申请区追加 CH-A 内测完成释放行。"""
import io

P = r'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\真机通道监管.md'
ROW = (
    '| [EasySSH主线+17:33] | EasySSH 手机版主线会话 | CH-A | '
    '**释放 CH-A（内测复测完成，17:05–17:33，单通道先完成先释放）**：①**F-01 SFTP 闭环**——'
    '根因=paramiko 测试 server 的 SFTPServer 实现缺陷（"Garbage packet"，paramiko 客户端亦复现），'
    '换 asyncssh 测试 server 后 `sftpLs ok entries=2`（big.bin 512KB/welcome.txt 47B 渲染+下载按钮全通）；'
    '②**F-03 重连客户端机制全验**——◐1/5 徽章+「1 秒后第 1/5 次重连」黄条+取消按钮+s:open RECONNECTED 事件；'
    '重连持久性受 asyncssh shell 生命周期限制（测试设施，非产品缺陷），待真实 sshd 终验；'
    '③**挖出并修复产品 bug**：connectJob 完成后未复位→同会话重入终端永不重连，已修（isCompleted 判定）'
    '并真机验证首次失败后重入可重新连接；④干净安装全链路 PASS（终端 214ms 连接/11 条 chips/known_hosts 首连采集/'
    'SFTP 远程列表/KF-01 修复验证）。**已发布 v5.3.3 修复版双端 OTA**（manifest 5.3.3/5030300 双端在线）。'
    '收尾三步已执行（force-stop+HOME+pm clear+APP 保留干净）。 | 完成 | 待 lead 确认释放 |'
)

t = io.open(P, encoding='utf-8').read()
if 'EasySSH主线+17:33' in t:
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

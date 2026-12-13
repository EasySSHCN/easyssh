# -*- coding: utf-8 -*-
"""向《真机通道监管.md》申请区末尾追加 EasySSH 进度回报行（lead 巡查要求）。"""
import io

P = r'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\真机通道监管.md'
ROW = (
    '| [EasySSH进度+17:03] | EasySSH 手机版主线会话 | — | '
    '**进度回报（lead 巡查）**：①开发/交付 **100% 完成并已发布 v5.3.2**——双端 UI 重构'
    '（鸿蒙 ArkTS + 安卓 Compose：4 Tab 全页面/终端辅助键条/启动锁/WebDAV 三端互通/'
    '四语含真繁体/品牌闪电图标/快捷指令 11 条种子可增删改）+ 鸿蒙 NAPI 9 导出 + 安卓 UniFFI 绑定 + '
    '双端自建 OTA（Ed25519 manifest 签名）；发布实况：官网 verify-release **4/4 PASS**'
    '（latestVersion/changelog/下载票据）、Gitee Release 附件已挂、'
    '`https://easyssh.cn/ota/{harmony,android}/` 均 200、需求池 R-20261210-001/002 '
    '**完成发布 @5.3.2**。②真机复测：**当前不需要**；已知待补项 3 个（SFTP 远程列表疑测试 server 兼容/'
    '断线重连自动路径/安卓 API33+ 四语即时）非阻塞，需窗口时按申请区登记。③阻塞项：**无**'
    '（EasyRDP 的 CH-A 待批与我方无关，已转投真 lead）。 | — | 已回报 |'
)

t = io.open(P, encoding='utf-8').read()
i = t.find('## lead 批复记录')
assert i > 0, '批复记录节未找到'
seg = t[:i]
lines = seg.split('\n')

# 找到申请区最后一个表格行
last = None
for idx in range(len(lines) - 1, -1, -1):
    if lines[idx].strip().startswith('|'):
        last = idx
        break
assert last is not None, '申请区表格行未找到'

if 'EasySSH进度+17:03' in t:
    print('SKIP already reported')
else:
    lines.insert(last + 1, ROW)
    newt = '\n'.join(lines) + t[i:]
    io.open(P, 'w', encoding='utf-8').write(newt)
    print('OK inserted after row %d' % last)

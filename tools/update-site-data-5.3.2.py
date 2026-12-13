# -*- coding: utf-8 -*-
"""更新 easyssh.cn /data/site-data.json：latestVersion -> 5.3.2 + changelog 置顶 v5.3.2 条目。"""
import io
import json
import shutil
import sys

P = '/www/wwwroot/easyssh.cn/data/site-data.json'
BAK = P + '.bak-20261210-1545'

shutil.copy(P, BAK)

with io.open(P, encoding='utf-8-sig') as f:
    d = json.load(f)

d['latestVersion'] = '5.3.2'

entry = {
    'version': '5.3.2',
    'date': '2026-12-10',
    'notes': [
        '**手机版 UI 重构（双端）**——鸿蒙 ArkTS + 安卓 Compose 全新 4 Tab 架构（主机/传输/工具/我的）：会话卡片+分组胶囊、终端辅助键条/手势/快捷命令 chips、传输双面板、工具聚合、启动锁（生物识别+PIN）；品牌色双主题分档（暗 #10B981 / 浅 #059669）与闪电图标对齐桌面端',
        '**终端真连接修复（安卓）**——UniFFI async tokio runtime / 上行 channel.data 直写 / 单页加载收敛 / 视口 fit 四层根因修复；真机 125ms 连接 + 回显 + 断线重连全通',
        '**WebDAV 双向同步（三端互通）**——会话/known_hosts/快捷命令/宏 与 Windows 同库；.esshbak 信封加密（Argon2id+AES-256-GCM），敏感字段零明文',
        '**四语支持含真繁体**——zh-CN / zh-TW（台灣慣用語：巨集/會話/閘道）/ en / ko，鸿蒙 458×4、安卓 253×4 全量对齐；快捷指令 11 条 Windows 同源种子，可增删改排序',
        '**自建 OTA（双端）**——Ed25519 签名 manifest（ESSH-OTA-MANIFEST-V1 规范化）；安卓应用内检查更新/下载/安装，鸿蒙检查更新+下载+hdc 安装指引；官网 /ota/ 分发目录',
        '**Windows 端扫码接力**——会话右键「扫码到手机」：AES-256-GCM 加密二维码 + 8 组配对码 + 120 秒有效期',
    ],
}

cl = [e for e in d.get('changelog', []) if e.get('version') != '5.3.2']
d['changelog'] = [entry] + cl

with io.open(P, 'w', encoding='utf-8') as f:
    json.dump(d, f, ensure_ascii=False, indent=2)

with io.open(P, encoding='utf-8') as f:
    chk = json.load(f)
print('OK latestVersion=%s changelog0=%s count=%d' % (
    chk['latestVersion'], chk['changelog'][0]['version'], len(chk['changelog'])))

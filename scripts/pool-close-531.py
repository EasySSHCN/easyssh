#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""EasySSH v5.3.1 发布收尾：R-20261203-001 / R-20261203-002 / R-20261209-001 完成发布回写
机制同 pool-close-530.py：脚本化 JSON 修改（禁手工内联），utf-8-sig 读、utf-8 写，
写后读回复核；release-request.json 若存在则删除。"""
import json, io, os, datetime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
now = datetime.datetime.now().strftime("%Y-%m-%dT%H:%M:%S+08:00")
VER = "5.3.1"

NOTES = {
    "R-20261203-001": ("随 v5.3.1 发布收口：鸿蒙五项增强（E1 网关私钥/E2 passphrase/E3 PPK v2-v3 加密/E4 SFTP 双向/E5 known_hosts UI）"
        "+三项加固验收+重连退避全序列实测+110 键 i18n 随版出包（签名 HAP hvigorw assembleHap 全绿）；语言集权威口径 zh/en/ko 对齐桌面"
        " zh-CN/zh-TW/en/ko（de/fr 剩余项废弃，裁决留档 .trail/learnings）。本版内测加验：Android APK aarch64 签名包 Mate40Pro"
        "（鸿蒙4.2）装机实测（安装 Success/启动进程稳定/UI 渲染完整/logcat 无崩溃）；桌面 release 构建冒烟 8s 存活。"
        "ko 系统级截图与加密 PPK 真机回训为留档补证项（docs/v5/加密PPK真机回训步骤.md 已交付，待设备环境）。"),
    "R-20261203-002": ("随 v5.3.1 发布收口：S-01 OTA Ed25519 全量切换+对称信封退役、S-02 config.key DPAPI 绑定+zeroize 随版出包。"
        "门禁基线 cargo test -p easyssh-core 22/22 + easyssh --lib 57/0；本版桌面冒烟验证启动态 config 加载/DPAPI 路径正常，"
        "用户真实配置隔离验证零触碰。发布后旧版客户端（<5.3.1）读取 dpapi: 新格式不受影响（新格式仅 5.3.1+ 写出，老版本继续读写各自格式）。"),
    "R-20261209-001": ("随 v5.3.1 发布收口：OTA 双公钥验签随版出包（OTA_PUBKEY_B64_NEW 当前空串=单钥完全兼容，生产行为不变），"
        "换钥 runbook 成文 docs/v5/OTA签名机制.md 附录（四步链路含前置/操作/验证/回滚）。门禁 cargo test -p easyssh-core 22/22"
        " + easyssh --lib 61/0（新增 dual_key 四用例全过）；正式换钥时由发布侧按 runbook 填入 OTA_PUBKEY_B64_NEW。"),
}

RELEASE_FACT = ("发布事实：build-v4-local 全量产物（portable 17.8MB SHA256 b26641…/update/win32-zip/source.zip/gateway 套件"
    " SHA256 535e6f…）+ push-release 冒烟门禁通过 + intake 交付成功（snapshot）+ repo-sync GitHub/Gitee main+v4-dev+tag v5.3.1"
    " + GitHub Release 三附件 + Gitee Release 附件 + verify-release 4/4 PASS（site-data latestVersion=5.3.1/changelog 置顶"
    "/下载票据双产物）。")

POOL = os.path.join(ROOT, "reqpool", "requirements-pool.json")
d = json.load(io.open(POOL, encoding="utf-8-sig"))
hit = 0
for it in d["items"]:
    if it["id"] in NOTES:
        it["status"] = "完成发布"
        it["releaseVersion"] = VER
        it.setdefault("statusHistory", []).append(
            {"status": "完成发布", "at": now, "note": NOTES[it["id"]] + " " + RELEASE_FACT})
        hit += 1
json.dump(d, io.open(POOL, "w", encoding="utf-8", newline=""), ensure_ascii=False, indent=4)

REQ = os.path.join(ROOT, "reqpool", "release-request.json")
if os.path.exists(REQ):
    os.remove(REQ)
    print("release-request.json deleted")

d2 = json.load(io.open(POOL, encoding="utf-8-sig"))
ok = all(it["status"] == "完成发布" and it.get("releaseVersion") == VER
         for it in d2["items"] if it["id"] in NOTES)
pend = [it["id"] for it in d2["items"]
        if it["status"] in ("记录", "待开发") and not it.get("releaseVersion")]
if not ok:
    print("ERR 读回复核失败")
    raise SystemExit(1)
print("机器池回写完成: %d/3 条 → 完成发布 v%s；待开发口径余=%s" % (hit, VER, pend))

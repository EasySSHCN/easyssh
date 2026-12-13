#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""EasySSH v5.3.0 发布收尾：R-20261128-004 / R-20261202-001 / R-20261202-002 完成发布回写"""
import json, io, os, datetime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
now = datetime.datetime.now().strftime("%Y-%m-%dT%H:%M:%S+08:00")
VER = "5.3.0"
NOTES = {
    "R-20261128-004": ("随 v5.3.0 发布收口：build-v4-local 产物（portable/update/zip/source+gateway 套件，SHA256 见 dist）+ push-release intake 冒烟门禁全过"
        "（latestVersion=5.3.0，快照 snapshot-v5.3.0-20261203-113131）+ verify-release 4/4 PASS。"
        "开发内容：目录品牌化统一 easyssh-agent→EasySSH-agent、easyssh-gateway→EasySSH-gateway，活跃脚本引用同步修正（build-v4-local/push-release/release-check/easyssh-dr/repo-sync），"
        "改名后全量构建自检通过。随版连带修复：服务器 intake-release.sh 网关套件 glob 大小写兼容（[Ee]asyssh-gateway-*，两份本地+服务器执行体同步），"
        "本版网关套件补传落位（SHA256 全件校验过、现行二进制已快照 backup/、current 未动未重启，按 HANDOFF 由运维执行更新）。"),
    "R-20261202-001": ("随 v5.3.0 发布收口（策略登记，无代码开发）：移动端版本号跟随制策略随 v5.3.0 README 更新历史一并发布生效——"
        "versionName 恒等于桌面当前版（首发对齐 5.2.10），versionCode 派生公式 major×1000000+minor×10000+patch×100+端内子流水（5.2.10→5021000），"
        "包名复用 cn.easyssh.app，APK/HAP 与桌面产物同目录归档。随首个移动端版本发布时在产物中体现。"),
    "R-20261202-002": ("随 v5.3.0 发布收口：鸿蒙 HAP 完整化（DevEco 自动签名构建链/GatewayApi 双态壳/H2 原生桥 russh+easyssh-core ohos 双 so/"
        "模拟器端到端验收/剪贴板 Token/OTP 栏审查修正）随版发布；剩余迭代项（known_hosts/私钥认证/断线重连/resize/SFTP/WSS 网关模式/HUKS/bootstrap 移除）已列清单另行排期。"
        "随版连带修复：R-20261202 build.rs Android 目标修正后当前 rustc/cargo 环境不再传递 cargo:rustc-link-lib=static=fko 到链接命令"
        "（spa_emit LNK2019 fko_new 等 9 符号未解析），fko_ffi.rs extern 块补 #[link(name=\"fko\", kind=\"static\")] 原生属性改由 rustc 直接链接 out/fko.lib，"
        "release 全量构建恢复通过。"),
}
POOL = os.path.join(ROOT, "reqpool", "requirements-pool.json")
d = json.load(io.open(POOL, encoding="utf-8-sig"))
hit = 0
for it in d["items"]:
    if it["id"] in NOTES:
        it["status"] = "完成发布"
        it["releaseVersion"] = VER
        it.setdefault("statusHistory", []).append({"status": "完成发布", "at": now, "note": NOTES[it["id"]]})
        hit += 1
json.dump(d, io.open(POOL, "w", encoding="utf-8", newline=""), ensure_ascii=False, indent=4)

REQ = os.path.join(ROOT, "reqpool", "release-request.json")
if os.path.exists(REQ):
    os.remove(REQ)
    print("release-request.json deleted")
print("机器池回写完成: %d/3 条 → 完成发布 v%s" % (hit, VER))

#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""EasySSH 2026-12-09 用户会话指令：滞留条目关闭
R-20261104-009(暂缓→已关闭) / R-20261126-057(拒绝→已关闭)
机制同 pool-close-*.py：脚本化 JSON 修改（禁手工内联），utf-8-sig 读、utf-8 写，
写后读回复核，留痕由本脚本输出+调用方记 pool-add.log。
"""
import json, io, os, datetime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
now = datetime.datetime.now().strftime("%Y-%m-%dT%H:%M:%S+08:00")

CLOSE = {
    "R-20261104-009": (
        "用户会话 2026-12-09 指令关闭：本条此前定暂缓（v5.0.12 复审结论——根治需代码签名证书；"
        "现有缓解措施=MSVC 官方工具链构建收敛误报+3 家厂商误报申诉（哈希清单）+用户加白指南 docs/360-whitelist-申诉材料.md 等，均已落地）,"
        "无进一步排期计划，正式关闭（已关闭）。若日后取得代码签名证书，再以新条目重启申诉/加白链路。"
    ),
    "R-20261126-057": (
        "用户会话 2026-12-09 指令关闭：本条此前 AI 复审判定不纳入（内容仅为「openclaw gateway」两个词，"
        "无具体功能诉求或问题现象描述，无法形成可执行需求），正式关闭（已关闭）。"
    ),
}

POOL = os.path.join(ROOT, "reqpool", "requirements-pool.json")
d = json.load(io.open(POOL, encoding="utf-8-sig"))
hit = []
for it in d["items"]:
    if it["id"] in CLOSE:
        it["status"] = "已关闭"
        it.setdefault("statusHistory", []).append({"status": "已关闭", "at": now, "note": CLOSE[it["id"]]})
        hit.append(it["id"])
json.dump(d, io.open(POOL, "w", encoding="utf-8", newline=""), ensure_ascii=False, indent=4)

# 写后读回复核
d2 = json.load(io.open(POOL, encoding="utf-8-sig"))
bad = []
for it in d2["items"]:
    if it["id"] in CLOSE:
        h = it["statusHistory"][-1]
        if it["status"] != "已关闭" or h["status"] != "已关闭":
            bad.append(it["id"])
if bad:
    print("ERR 读回复核失败: %s" % ",".join(bad))
    raise SystemExit(1)
print("机器池关闭完成: %d/2 条 → 已关闭 (%s)" % (len(hit), ",".join(hit)))

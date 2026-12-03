#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""EasySSH v5.2.10 发布收尾：R-20261128-003 完成发布回写"""
import json, io, os, datetime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
now = datetime.datetime.now().strftime("%Y-%m-%dT%H:%M:%S+08:00")
VER = "5.2.10"
IDS = ["R-20261128-003"]
NOTE = ("随 v5.2.10 发布收口：build-v4-local 产物（portable/update/zip/source，SHA256 见 dist）+ push-release intake 冒烟门禁全过"
        "（latestVersion=5.2.10，快照 snapshot-v5.2.10-20261128-164258）。"
        "开发内容：标题栏最小化/最大化/关闭三按钮粗细统一——ui/index.html 三按钮全部 SVG 化（11x11 viewBox，stroke-width 1.5，"
        "最小化横线/最大化空心方框/关闭双对角线，round cap，currentColor，display:block），#winControls flex 居中对齐（R-20261128-003）。"
        "版本校验:next-version.ps1 -Current 5.2.9 → 5.2.10，三级递进规则一致")
POOL = os.path.join(ROOT, "reqpool", "requirements-pool.json")
d = json.load(io.open(POOL, encoding="utf-8-sig"))
hit = 0
for it in d["items"]:
    if it["id"] in IDS:
        it["status"] = "完成发布"
        it["releaseVersion"] = VER
        it.setdefault("statusHistory", []).append({"status": "完成发布", "at": now, "note": NOTE})
        hit += 1
json.dump(d, io.open(POOL, "w", encoding="utf-8", newline=""), ensure_ascii=False, indent=4)

REQ = os.path.join(ROOT, "reqpool", "release-request.json")
if os.path.exists(REQ):
    os.remove(REQ)
    print("release-request.json deleted")
print("机器池回写完成: %d/%d 条 → 完成发布 v%s" % (hit, len(IDS), VER))

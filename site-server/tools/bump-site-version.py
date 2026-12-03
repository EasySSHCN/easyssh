#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
bump-site-version.py — EasySSH 官网版本号与更新记录一键 bump 工具。

规范（与 EasyRDP 同口径）：
  凡官网 html / api 变更，必须先运行本脚本更新 site-updates.json 官网版本号与
  《官网更新历史记录.md》，再进行发布（legacy-electron-v4/scripts/release.sh 的
  8/8 官网同步步骤已加 echo 卡点提醒；site-server/publish-site.sh 顶部已有规范注释）。

  EasySSH 官网版本号体系独立于客户端版本号（客户端如 5.2.x；官网如 2.7.0），
  存于 site/assets/data/site-updates.json 的 current 字段。

用法：
  python tools/bump-site-version.py --ver 2.7.1 --date 2026-12-01 \
      --summary "官网侧：xxx" \
      --item "标题一：明细一" \
      --item "标题二：明细二"

参数：
  --ver      新官网版本号（不带 v 前缀，如 2.7.1）
  --date     更新日期 YYYY-MM-DD
  --summary  条目一句话摘要
  --item     变更条目，可重复多条；格式「标题：明细」（首个「：」或冒号后为明细；
             无冒号则整串作为标题、明细为空）

自动完成（A + D）：
  1) site-server/site/assets/data/site-updates.json：
     current 更新 + updatedAt 更新 + total +1 + versions 头部插入新条目
     （结构 {ver,date,summary,items:[{title,detail}...]}，与现有条目一致）
  2) site-server/官网更新历史记录.md：文件末尾（最新条目位置）追加
     「## <date> 官网 v<ver>」小节，含 4 项结构化条目与部署说明
     （la.trae.show:4685 /www/wwwroot/easyssh.cn，publish-site.sh 逐文件发布）。

注意：
  - changelog.html / download.html 数据源为客户端版本（data/site-data.json /
    assets/data/site-data.en.json，客户端 5.x 版本体系），本脚本不改这两个文件；
    官网版本变更仅记录于 site-updates.json 与本文档。
  - 页面/接口的 html、php 改动本身仍需人工完成，本脚本只负责版本号与记录。
"""

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent  # EasySSH/
SITE = ROOT / "site-server" / "site"
JSON_PATH = SITE / "assets" / "data" / "site-updates.json"
DOC_MD = ROOT / "site-server" / "官网更新历史记录.md"

DEPLOY_NOTE = (
    "**部署说明**：la.trae.show:4685（SSH）webroot /www/wwwroot/easyssh.cn；"
    "页面级发布用 site-server/publish-site.sh 逐文件上传（该服务器无自动覆盖 cron，"
    "webroot 即终态）；整站发布用 site-server/deploy.sh。"
)


def parse_item(raw: str):
    """「标题：明细」→ (标题, 明细)；全角/半角冒号均识别。"""
    for sep in ("：", ":"):
        idx = raw.find(sep)
        if idx > 0:
            return raw[:idx].strip(), raw[idx + 1:].strip()
    return raw.strip(), ""


def bump_json(ver: str, date: str, summary: str, items):
    data = json.loads(JSON_PATH.read_text(encoding="utf-8"))
    old = data.get("current", "")
    data["current"] = ver
    data["updatedAt"] = date
    data["total"] = data.get("total", len(data.get("versions", []))) + 1
    entry = {
        "ver": ver,
        "date": date,
        "summary": summary,
        "items": [{"title": t, "detail": d} for t, d in items],
    }
    data["versions"].insert(0, entry)
    JSON_PATH.write_text(
        json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    # 回读校验
    chk = json.loads(JSON_PATH.read_text(encoding="utf-8"))
    if chk["current"] != ver or chk["versions"][0]["ver"] != ver:
        sys.exit("[json] 回读校验失败")
    print(f"[json] current {old} -> {ver}；versions 头部插入 1 条（total={chk['total']}）")


def bump_doc(ver: str, date: str, summary: str, items):
    lines = [f"## {date} 官网 v{ver}", ""]
    if summary:
        lines += [f"> {summary}", ""]
    for t, d in items:
        lines.append(f"- **{t}**：{d}" if d else f"- **{t}**")
    lines += ["", DEPLOY_NOTE, ""]
    section = "\n".join(lines)

    text = DOC_MD.read_text(encoding="utf-8")
    if f"官网 v{ver}" in text:
        print(f"[docs] 已存在「官网 v{ver}」小节，跳过追加")
        return
    # 最新条目位置 = 文件末尾（时间线按日期升序排列，最新在底部）
    if not text.endswith("\n"):
        text += "\n"
    text += section
    DOC_MD.write_text(text, encoding="utf-8")
    print(f"[docs] 已在末尾追加「## {date} 官网 v{ver}」小节")


def main():
    ap = argparse.ArgumentParser(
        description="EasySSH 官网版本 bump（site-updates.json current+versions / 官网更新历史记录.md 追加小节）"
    )
    ap.add_argument("--ver", required=True, help="新官网版本号，如 2.7.1")
    ap.add_argument("--date", required=True, help="更新日期 YYYY-MM-DD")
    ap.add_argument("--summary", required=True, help="条目摘要")
    ap.add_argument("--item", action="append", default=[], help="变更条目「标题：明细」，可多条")
    args = ap.parse_args()

    if not args.item:
        sys.exit("至少需要一条 --item")
    items = [parse_item(x) for x in args.item]

    bump_json(args.ver, args.date, args.summary, items)
    bump_doc(args.ver, args.date, args.summary, items)
    print("完成。请人工检查 site-updates.json 与官网更新历史记录.md。")


if __name__ == "__main__":
    main()

# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""示例 App 用的错误表，run.sh 编的时候跑：errors.py <仓库> <输出.json>
每个错误码 → detail＝作业层真的会送的句子（不是错误表的说明）、next＝作业层写的下一步。"""
import ast
import json
import sys
from pathlib import Path

ROOT, OUT = Path(sys.argv[1]), Path(sys.argv[2])
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "pack/jobs"))
import errors
import library

said = {}   # 错误码 → 作业层程序里带着这个码的第一句话
for path in sorted((ROOT / "pack/jobs").iterdir()):
    if path.suffix != ".py":
        continue
    for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
        if isinstance(node, ast.Call) and node.args and isinstance(node.args[0], ast.Constant) and isinstance(node.args[0].value, str):
            for k in node.keywords:
                if k.arg == "code" and isinstance(k.value, ast.Constant):
                    said.setdefault(k.value.value, node.args[0].value)

table = {}
for item in json.loads((ROOT / "launchers/shared/experience.v1.json").read_text(encoding="utf-8"))["errors"]["items"]:
    code = item["code"]
    detail = errors.PLAYER_REASON.get(code) or said.get(code) or item["title"]["zh-Hans"] + "：" + item["detail"]["zh-Hans"]
    table[code] = {"detail": detail, "next": errors.RECOVERY.get(code, "").replace("{0}", "示例 iPhone")}

# 下面几个在作业层里是拼出来的，照同样的拼法写：apple_login.py 直接用下一步；install.py「签名没成：工具原话；下一步」；library.py KEYS_CANNOT_DECRYPT
for code in ("apple_login_refused", "apple_server_unreachable", "two_factor_wrong", "apple_id_wrong"):
    table[code]["detail"] = table[code]["next"]
for code, tool in (("device_locked", "The device is locked"),
                   ("free_app_limit", "This device has reached the maximum number of installed apps using a free developer profile")):
    table[code]["detail"] = f"签名没成：{tool}；{table[code]['next']}"
table["content_unreadable"]["detail"] = library.KEYS_CANNOT_DECRYPT
OUT.write_text(json.dumps(table, ensure_ascii=False, indent=0), encoding="utf-8")

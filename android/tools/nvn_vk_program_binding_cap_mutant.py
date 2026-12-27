#!/usr/bin/env python3
"""把解析器的容量守卫去掉、并把循环条件恢复成改前写法（静默截断），产出反例变异体。

只给 tools/nvn_vk_program_binding_cap.sh 用：验证「去掉守卫就会静默丢绑定」的危险成立。
用法：nvn_vk_program_binding_cap_mutant.py <源码> <输出>
"""
import re
import sys
import pathlib
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / 'tools'))
from mutate import need  # 全仓共用的变异锚点检查：锚点次数不对报「变异未打入」退 3

src, dst = sys.argv[1], sys.argv[2]
text = open(src, encoding="utf-8").read()
block = re.search(r"\n        if \(\*count >= cap\) \{.*?\n        \}\n",
                  text, re.S)
if not block:
    raise SystemExit("找不到容量守卫块（源码结构变了？）")
text = text.replace(need(text, block.group(0), 'nvn_vk_program_binding_cap_mutant.py:16'), "\n    (void)what; (void)cap_note;\n", 1)
old_loop = "for (int i = 0; i < n; i++) {"
at = text.rfind("static int parse_binding_list(")   # 只动绑定表那一个循环（阶段表 / 读集的循环写法相同）
if at < 0 or old_loop not in text[at:]:
    raise SystemExit("找不到绑定解析循环（源码结构变了？）")
text = text[:at] + text[at:].replace(need(text[at:], old_loop, 'nvn_vk_program_binding_cap_mutant.py:21'), "for (int i = 0; i < n && *count < cap; i++) {", 1)
open(dst, "w", encoding="utf-8").write(text)

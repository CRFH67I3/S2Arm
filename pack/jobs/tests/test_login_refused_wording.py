#!/usr/bin/env python3
"""苹果在核密码之前拒收登录（HTTP 5xx / SRP -29004）的失败卡文案单测。
期望按规则手写，不读被测文案来生成：
  ① Mac、Windows 两处的「下一步」、卡片标题与说明、Impactor 引导页释义，对 5xx 和 -29004 的登录原文一律给新说法：
     说明写「和你的密码对不对无关」，下一步叫玩家不用改密码、别反复重输、隔 10 分钟以上再试；不再叫玩家「更新到最新版」。
     不写「在核对密码之前」：5xx 也会出在 SRP complete 那一步（12-26 查 10 天诊断，Impactor 窗口登录 5xx 21 次里 9 次在 complete）。
  ② -20970（账号或密码不对）仍给原来的密码提示，不带新说法。
  ③ es / fr / ja / zh-Hant 的翻译表都有新文案的键，旧键已删。
负对照：把 -29004 归到 apple_id_wrong、或把 -20970 归到 apple_login_refused（两类混在一起）→ ① 或 ② 红。
"""
import json, os, sys, unittest

H = os.path.dirname(os.path.abspath(__file__)); J = os.path.dirname(H); ROOT = os.path.dirname(os.path.dirname(J))
sys.path.insert(0, J)
import impactor   # noqa: E402
from errors import recovery   # noqa: E402

RAW_REFUSED = [
    'Authentication SRP error -29004: possible environment mismatch.',   # #3416 玩家诊断原文
    'Error: HTTP request error 503 attempting to connect to https://gsa.apple.com/grandslam/GsService2',   # D-KF34 / #1798
]
RAW_WRONG = 'Authentication SRP error -20970: Your account information was entered incorrectly.'   # 11-04 Windows 出包机原文

UNRELATED = "和你的密码对不对无关"
NO_RETYPE = "不用改密码，也别反复重输"
BEFORE_CHECK = ("核对密码之前", "核对账号密码之前", "还没核对")
WAIT = "隔 10 分钟以上再登录"
PASSWORD_HINT = "Apple ID 或密码不对"


def _load(rel):
    with open(os.path.join(ROOT, rel), encoding='utf-8') as f:
        return json.load(f)


def _experience(code):
    doc = _load('launchers/shared/experience.v1.json')
    found = []

    def walk(x):
        if isinstance(x, dict):
            if x.get('code') == code and 'title' in x:
                found.append(x)
            for v in x.values():
                walk(v)
        elif isinstance(x, list):
            for v in x:
                walk(v)
    walk(doc)
    assert len(found) == 1, (code, len(found))
    return found[0]


class RefusedWording(unittest.TestCase):
    def test_refused_gets_new_wording_on_mac_and_windows(self):
        for raw in RAW_REFUSED:
            code = impactor.explain(raw)
            for windows in (False, True):
                with self.subTest(raw=raw[:40], windows=windows):
                    text = recovery(code, packaged=True, windows=windows)
                    for want in (NO_RETYPE, WAIT):
                        self.assertIn(want, text)
                    for claim in BEFORE_CHECK:
                        self.assertNotIn(claim, text)
                    self.assertNotIn("更新到最新版", text)
                    self.assertNotIn(PASSWORD_HINT, text)

    def test_wrong_password_keeps_password_hint(self):
        code = impactor.explain(RAW_WRONG)
        for windows in (False, True):
            with self.subTest(windows=windows):
                text = recovery(code, packaged=True, windows=windows)
                self.assertIn(PASSWORD_HINT, text)
                for new in (NO_RETYPE, WAIT):
                    self.assertNotIn(new, text)

    def test_card_title_and_detail(self):
        for raw in RAW_REFUSED:
            e = _experience(impactor.explain(raw))
            self.assertIn("暂时拒收", e['title']['zh-Hans'])
            self.assertIn(UNRELATED, e['detail']['zh-Hans'])
            for claim in BEFORE_CHECK:
                self.assertNotIn(claim, e['detail']['zh-Hans'])
            self.assertNotIn("before checking", e['detail']['en'])
            self.assertIn("temporarily", e['title']['en'])
        e = _experience(impactor.explain(RAW_WRONG))
        self.assertNotIn("暂时拒收", e['title']['zh-Hans'])
        self.assertNotIn(UNRELATED, e['detail']['zh-Hans'])

    def test_impactor_guide_covers_both(self):
        guide = _load('pack/jobs/impactor_guide.json')
        rows = []

        def walk(x):
            if isinstance(x, dict):
                if 'match' in x and 'code' in x:
                    rows.append(x)
                for v in x.values():
                    walk(v)
            elif isinstance(x, list):
                for v in x:
                    walk(v)
        walk(guide)
        for needle in ('-29004', '503'):
            hit = [r for r in rows if needle in r['match']]
            self.assertEqual(len(hit), 1, needle)
            self.assertEqual(hit[0]['code'], 'apple_login_refused')
            self.assertIn("隔 10 分钟以上", hit[0]['means']['zh-Hans'])
            self.assertIn("nothing to do with whether", hit[0]['means']['en'])
            self.assertNotIn("before checking", hit[0]['means']['en'])
        wrong = [r for r in rows if '-20970' in r['match']]
        self.assertEqual(len(wrong), 1)
        self.assertNotIn("10 分钟", wrong[0]['means']['zh-Hans'])

    def test_translations_follow(self):
        zh = recovery('apple_login_refused', packaged=True, windows=False)
        e = _experience('apple_login_refused')
        for lang in ('es', 'fr', 'ja', 'zh-Hant'):
            table = {}

            def walk(x):
                if isinstance(x, dict):
                    for k, v in x.items():
                        if isinstance(v, str):
                            table[k] = v
                        else:
                            walk(v)
            walk(_load(f'launchers/shared/l10n/{lang}.json'))
            with self.subTest(lang=lang):
                for key in (zh, e['title']['zh-Hans'], e['detail']['zh-Hans']):
                    self.assertIn(key, table)
                self.assertIn("10", table[zh])
                self.assertFalse([k for k in table if k.startswith("苹果的登录服务器拒收了这次登录请求")])


if __name__ == '__main__':
    unittest.main()

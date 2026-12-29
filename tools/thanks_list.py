#!/usr/bin/env python3
"""README 联合开发者名单补新人（11-09 维护方：README 写「感谢每一位提交过 PR 或 Issue 的人」，名单不全这句话就是假的）。

用法：python3 tools/thanks_list.py [--write] [--events <json>] [--profiles <json>]
  取公开仓全部 Issue / PR 的作者（gh api，含已关闭），每人取首次贡献时间；去掉机器人（类型 Bot / 名字带 [bot]）和维护方账号（OWN）；
  README.zh-CN.md 与 README.md 联合开发者那一行里没有的人，按首次贡献时间接在现有名单后面（已有的人顺序不动）。
  显示名照 DISPLAY 表改写（链接仍是原账号）。不带 --write 只列出要补的人；--write 两份 README 一起改。--events 给一份 [{"login","created_at","type"}] 代替 gh（单测用）。
  同时算一份名单档 launchers/macos/Branding/contributors.json（Mac 启动器的致谢卡用，随包带走，App 不查 GitHub）：账号、显示名、开没开过 PR、首次贡献时间；
  记下已取到的最新 created_at，下次只取这之后有更新的（since 比的是更新时间，旧的会重复回来，按账号合并）；没有这份或读不出就取全部。
  --write 时另取每个人在 GitHub 上填的显示名（没填就用账号；DISPLAY 表里的一律用打码的）。查不到的账号沿用原来的名字。
  不取头像（12-28：包里不带任何人的头像图片，致谢卡用首字母圆标）。--profiles 给一份 {"账号": {"name"}} 代替 gh（单测用）。
  先提 Issue、后来才开 PR 的人合并时改成开过 PR。README 里有、GitHub 上查不到 PR / Issue 的人也列，没有时间、排最后。
  发版前合入运维跑一遍补新人；不进门禁。退出码：0 成功（含没有新人）；1 读不到 / 改不成（README 里找不到名单行等）。
"""
import argparse, json, re, subprocess, sys
from pathlib import Path

REPO = 'jhaizhou-ops/S2Arm'
OWN = {'jhaizhou-ops'}   # 维护方自己的账号，不进致谢
# 显示名改写表：账号名本身是粗口等不宜在 README 里明文显示的，照样列出（「每一位」仍成立）、链接保留原账号，只把显示文字打码；
#   星号转义（\*），免得 Markdown 当成强调。再遇到同类往这里加，不在名单里删人
DISPLAY = {
    'fucknima': r'f\*\*\*\*\*\*\*',   # 11-09 维护方定：用户名是粗口（#145 的报告者）
    'FuckyouBB': r'F\*\*\*\*\*\*\*\*',   # 11-22：用户名是粗口，同上口径（照样列出、链接保留原账号、只打码显示文字）
}
ROOT = Path(__file__).resolve().parent.parent
PEOPLE = ROOT / 'launchers/macos/Branding/contributors.json'
FILES = [(ROOT / 'README.zh-CN.md', '- **联合开发者**：', '。'), (ROOT / 'README.md', '- **Co-developers**:', '.')]
LINK = re.compile(r'\[@[^\]]+\]\(https://github\.com/([^)/]+)\)')   # 按链接里的账号认人（显示名可能被改写）


def events(path, since=''):
    if path:
        return json.loads(Path(path).read_text(encoding='utf-8'))
    out = subprocess.run(['gh', 'api', '--paginate', f'repos/{REPO}/issues?state=all&per_page=100&sort=created&direction=asc' + (f'&since={since}' if since else ''),
                          '--jq', '.[] | {login: .user.login, created_at: .created_at, type: .user.type, pr: (.pull_request != null)}'],
                         capture_output=True, text=True, stdin=subprocess.DEVNULL)
    if out.returncode:
        sys.exit(f'【红】thanks_list：gh 读不到 {REPO} 的 Issue / PR（{out.stderr.strip()[:200]}）')
    return [json.loads(l) for l in out.stdout.splitlines() if l.strip()]


def load_people():
    try:
        d = json.loads(PEOPLE.read_text(encoding='utf-8'))
        return d['since'], {p['login'].lower(): p for p in d['people']}
    except (OSError, ValueError, KeyError, TypeError):
        return '', {}


def merge(people, evs):
    """把取到的 Issue / PR 并进名单（按账号去重，大小写不分）：首次时间取最早、开过一次 PR 就算 PR"""
    for e in evs:
        lg = e['login']
        if e.get('type') == 'Bot' or lg.endswith('[bot]') or lg in OWN:
            continue
        p = people.setdefault(lg.lower(), dict(login=lg, first=e['created_at'], pr=False))
        p['first'] = min(p['first'] or e['created_at'], e['created_at'])
        p['pr'] = p['pr'] or bool(e.get('pr'))


def profiles(path, logins):
    """{账号小写: {name}}；查不到的账号不在里面。一次查 100 人，部分账号不存在时 gh 退出码非 0、其余照样有"""
    if path:
        return {k.lower(): v for k, v in json.loads(Path(path).read_text(encoding='utf-8')).items()}
    out = {}
    for i in range(0, len(logins), 100):
        part = logins[i:i + 100]
        query = 'query{' + ' '.join(f'u{j}:user(login:{json.dumps(lg)}){{name}}' for j, lg in enumerate(part)) + '}'
        r = subprocess.run(['gh', 'api', 'graphql', '-f', 'query=' + query], capture_output=True, text=True, stdin=subprocess.DEVNULL)
        try:
            data = json.loads(r.stdout)['data']
        except (ValueError, KeyError):
            sys.exit(f'【红】thanks_list：gh 读不到显示名（{r.stderr.strip()[:200]}）')
        out.update({lg.lower(): dict(name=u['name']) for j, lg in enumerate(part) if (u := (data or {}).get(f'u{j}'))})
    return out


def shown_name(person, profile):
    lg = person['login']
    if lg in DISPLAY:
        return DISPLAY[lg].replace('\\', '')
    if profile is None:
        return person.get('name') or lg
    return ' '.join((profile.get('name') or '').split())[:40] or lg


def ordered(people):
    return sorted(people.values(), key=lambda p: (not p['first'], p['first'], p['login']))


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--write', action='store_true')
    ap.add_argument('--events')
    ap.add_argument('--profiles')
    a = ap.parse_args()
    texts = {}
    for p, head, end in FILES:
        s = p.read_text(encoding='utf-8')
        lines = [l for l in s.splitlines() if l.startswith(head)]
        if len(lines) != 1 or not lines[0].endswith(end):
            sys.exit(f'【红】thanks_list：{p.name} 里联合开发者那一行不是正好 1 行、或不以「{end}」结尾')
        texts[p] = (s, lines[0], end)
    haves = [LINK.findall(line) for _, line, _ in texts.values()]
    if haves[0] != haves[1]:
        sys.exit('【红】thanks_list：中英两份 README 的现有名单不一致，先对齐再补')
    since, people = load_people()
    evs = events(a.events, since)
    merge(people, evs)
    have = {h.lower() for h in haves[0]}
    add = [p['login'] for p in ordered(people) if p['first'] and p['login'].lower() not in have]
    print(f'现有 {len(haves[0])} 人，要补 {len(add)} 人' + (f'：{", ".join(add)}' if add else ''))
    if a.write and add:
        tail = ''.join(f', [@{DISPLAY.get(lg, lg)}](https://github.com/{lg})' for lg in add)
        for p, (s, line, end) in texts.items():
            p.write_text(s.replace(line, line[:-len(end)] + tail + end, 1), encoding='utf-8')
        print('已写入 README.zh-CN.md、README.md')
    if a.write:
        for lg in haves[0]:
            people.setdefault(lg.lower(), dict(login=lg, first='', pr=False))
        found = {} if a.events and not a.profiles else profiles(a.profiles, [p['login'] for p in ordered(people)])
        rows = [dict(login=p['login'], name=shown_name(p, found.get(p['login'].lower())), pr=p['pr'], first=p['first']) for p in ordered(people)]
        PEOPLE.parent.mkdir(parents=True, exist_ok=True)
        PEOPLE.write_text(json.dumps(dict(since=max([since] + [e['created_at'] for e in evs]), people=rows), ensure_ascii=False, indent=0) + '\n', encoding='utf-8')
        print(f'已写入 {PEOPLE.name}：开过 PR {sum(p["pr"] for p in rows)} 人，问题反馈 {sum(not p["pr"] for p in rows)} 人')
    return 0


if __name__ == '__main__':
    sys.exit(main())

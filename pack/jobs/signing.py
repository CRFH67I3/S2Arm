#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""每台设备自己的签署设置，和把设备从这台电脑移除（Mac 启动器的「签署管理」）。

设备记录 signing = {mode: appleId | devCert | external, account, team, teamName}，玩家按过「套用」才写；用自己的证书时选哪一张仍记在证书库的 devices。
没写过 = 从现有资料当场推出来（wanted），不搬资料、不改旧文件：退回旧版照常能用，Windows 启动器不写也不读。
套用只记下设置，手机上的 S2Arm 要等「更新 S2Arm」才换签：换之前，推游戏、备份、恢复仍对着手机上现在那一份（SHELL_OPS 之外不用还没生效的设置）。

请求带 default 的 signingInfo / signingSet 读写新设备的默认：就是大家共用的那份签名方式、选中的 Apple ID 和它记着的团队，不另存一份。

作业：signingInfo（只读；带 online 才连手机、连苹果）、signingSet、phoneRemoveApp（删手机上的一个 S2Arm）、deviceForget（从清单移除，可一并删掉设备上的 S2Arm）。"""
import atexit
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import devcert
import install
import layout
from core import Cancelled, Failure, atomic, make_dirs, read
from errors import device_of, on_device

MODES = ("appleId", "devCert", "external")
SHELL_OPS = ("installUpdate",)   # 会重签通用 S2Arm 的作业：套用过、还没生效的设置从这里开始用
NOT_CHOSEN = re.compile(r"S2A_TEAM_NOT_CHOSEN:[^\n]*?none is chosen: ([^\n]+)")   # plumesign 补丁 0007：几个团队、一个都没点名时照实列出来
TEAM_ITEM = re.compile(r"(.+?) \(([A-Z0-9]{10})\)(?:; |$)")


# ---- 这台用什么签 ----

def saved(rec):
    s = rec.get("signing")
    return s if isinstance(s, dict) and s.get("mode") in MODES else None


def _entry(c, udid):
    """证书库里这台选过的那张（还在才算）"""
    s = devcert.store(c)
    eid = s["devices"].get(devcert._udid(udid))
    return eid if eid in s["entries"] else None


def pending(c, rec, udid=""):
    """套用过、手机上的 S2Arm 还是旧签法装的（要「更新 S2Arm」一次才换过去）"""
    s = saved(rec)
    if not s or not rec.get("shellId") or s["mode"] == "external":
        return False
    was = (rec.get("signed") or {}).get("mode")
    if was in MODES and was != s["mode"]:
        return True
    if s["mode"] == "devCert":
        eid = _entry(c, udid)
        want = (devcert.store(c)["entries"].get(eid) or {}).get("bundleId") if eid else None
        return bool(want) and want != rec.get("bundleId")
    team = install.installed_team(rec)
    return bool(s.get("team") and team and s["team"].upper() != team)


def wanted(c, rec, udid=""):
    """这次作业给这台用的签署设置 → {mode, account, team, teamName}；mode 为 None = 照全局设置（新设备、别的工具装的）。
    手机上那份和全局设置不同时以手机上那份为准；例外：玩家给这台选过证书、而且全局正在用证书"""
    s = saved(rec)
    if s and (c.operation in SHELL_OPS or not pending(c, rec, udid)):
        return dict(s)
    signed = rec.get("signed") if isinstance(rec.get("signed"), dict) else {}
    if not s and _entry(c, udid) and devcert.active(c):   # 自己设过的那台，等更新时照手机上那份，不看全局
        return dict(mode="devCert")
    import host_update
    mode = host_update._sign_mode(c, rec, signed) if signed else None
    if mode == "devCert" and not devcert.store(c)["entries"]:
        mode = None   # 证书已经从这台电脑删掉了
    out = dict(mode=mode if mode in ("appleId", "devCert") else None)
    team = install.installed_team(rec)
    if out["mode"] != "devCert" and team:
        out["team"] = team
        mine = [a for a in accounts(c) if a["team"].upper() == team]
        if mine:
            out["account"] = next((a for a in mine if a["selected"]), mine[0])["account"]
    return out


def adopt(c, key):
    """作业认出 Mac 上要处理的设备后调：之后读签名方式、Apple ID、团队都按这台的设置（devcert.active、impactor 的账号存档与团队）。换一台就重来"""
    close_account(c)
    c.device_sign = c.device_team = None
    if install.host_platform() != "mac":
        return
    rec = layout.load_device(c, key)
    account = c.r.get("account") if c.r.get("account") and c.operation == "phoneIdentity" else None
    if account:   # 传送证书点名了用哪个 Apple ID：就是它，不看这台的设置、不换成导入的证书，团队也不改用手机上原来那个（install.keep_installed_team）
        mine = next((a for a in accounts(c) if a["account"] == account), None)
        if not mine:
            raise Failure(install.APPLE_SIGN_IN, code="apple_not_signed_in")
        c.device_sign, c.device_team = "appleId", mine["team"].upper() or None
        use_account(c, account)
        return
    want = wanted(c, rec, key)
    c.device_sign = want["mode"] if want.get("mode") in ("appleId", "devCert") else None
    if c.device_sign == "devCert":
        devcert.ready(c)
        return
    if want.get("account"):
        use_account(c, want["account"])
    if saved(rec) and want.get("team"):
        c.device_team = want["team"].upper()


# ---- 这次作业换一个 Apple ID ----
# plumesign 只用账号存档里选中的那个，没有参数可以点名。这里给它一份临时的数据目录：账号存档换成选中 account 的，其余都是指回原处的链接，
# 所以不动全局选中的账号，同时在跑的别的作业也不受影响。

def _plume_dir(c):
    install.plume_home(c)
    return Path(install.win_install_mod(c).impactor.data_base()) / "PlumeImpactor"


def _store(place):
    got = read(place / "accounts.json", {})
    return got if isinstance(got, dict) and isinstance(got.get("accounts"), dict) else dict(accounts={})


def accounts(c):
    """这台电脑登录过的 Apple ID → [{account, team, teamName, selected}]"""
    if install.host_platform() != "mac":
        return []
    s = _store(_plume_dir(c))
    return [dict(account=k, team=str(v.get("team_id") or ""), teamName=v.get("first_name") or "", selected=k == s.get("selected_account"))
            for k, v in s["accounts"].items() if isinstance(v, dict)]


def _view(real, account, blank=False):
    """临时数据目录（blank：账号存档里不写团队、不给看私钥，用来问「这个账号在哪几个团队里」）"""
    for old in real.parent.glob(".account-*"):   # 作业被强行结束时留下的（正常结束都自己清）
        if time.time() - old.stat().st_mtime > 86400:
            shutil.rmtree(old, ignore_errors=True)
    root = Path(tempfile.mkdtemp(prefix=".account-", dir=real.parent))
    os.chmod(root, 0o700)
    place = root / "PlumeImpactor"
    place.mkdir()
    for p in real.iterdir():
        if p.name != "accounts.json" and not (blank and p.name == "keys"):
            (place / p.name).symlink_to(p, target_is_directory=p.is_dir())
    s = _store(real)
    s["selected_account"] = account
    if blank:
        s["accounts"][account] = dict(s["accounts"][account], team_id="")
    atomic(place / "accounts.json", s)
    os.chmod(place / "accounts.json", 0o600)
    return root


def _close_view(root, real, account, blank=False):
    """工具写过的东西放回原处：会话状态文件整个放回；账号存档只并回这一个账号，不动选中的是谁"""
    place = root / "PlumeImpactor"
    try:
        for p in place.iterdir():
            if not p.is_symlink() and p.name != "accounts.json" and not (blank and p.name == "keys"):
                if not (real / p.name).is_dir():
                    os.replace(p, real / p.name)
        mine, all_ = _store(place)["accounts"].get(account), _store(real)
        if not blank and mine and all_["accounts"].get(account) not in (None, mine):
            all_["accounts"][account] = mine
            atomic(real / "accounts.json", all_)
            os.chmod(real / "accounts.json", 0o600)
    except OSError as e:
        print(f"[s2a] 账号临时目录没并回去：{e}", file=sys.stderr)
    shutil.rmtree(root, ignore_errors=True)


def use_account(c, account):
    """之后本作业用这个 Apple ID；就是选中的那个、或这台电脑没登录过它 → 不用换"""
    real = _plume_dir(c)
    s = _store(real)
    if account == s.get("selected_account") or account not in s["accounts"]:
        return
    root = _view(real, account)
    c.plume_view = (root, real, account)
    install.plume_home(c)
    atexit.register(close_account, c)


def close_account(c):
    got = getattr(c, "plume_view", None)
    if got:
        c.plume_view = None
        _close_view(*got)
        install.plume_home(c)


def select(c, account, team=None, name=None):
    """新设备默认用这个 Apple ID、这个团队：改账号存档里选中的是谁、它记着的团队。装过的手机照样用机上那个团队（install.keep_installed_team）"""
    place = _plume_dir(c) / "accounts.json"
    s = _store(place.parent)
    s["selected_account"] = account
    if team and str(s["accounts"][account].get("team_id") or "").upper() != team:
        s["accounts"][account] = dict(s["accounts"][account], team_id=team, first_name=name or team)
    atomic(place, s)
    os.chmod(place, 0o600)


def keep_team(c, was):
    """重新登录后，账号存档里的团队会变回苹果清单里的第一个。登录前选的那个（was = accounts 的一行）还进得去就放回去"""
    now = next((a for a in accounts(c) if a["account"] == (was or {}).get("account")), None)
    if not now or not was["team"] or now["team"].upper() == was["team"].upper():
        return
    teams, trouble = list_teams(c, now["account"])
    found = next((t for t in teams if t["id"].upper() == was["team"].upper()), None)
    if found and not trouble:
        current = next((a["account"] for a in accounts(c) if a["selected"]), None)
        select(c, now["account"], found["id"].upper(), found["name"])
        if current and current != now["account"]:
            select(c, current)


def list_teams(c, account):
    """苹果那边这个 Apple ID 的团队 → ([{id, name}], 失败码或 None)。只读：借「列证书」那条命令，几个团队、没点名时它会照实列出来；
    只有一个团队就是存档里那个。问不到（没联网、登录过期、工具旧）→ 存档里那个加失败码"""
    W = install.win_install_mod(c)
    real = _plume_dir(c)
    mine = next((a for a in accounts(c) if a["account"] == account), None)
    if not mine:
        return [], "apple_not_signed_in"
    known = [dict(id=mine["team"], name=mine["teamName"])] if mine["team"] else []
    exe = install.plumesign_exe(c, W)
    if not exe or not W.team_arg(exe):
        return known, "tool_missing"
    root = _view(real, account, blank=True)
    try:
        p = subprocess.run([exe, "account", "certificates"], capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=120,
                           stdin=subprocess.DEVNULL, env=dict(W.impactor.plume_env(), XDG_CONFIG_HOME=str(root)))
    except (OSError, subprocess.SubprocessError):
        return known, "apple_server_unreachable"
    finally:
        _close_view(root, real, account, blank=True)
    text = (p.stdout or "") + (p.stderr or "")
    hit = NOT_CHOSEN.search(text)
    if hit:
        return [dict(id=i, name=n) for n, i in TEAM_ITEM.findall(hit[1].strip())] or known, None
    if p.returncode == 0:
        return known, None
    make_dirs(c.logs)
    (c.logs / f"{c.task}-teams.log").write_text(_teams_log(text, account, known), encoding="utf-8")
    return known, W.impactor.explain(text) or "job_failed"


def _teams_log(text, account, known):
    """列团队失败时留在作业日志里的工具原文（诊断包会带走）：先过共用脱敏（邮箱、路径、人名），再按值抹掉这个 Apple ID 与已知的团队号，
    「名字 (团队号)」里的团队号也抹掉；最后留末尾 4000 字"""
    from core import shared_redact
    out = shared_redact().redact_text(text, people=True)
    for value, tag in [(account, "[EMAIL]")] + [(t.get("id"), "[TEAM_ID]") for t in known]:
        if value:
            out = out.replace(value, tag)
    return re.sub(r"\([A-Z0-9]{10}\)", "([TEAM_ID])", out)[-4000:]


def brief(c, key, rec, now, choose=False):
    """总控台、设置里那一行要的（只读本机，不连手机）：{mode, team, teamName, account, pending, cert}。now = 手机上那份现在是怎么签的（host_update._sign_mode）"""
    s = saved(rec)
    want = dict(s) if s else wanted(c, rec, key)
    mode = want.get("mode") or (now if not choose else None) or install.chosen_sign_mode(c)
    out = dict(mode=mode, pending=pending(c, rec, key))
    if mode == "appleId":
        rows = accounts(c)
        mine = next((a for a in rows if a["account"] == want.get("account")), None) or next((a for a in rows if a["selected"]), None)
        team = want.get("team") or (mine or {}).get("team")
        out.update(account=want.get("account") or (mine or {}).get("account"), team=team,
                   teamName=want.get("teamName") or ((mine or {}).get("teamName") if mine and mine["team"] == team else "") or "")
    elif mode == "devCert":
        store = devcert.store(c)
        eid = devcert.resolve(c, key, store)
        prof = devcert._profile_at(devcert.entry_dir(c, eid) / "profile.mobileprovision") or {} if eid else {}
        meta = store["entries"].get(eid) or {}
        end = prof.get("ExpirationDate")
        out.update(team=meta.get("teamId"), teamName=meta.get("teamName") or "", cert=eid, certExpires=end.strftime("%Y-%m-%d") if hasattr(end, "strftime") else "")
    return out


# ---- 作业 signingInfo / signingSet ----

def _device(c):
    key = (c.r.get("device") or "").strip()
    if not key:
        raise Failure("没说是哪台设备。", code="job_failed")  # 非玩家句（界面按清单发，不会缺）
    return key


def info(c):
    """作业 signingInfo：{device 或 default, tv?, account?, online?} → 这台的签署设置、能选的账号 / 团队 / 证书、设备上的各个 S2Arm。
    不带 online 只读本机，立刻有；带 online 再向苹果问团队（account 给了就问那个账号的）、现查设备上装着哪几个"""
    fresh = c.r.get("default") is True
    key = "" if fresh else _device(c)
    if c.r.get("tv") is True:
        import tvos
        return tvos.signing_info(c, key)
    online = c.r.get("online") is True
    rec = {} if fresh else layout.load_device(c, key)
    c.operation = SHELL_OPS[0]   # 显示的是下一次装 S2Arm 会用的设置（套用过的也算）
    want = {} if fresh else wanted(c, rec, key)
    rows = accounts(c)
    account = c.r.get("account") or want.get("account") or next((a["account"] for a in rows if a["selected"]), None)
    mine = next((a for a in rows if a["account"] == account), None)
    teams, trouble = (list_teams(c, account) if account else ([], None)) if online else ([dict(id=mine["team"], name=mine["teamName"])] if mine and mine["team"] else [], None)
    team = want.get("team") if not c.r.get("account") else None
    if team and online and not trouble and team not in {t["id"] for t in teams}:
        team = None   # 这个账号已经进不去原来的团队
    team = team or (mine or {}).get("team") or (teams[0]["id"] if teams else None)
    free = _team_free(c, rec)
    for t in teams:
        t["free"] = free.get(t["id"])
    name = next((t["name"] for t in teams if t["id"] == team), "") or (want.get("teamName") if want.get("team") == team else "") or ""
    return dict(device=key, mode=want.get("mode") or install.chosen_sign_mode(c), account=account, team=team, teamName=name, free=free.get(team),
                saved=saved(rec) is not None, pending=pending(c, rec, key), accounts=rows, teams=teams, problem=trouble,
                certs=devcert.listing(c, key), cert=devcert._shown(c, devcert.store(c)) if fresh else devcert.resolve(c, key),
                identity=None if fresh else identity_name(c, rec, key, rows), apps=[] if fresh else apps(c, key, rec, online))


def identity_name(c, rec, key, rows):
    """现在按「传送证书」会交出去的是哪个团队的那张（同 install._identity_source 的取法，不看窗口里还没套用的选择）→ 团队名；没有能交的 → None"""
    op, c.operation = c.operation, "phoneIdentity"   # 套用过、还没换签的设置这时不算（SHELL_OPS）
    try:
        want = wanted(c, rec, key)
    finally:
        c.operation = op
    if want.get("mode") == "devCert" or want.get("mode") != "appleId" and devcert.active(c):
        e = devcert.store(c)["entries"].get(devcert.resolve(c, key)) or {}
        return e.get("teamName") or e.get("teamId") or None
    mine = next((a for a in rows if (a["account"] == want["account"] if want.get("account") else a["selected"])), None)
    if not mine:
        return None
    W = install.win_install_mod(c)
    team = next((t for t in (want.get("team"), mine["team"]) if t and W.key_fingerprint(t)), None)
    return team and (mine["teamName"] if team == mine["team"] else want.get("teamName")) or team


def _team_free(c, rec):
    """团队是免费还是付费：Xcode 的团队表里有标，这台装过的看签好的包；都没有 → 不在表里（界面不写）"""
    out = {t["id"]: bool(t["free"]) for t in install.xcode_teams(c.env()) if t.get("name")}
    team, signed = install.installed_team(rec), rec.get("signed") or {}
    if team and signed.get("mode") != "devCert" and isinstance(signed.get("free"), bool):
        out.setdefault(team, signed["free"])
    return out


def apps(c, key, rec, online=False):
    """设备上的各个通用 S2Arm → [{bundleId, team, version, mine（这台电脑装的）, using, games（几款；不知道 = None）}]；LiveContainer 里的也列（多一个 name）"""
    import livecontainer
    inside = livecontainer.app_rows(rec)
    others = {k: v for k, v in (rec.get("otherApps") or {}).items() if isinstance(v, dict)}
    own = rec.get("bundleId") if rec.get("shellId") else None
    found = install.installed_s2arm_on(c, key, rec) if online else None
    if found is None:
        ids = dict.fromkeys([x for x in [own, *others, rec.get("externalBundleId")] if x])
        found = [dict(bundleId=b, team=None, version=rec.get("appVersion") if b == own else rec.get("externalAppVersion") if b == rec.get("externalBundleId") else None) for b in ids]
    if inside:   # 和总览同一个判断（livecontainer.overview）：用着里面的就不是外面的；都没选过 → 哪个都不算
        using = None if any(a["using"] for a in inside) else rec.get("chosenBundleId")
    else:
        using = current_app(rec) if len(found) > 1 else found[0]["bundleId"] if found else None
    out = []
    for a in found:
        bid = a["bundleId"]
        held = rec.get("games") if same(bid, current_app(rec)) else next((v.get("games") or {} for k, v in others.items() if same(k, bid)), None)
        mine = same(bid, own) or any(same(k, bid) and not v.get("external") for k, v in others.items())
        out.append(dict(bundleId=bid, team=a.get("team") or install.installed_team(dict(bundleId=bid)), version=a.get("version"), mine=mine, using=same(bid, using),
                        games=len(held) if held is not None else None))
    return out + inside


def same(a, b):
    return bool(a) and str(a).lower() == str(b or "").lower()


def current_app(rec):
    """记录里 games / identity / usage 说的是哪个 S2Arm：玩家选过的 > 这台电脑装的 > 别的工具装的"""
    return rec.get("chosenBundleId") or (rec.get("bundleId") if rec.get("shellId") else None) or rec.get("externalBundleId") or None


OF_APP = ("games", "identity", "usage")   # 设备记录里跟着某一个 S2Arm 走的几项（同 install.forget_other_app）


def switch_app(rec, bid):
    """改用另一个 S2Arm：原来那个的游戏记录收进 otherApps，这个以前的拿回来（没有就是空的，按没推过算）→ 新记录"""
    was = current_app(rec)
    if not was or same(was, bid):
        return rec
    others = dict(rec.get("otherApps") or {})
    kept = {k: rec[k] for k in OF_APP if rec.get(k)}
    if not (same(was, rec.get("bundleId")) and rec.get("shellId")):
        kept["external"] = True
    others[was] = kept
    back = next((others.pop(k) for k in list(others) if same(k, bid)), None) or {}
    return {**{k: v for k, v in rec.items() if k not in OF_APP}, "otherApps": others, **{k: v for k, v in back.items() if k in OF_APP}}


def apply(c):
    """作业 signingSet：{device 或 default, tv?, mode, account?, team?, teamName?, cert?} → 记下这台的签署设置；{pending} = 手机上的 S2Arm 要更新一次才换过去"""
    fresh = c.r.get("default") is True
    key = "" if fresh else _device(c)
    if c.r.get("tv") is True:
        import tvos
        return tvos.signing_set(c, key)
    mode = c.r.get("mode")
    if mode not in MODES:
        raise Failure("签名方式只能是 Apple ID、自己的证书或自己用别的工具签。", code="job_failed")  # 非玩家句
    out = dict(mode=mode, at=time.time())
    if mode == "appleId":
        account, team = c.r.get("account"), str(c.r.get("team") or "").upper()
        if account and account not in {a["account"] for a in accounts(c)}:
            raise Failure(install.APPLE_SIGN_IN, code="apple_not_signed_in")
        if team and not re.fullmatch(r"[A-Z0-9]{10}", team):
            raise Failure("Team ID 要是 10 位大写字母或数字，可以在 Xcode 的账户页或 Apple 开发者网站查到。", code="xcode_account_missing")
        out.update({k: v for k, v in dict(account=account, team=team, teamName=c.r.get("teamName")).items() if v})
        if fresh and account:
            select(c, account, team, c.r.get("teamName"))
    if fresh:   # 证书那一种不挑哪一张：每台第一次连上时自己选
        install.sign_mode_set(c)
        return dict(pending=False)
    if mode == "devCert":
        with devcert._locked(c):
            s = devcert.store(c)
            eid = c.r.get("cert") or devcert.resolve(c, key, s)
            if eid not in s["entries"]:
                raise Failure("没有这张证书。" if c.r.get("cert") else "还没导入开发者证书。", code="devcert_missing")
            s["devices"][devcert._udid(key)] = eid
            devcert._write(c, s)
    rec = dict(layout.load_device(c, key), signing=out)
    layout.save_device(c, key, rec)
    return dict(device=key, pending=pending(c, rec, key))


# ---- 删设备上的 S2Arm / 从清单移除 ----

def _phone(c):
    """要删东西的那台（不要 Apple ID、不要证书）→ (设备键, 包名 → 手机对象)"""
    if install.host_platform() == "mac":
        dev = install.phone(c)
        udid = install.udid_of(c, dev["id"])
        return udid or dev["id"], lambda bid: install.ExternalPhone(c, bid, dev, udid)
    ph = install.WinPhone(c)
    return ph.key, lambda bid: install.app_phone(ph, bid, standalone=False)


def _held(c, ap):
    """这个 App 里有哪几款（文档根和资源根下的游戏号目录）。列不出就停下：不知道有哪些存档，不能删"""
    found = set()
    with tempfile.TemporaryDirectory(dir=c.private) as w:
        cl = ap.client(w)
        for root in (install.DOCS_GAMES, install.PACK_GAMES, install.PACK_GAMES_ALT):
            rc, out = cl.call("ls", root)
            if rc and not install.dir_missing(out):
                raise Failure(on_device("读不出这台 {0} 上有哪些游戏，什么都没删：确认它连着、已解锁，再试一次。", device_of(c)), code="device_not_ready", internal=str(out)[-300:])
            if not rc:
                found |= {n.strip().rstrip("/").upper() for n in out.splitlines()}
    return sorted(g for g in found if install.GID_RE.fullmatch(g))


NO_BACKUP = "{1} 的存档没有备份成功，{0} 上的东西都还没删。"


def _backup_all(c, targets, names):
    """删之前把每一款的存档拉回电脑。skipBackup 里的款是玩家看过原因、选了仍然删的；别的款没备份成就停下，什么都不删"""
    skip = {str(g).upper() for g in c.r.get("skipBackup") or []}
    todo = [(ap, g) for ap, games in targets for g in games]
    c.strict_backup = True
    done = 0
    for n, (ap, g) in enumerate(todo):
        c.check()
        c.emit("progress", names.get(g) or g, current=g, done=n, total=len(todo), unit="games")
        try:
            done += bool(install.backup_with_index(c, ap, g))
        except Cancelled:
            raise
        except Failure as e:
            c.check()
            if g not in skip:
                raise Failure(on_device(NO_BACKUP, device_of(c)).replace("{1}", names.get(g) or g), code="save_backup_failed",
                              facts=dict(gameId=g, locked=e.code == "device_locked" or install.phone_locked(c, ap) is True), internal=getattr(e, "internal", "") or str(e)) from e
            install.note(c, f"{g} 的存档没备份成，玩家选了仍然删除：{e}")  # 非玩家句
    return done


def _names(c):
    return {str(g.get("id", "")).upper(): g.get("name") or g.get("id") for g in c.catalog()["games"]}


def _uninstall(c, ap):
    with tempfile.TemporaryDirectory(dir=c.private) as w:
        rc, out = ap.client(w).call("uninstall", "-")
    if rc and "ApplicationLookupFailed" not in out and "not installed" not in out.lower():
        raise Failure(on_device("没能从 {0} 上删掉 S2Arm：确认它连着、已解锁，再试一次。", device_of(c)), code="container_purge_failed", internal=out[-300:])


def _not_running(c, aps):
    for ap in aps:
        try:
            running = ap.app_running()
        except Exception:   # noqa: BLE001 —— 判不清照常删
            running = None
        if running is True:
            raise Failure(on_device("先在 {0} 上退出 S2Arm，再删。", device_of(c)), code="phone_app_running")


def _without_app(rec, bid):
    """记录里去掉一个已经删掉的 S2Arm。包名留着：下次装还是这个团队"""
    out = dict(rec, otherApps={k: v for k, v in (rec.get("otherApps") or {}).items() if not same(k, bid)},
               apps={g: v for g, v in (rec.get("apps") or {}).items() if not same((v or {}).get("bundleId"), bid)})
    if same(current_app(rec), bid):
        for k in OF_APP:
            out.pop(k, None)
    if same(rec.get("bundleId"), bid):
        out["shellId"] = ""
        if isinstance(rec.get("signed"), dict):   # 设备名字记在这里，留着；签名时刻和到期跟着 App 没了
            out["signed"] = {k: v for k, v in rec["signed"].items() if k not in ("at", "expires")}
    for k in ("chosenBundleId", "externalBundleId"):
        if same(rec.get(k), bid):
            out.pop(k, None)
    out.pop("pendingChoice", None)
    return out


def remove_app(c):
    """作业 phoneRemoveApp：{device, bundleId, skipBackup?}：先把里面每一款的存档备份到电脑，再从手机上删掉这个 S2Arm（连里面的游戏）"""
    want = str(c.r.get("bundleId") or "").strip()
    if not want:
        raise Failure("没说要删哪一个 S2Arm。", code="job_failed")  # 非玩家句
    with install.packer_phone_lock(c):
        c.begin("找 iPhone", 1, 3)
        key, app = _phone(c)
        ap = app(want)
        _not_running(c, [ap])
        c.begin("备份存档到这台电脑", 2, 3, key="phone_save_backup")
        saves = _backup_all(c, [(ap, _held(c, ap))], _names(c))
        with install.install_guard(c, final=True):
            install.install_started(c)
            c.begin("删除手机上的 S2Arm", 3, 3, key="phone_app_remove")
            _uninstall(c, ap)
            rec = _without_app(layout.load_device(c, key), want)
            layout.save_device(c, key, rec)
    return dict(device=key, removed=want, backups=saves)


def forget(c):
    """作业 deviceForget：{device, tv?, uninstall?, skipBackup?}。缺省只从这台电脑的清单拿掉，设备、游戏、存档都不碰：记录加 removedAt 留着，
    下次再连上时整份接回来（host_update.phone_overview / tvos.devices_job）。uninstall：先备份存档、删掉设备上所有的 S2Arm，再连记录一起删"""
    key = _device(c)
    if c.r.get("tv") is True:
        import tvos
        return tvos.forget_tv(c, key)
    if c.r.get("uninstall") is not True:
        layout.save_device(c, key, mark_removed(layout.load_device(c, key), key in install.online_devices(c)))
        return dict(device=key, uninstalled=[])
    with install.packer_phone_lock(c):
        c.begin("找 iPhone", 1, 4)
        found, app = _phone(c)
        if found != key:
            raise Failure(on_device("要移除的这台 {0} 没连着：连上它再试。", device_of(c)), code="device_not_connected")
        bids = _all_s2arm(c, key)
        aps = [app(b) for b in bids]
        _not_running(c, aps)
        c.begin("备份存档到这台电脑", 2, 4, key="phone_save_backup")
        saves = _backup_all(c, [(ap, _held(c, ap)) for ap in aps], _names(c))
        with install.install_guard(c, final=True):
            install.install_started(c)
            c.begin("删除手机上的 S2Arm", 3, 4, key="phone_app_remove")
            for ap in aps:   # 删一个记一个：中途断开时，记录和手机上还剩的对得上
                _uninstall(c, ap)
                layout.save_device(c, key, _without_app(layout.load_device(c, key), ap.bid))
            c.begin("从清单移除", 4, 4, key="device_forget")
            layout.device_path(c, key).unlink(missing_ok=True)
            _drop_cert_choice(c, key)
    return dict(device=key, uninstalled=bids, backups=saves)


def _all_s2arm(c, udid):
    """手机上所有的 S2Arm：通用的、一款一个的、别的工具装的（认法同 install.installed_s2arm_on）"""
    with tempfile.TemporaryDirectory(dir=c.private) as w:
        rows = install.devpush_client(c, udid, "-", w).apps()
    if rows is None:
        raise Failure(on_device("读不出这台 {0} 上装了哪些 App：确认它连着、已解锁，再试一次。", device_of(c)), code="device_not_ready")
    main = install.main_executable(c)
    return [r[0] for r in rows if r[0].lower().startswith(install.S2ARM_BID_PREFIX) or r[1] == main
            or (r[4].strip().lower() if len(r) > 4 else "") in ("container", "standalone")]


def _drop_cert_choice(c, udid):
    with devcert._locked(c):
        s = devcert.store(c)
        if s["devices"].pop(devcert._udid(udid), None):
            devcert._write(c, s)


def mark_removed(rec, online):
    """removedOnline：移除时还连着，先藏到拔掉再接上为止"""
    out = dict(rec, removedAt=time.time())
    out.pop("removedOnline", None)
    return dict(out, removedOnline=True) if online else out


def seen_again(rec, online):
    """移除过的设备这次查连接的结果 → 要写回的新记录，不变 → None"""
    if rec.get("removedOnline"):
        return None if online else {k: v for k, v in rec.items() if k != "removedOnline"}
    return {k: v for k, v in rec.items() if k != "removedAt"} if online else None

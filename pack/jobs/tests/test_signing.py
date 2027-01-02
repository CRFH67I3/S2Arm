# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors
"""每台设备的签署设置、删手机上的 S2Arm、从清单移除（pack/jobs/signing.py，电视那半在 tvos.py）。手机是替身，不碰真设备、不连苹果；期望按构造手写。
会丢存档的几条先写：没备份成就什么都不删、备份途中取消什么都不删、删 App 失败记录还在、玩家点名的那一款才放过。"""
import json
import os
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import devcert  # noqa: E402
import diag  # noqa: E402
import host_update  # noqa: E402
import install  # noqa: E402
import layout  # noqa: E402
import signing  # noqa: E402
import tvos  # noqa: E402
from core import Cancelled, Failure, atomic  # noqa: E402
from tests.jobcase import JobCase  # noqa: E402

G, H = "0100ABCD00010000", "0100ABCD00020000"
KEY = "PHONE-1"
T1, T2 = "ABCDE12345", "FGHIJ67890"
MINE, OTHER = f"io.s2arm.games.{T1.lower()}", "io.s2arm.games.zzzzz99999.alt"


class FakeClient:
    def __init__(self, ph):
        self.ph = ph

    def call(self, verb, arg):
        w = self.ph.world
        w.log.append((verb, self.ph.bid))
        if verb == "ls":
            if w.offline:
                return 1, "device not found"
            games = w.saves.get(self.ph.bid)
            return (0, "\n".join(games)) if arg == install.DOCS_GAMES and games else (1, "s2a: no such file")
        if w.uninstall_fails:
            return 1, "device disconnected"
        w.saves.pop(self.ph.bid, None)
        return 0, ""


class FakePhone:
    def __init__(self, world, bid):
        self.world, self.bid, self.key, self.dev = world, bid, KEY, None

    def client(self, w):
        return FakeClient(self)

    def app_running(self):
        return self.world.running


class World:
    """手机上的样子：{包名: [游戏号]}"""
    def __init__(self, saves):
        self.saves, self.log, self.backed = saves, [], []
        self.offline = self.uninstall_fails = self.running = False
        self.bad, self.on_backup = {}, None

    def backup(self, c, ph, g):
        if self.on_backup:
            self.on_backup(g)
        if g in self.bad:
            raise self.bad[g]
        self.backed.append((ph.bid, g))
        return Path("x")

    def removed(self):
        return [b for v, b in self.log if v == "uninstall"]


class PhoneCase(JobCase):
    def setUp(self):
        super().setUp()
        atomic(self.c.library / "catalog.json", dict(schema=1, games=[dict(id=G, name="甲"), dict(id=H, name="乙")]))
        self.w = World({MINE: [G, H], OTHER: [H]})
        self.online = {KEY: "usb"}
        layout.save_device(self.c, KEY, dict(shellId="S1", bundleId=MINE, games={G: {}, H: {}}, identity=dict(x=1), signed=dict(at=1.0, mode="appleId", device="示例手机"),
                                              otherApps={OTHER: dict(games={H: {}}, external=True)}, externalBundleId=OTHER))
        for p in (patch.object(signing, "_phone", lambda c: (KEY, lambda b: FakePhone(self.w, b))),
                  patch.object(signing, "_all_s2arm", lambda c, k: sorted(self.w.saves)),
                  patch.object(install, "backup_with_index", self.w.backup),
                  patch.object(install, "phone_locked", lambda c, ph: False),
                  patch.object(install, "dir_missing", lambda out: "no such file" in out),
                  patch.object(install, "online_devices", lambda c, *a, **k: self.online)):
            p.start(); self.addCleanup(p.stop)

    def ask(self, **r):
        self.c.r.update(dict(device=KEY, skipBackup=[], uninstall=False, tv=False), **r)

    def rec(self):
        return layout.load_device(self.c, KEY)

    def fails(self, job, code):
        with self.assertRaises(Failure) as e:
            job(self.c)
        self.assertEqual(e.exception.code, code)
        return e.exception


class RemoveApp(PhoneCase):
    def test_backs_up_every_game_then_removes(self):
        self.ask(bundleId=MINE)
        got = signing.remove_app(self.c)
        self.assertEqual(self.w.backed, [(MINE, G), (MINE, H)])
        self.assertEqual((self.w.removed(), got["backups"]), ([MINE], 2))
        r = self.rec()
        self.assertEqual((r["shellId"], r["bundleId"], r.get("games") or None, r["signed"]), ("", MINE, None, dict(mode="appleId", device="示例手机")))
        self.assertIn(OTHER, r["otherApps"], "另一个 S2Arm 的记录不动")

    def test_failed_backup_removes_nothing(self):
        self.w.bad[H] = Failure("锁屏", code="device_locked")
        self.ask(bundleId=MINE)
        before = self.rec()
        e = self.fails(signing.remove_app, "save_backup_failed")
        self.assertEqual(e.facts, dict(gameId=H, locked=True))
        self.assertIn("乙", str(e))
        self.assertEqual((self.w.removed(), self.rec()), ([], before))

    def test_player_accepts_one_game_only(self):
        self.w.bad = {G: Failure("坏", code="save_backup_failed"), H: Failure("坏", code="save_backup_failed")}
        self.ask(bundleId=MINE, skipBackup=[G])
        self.assertEqual(self.fails(signing.remove_app, "save_backup_failed").facts["gameId"], H, "没点名的那款照样停下")
        self.assertEqual(self.w.removed(), [])
        self.ask(bundleId=MINE, skipBackup=[G, H])
        signing.remove_app(self.c)
        self.assertEqual(self.w.removed(), [MINE])

    def test_cancel_while_backing_up_removes_nothing(self):
        def stop(g):
            if g == H:
                raise Cancelled()
        self.w.on_backup = stop
        self.ask(bundleId=MINE, skipBackup=[G, H])
        before = self.rec()
        with self.assertRaises(Cancelled):
            signing.remove_app(self.c)
        self.assertEqual((self.w.removed(), self.rec()), ([], before))

    def test_unreadable_game_list_removes_nothing(self):
        self.w.offline = True
        self.ask(bundleId=MINE)
        self.fails(signing.remove_app, "device_not_ready")
        self.assertEqual(self.w.removed(), [])

    def test_running_app_is_left_alone(self):
        self.w.running = True
        self.ask(bundleId=MINE)
        self.fails(signing.remove_app, "phone_app_running")
        self.assertEqual((self.w.backed, self.w.removed()), ([], []))

    def test_failed_uninstall_keeps_record(self):
        self.w.uninstall_fails = True
        self.ask(bundleId=MINE)
        before = self.rec()
        self.fails(signing.remove_app, "container_purge_failed")
        self.assertEqual(self.rec(), before)

    def test_cloud_copy_does_not_stand_in_for_the_backup(self):
        """平常装机时，云端有快照就照装；接着要删原件时不行"""
        self.c.strict_backup = True
        with patch.object(install, "cloud_save_copy", return_value=__import__("time").localtime()), self.assertRaises(Failure) as e:
            install.save_backup_stuck(self.c, G, "读不到")
        self.assertEqual(e.exception.code, "save_backup_failed")


class Forget(PhoneCase):
    def test_list_only_touches_nothing_on_the_phone(self):
        self.ask()
        self.assertEqual(signing.forget(self.c)["uninstalled"], [])
        self.assertEqual((self.w.log, self.w.backed), ([], []))
        self.assertEqual(layout.devices(self.c), [])
        kept = dict(layout.devices(self.c, removed=True))[KEY]
        self.assertEqual((kept["bundleId"], sorted(kept["games"])), (MINE, [G, H]))

    def test_comes_back_after_unplug_and_replug(self):
        self.ask()
        signing.forget(self.c)
        r = self.rec()
        self.assertIsNone(signing.seen_again(r, True), "一直插着：不马上又冒出来")
        r = signing.seen_again(r, False)
        self.assertTrue(r["removedAt"])
        back = signing.seen_again(r, True)
        self.assertNotIn("removedAt", back)
        self.assertNotIn("removedOnline", back)

    def test_offline_removal_comes_back_on_first_connect(self):
        self.online = {}
        self.ask()
        signing.forget(self.c)
        self.assertNotIn("removedAt", signing.seen_again(self.rec(), True))

    def test_uninstall_backs_up_all_apps_first(self):
        self.ask(uninstall=True)
        got = signing.forget(self.c)
        self.assertEqual(sorted(self.w.backed), sorted([(MINE, G), (MINE, H), (OTHER, H)]))
        self.assertEqual(got["uninstalled"], sorted([MINE, OTHER]))
        self.assertFalse(layout.device_path(self.c, KEY).exists())

    def test_one_failed_backup_keeps_every_app(self):
        self.w.bad[H] = Failure("坏", code="save_backup_failed")
        self.ask(uninstall=True)
        self.fails(signing.forget, "save_backup_failed")
        self.assertEqual(self.w.removed(), [])
        self.assertTrue(layout.device_path(self.c, KEY).exists())

    def test_failed_uninstall_keeps_device(self):
        self.w.uninstall_fails = True
        self.ask(uninstall=True)
        self.fails(signing.forget, "container_purge_failed")
        self.assertEqual(self.rec()["shellId"], "S1")

    def test_wrong_phone_connected(self):
        self.ask(uninstall=True, device="PHONE-2")
        self.fails(signing.forget, "device_not_connected")
        self.assertEqual((self.w.backed, self.w.removed()), ([], []))


class Settings(PhoneCase):
    def setUp(self):
        super().setUp()
        for p in (patch.object(install, "host_platform", return_value="mac"), patch.dict(os.environ)):
            p.start(); self.addCleanup(p.stop)
        self.place = Path(self.c.private) / "plumesign/PlumeImpactor"
        (self.place / "keys").mkdir(parents=True)
        self.store = dict(selected_account="a@example.com", accounts={
            "a@example.com": dict(email="a@example.com", first_name="甲团队", team_id=T1),
            "b@example.com": dict(email="b@example.com", first_name="乙团队", team_id=T2)})
        atomic(self.place / "accounts.json", self.store)

    def on_disk(self):
        return json.loads((self.place / "accounts.json").read_text())

    def test_old_record_follows_what_is_installed(self):
        self.assertEqual(signing.wanted(self.c, self.rec(), KEY), dict(mode="appleId", team=T1, account="a@example.com"))
        self.assertIsNone(signing.wanted(self.c, {}, KEY)["mode"], "新设备照全局设置")

    def test_change_waits_for_the_next_shell_install(self):
        self.ask(mode="appleId", account="b@example.com", team=T2, teamName="乙团队")
        self.assertTrue(signing.apply(self.c)["pending"])
        self.c.operation = "install"
        self.assertEqual(signing.wanted(self.c, self.rec(), KEY)["team"], T1, "没更新之前，推游戏还对着手机上那份")
        self.c.operation = "installUpdate"
        self.assertEqual(signing.wanted(self.c, self.rec(), KEY)["team"], T2)
        layout.save_device(self.c, KEY, dict(self.rec(), bundleId=f"io.s2arm.games.{T2.lower()}"))
        self.assertFalse(signing.pending(self.c, self.rec(), KEY))

    def test_unknown_account_and_bad_team(self):
        self.ask(mode="appleId", account="nobody@example.com", team=T1)
        self.fails(signing.apply, "apple_not_signed_in")
        self.ask(mode="appleId", account="a@example.com", team="短")
        self.fails(signing.apply, "xcode_account_missing")
        self.ask(mode="devCert", account=None, team=None)
        self.fails(signing.apply, "devcert_missing")
        self.assertNotIn("signing", self.rec())

    def test_other_account_for_one_job_leaves_the_selected_one(self):
        signing.use_account(self.c, "b@example.com")
        view = Path(os.environ[install.win_install_mod(self.c).impactor.PLUME_HOME_ENV]) / "PlumeImpactor"
        self.assertNotEqual(view, self.place)
        s = json.loads((view / "accounts.json").read_text())
        self.assertEqual((s["selected_account"], self.on_disk()), ("b@example.com", self.store))
        s["accounts"]["b@example.com"]["team_id"] = "CCCCCCCCCC"
        atomic(view / "accounts.json", s)
        (view / "keys" / "new").write_text("k")
        (view / "state.plist").write_text("s")
        signing.close_account(self.c)
        now = self.on_disk()
        self.assertEqual((now["selected_account"], now["accounts"]["b@example.com"]["team_id"]), ("a@example.com", "CCCCCCCCCC"))
        self.assertEqual(((self.place / "keys/new").read_text(), (self.place / "state.plist").read_text()), ("k", "s"))
        self.assertEqual(list(self.place.parent.glob(".account-*")), [])

    def test_adopt_resets_for_the_next_phone(self):
        layout.save_device(self.c, "PHONE-2", dict(shellId="S1", bundleId=f"io.s2arm.games.{T2.lower()}", signed=dict(mode="appleId")))
        signing.adopt(self.c, "PHONE-2")
        self.assertIsNotNone(self.c.plume_view)
        signing.adopt(self.c, KEY)
        self.assertIsNone(self.c.plume_view)
        self.assertEqual(self.c.device_sign, "appleId")

    def test_device_choice_beats_global_certificate(self):
        with patch.object(devcert, "store", return_value=dict(active=True, entries=dict(E={}), devices={})):
            self.assertTrue(devcert.active(self.c))
            self.c.device_sign = "appleId"
            self.assertFalse(devcert.active(self.c))

    def test_named_account_is_the_one_delivered(self):
        """传送证书点名了账号：不换成导入的证书，不改用手机上原来那个团队"""
        self.c.operation = "phoneIdentity"
        with patch.object(devcert, "store", return_value=dict(active=True, entries=dict(E={}), devices={})):
            self.ask(account="b@example.com")
            signing.adopt(self.c, KEY)
            self.assertFalse(devcert.active(self.c))
        W = install.win_install_mod(self.c)
        self.assertEqual((W.impactor.selected_account(), W.impactor.selected_team(), self.c.device_team), ("b@example.com", T2, T2))
        self.assertIsNone(install.keep_installed_team(self.c, W, KEY), "手机上那份是甲团队的，也不换")
        self.assertEqual(self.on_disk(), self.store)
        self.ask(account="nobody@example.com")
        with self.assertRaises(Failure) as e:
            signing.adopt(self.c, KEY)
        self.assertEqual(e.exception.code, "apple_not_signed_in", "没登录过它：报错，不换成别的账号")

    def test_info_names_the_certificate_that_would_be_delivered(self):
        self.ask(account=None)
        self.assertIsNone(signing.info(self.c)["identity"], "没有私钥：没有能交的")
        for t in (T1, T2):
            (self.place / "keys" / t).mkdir(); (self.place / "keys" / t / "key.pem").write_text(t)
        self.assertEqual(signing.info(self.c)["identity"], "甲团队")
        self.ask(mode="appleId", account="b@example.com", team=T2, teamName="乙团队")
        signing.apply(self.c)
        self.ask(account=None)
        self.assertEqual(signing.info(self.c)["identity"], "甲团队", "套用了、手机上还没换签：交的还是原来那张")
        store = dict(active=True, entries=dict(E=dict(teamId="TEAMFIXC", teamName="证书团队")), devices={})
        layout.save_device(self.c, KEY, dict(signed=dict(mode="external")))
        with patch.object(devcert, "store", return_value=store), patch.object(devcert, "listing", return_value=[]), patch.object(devcert, "resolve", return_value="E"):
            self.assertEqual(signing.info(self.c)["identity"], "证书团队")

    def test_new_device_default_is_the_shared_choice(self):
        self.ask(default=True, device=None)
        got = signing.info(self.c)
        self.assertEqual((got["mode"], got["account"], got["team"], got["apps"]), ("appleId", "a@example.com", T1, []))
        self.ask(default=True, device=None, mode="appleId", account="b@example.com", team=T1, teamName="甲团队")
        signing.apply(self.c)
        s = self.on_disk()
        self.assertEqual((s["selected_account"], s["accounts"]["b@example.com"]["team_id"], s["accounts"]["a@example.com"]), ("b@example.com", T1, self.store["accounts"]["a@example.com"]))
        self.assertEqual((self.place / "accounts.json").stat().st_mode & 0o777, 0o600)
        self.ask(default=True, device=None, mode="external", account=None, team=None)
        signing.apply(self.c)
        self.assertEqual(install.chosen_sign_mode(self.c), "external")

    def test_new_device_default_refuses_what_cannot_be_used(self):
        for sent, code in ((dict(mode="appleId", account="nobody@example.com", team=T1), "apple_not_signed_in"), (dict(mode="devCert", account=None, team=None), "devcert_missing")):
            self.ask(default=True, device=None, **sent)
            self.fails(signing.apply, code)
        self.assertEqual(self.on_disk(), self.store)

    def test_new_device_default_leaves_configured_devices_alone(self):
        """自己设过的、只装过没设过的、设过还没更新的三台：换掉默认的账号、团队、签名方式，每一台要用的设置都不变"""
        layout.save_device(self.c, "SET", dict(self.rec(), signing=dict(mode="appleId", account="a@example.com", team=T1, teamName="甲团队")))
        layout.save_device(self.c, "WAITING", dict(self.rec(), signing=dict(mode="appleId", account="b@example.com", team=T2, teamName="乙团队")))
        self.c.operation = "install"
        look = lambda: [signing.wanted(self.c, layout.load_device(self.c, k), k) for k in (KEY, "SET", "WAITING")]
        records = lambda: [layout.load_device(self.c, k) for k in (KEY, "SET", "WAITING")]
        before, kept = look(), records()
        self.ask(default=True, device=None, mode="appleId", account="b@example.com", team=T2, teamName="乙团队")
        signing.apply(self.c)
        self.assertEqual((look(), records()), (before, kept))
        with patch.object(devcert, "store", return_value=dict(active=True, entries=dict(E={}), devices={devcert._udid("WAITING"): "E"})):
            self.assertEqual(look()[1:], before[1:], "默认改成证书，设过的两台也不跟着换")

    def test_installed_phone_keeps_its_team_after_the_default_changes(self):
        self.ask(default=True, device=None, mode="appleId", account="a@example.com", team=T2, teamName="乙团队")
        signing.apply(self.c)
        W = install.win_install_mod(self.c)
        self.addCleanup(W.impactor.use_team, None)
        with patch.object(W, "team_arg", return_value=True), patch.object(W, "team_reachable", return_value=True), patch.object(W, "plumesign_path", return_value="/x/plumesign"):
            signing.adopt(self.c, KEY)
            self.assertEqual(install.keep_installed_team(self.c, W, KEY), T1)
            layout.save_device(self.c, "NEW", {})
            signing.adopt(self.c, "NEW")
            install.keep_installed_team(self.c, W, "NEW")
            self.assertEqual(W.impactor.selected_team(), T2, "新设备用默认的团队")

    def test_signing_in_again_keeps_the_chosen_team(self):
        was = signing.accounts(self.c)[1]
        s = self.on_disk()
        s["accounts"]["b@example.com"]["team_id"] = "CCCCCCCCCC"
        atomic(self.place / "accounts.json", s)
        with patch.object(signing, "list_teams", return_value=([dict(id="CCCCCCCCCC", name="丙"), dict(id=T2, name="乙团队")], None)):
            signing.keep_team(self.c, was)
        self.assertEqual(self.on_disk(), self.store)
        atomic(self.place / "accounts.json", s)
        with patch.object(signing, "list_teams", return_value=([dict(id="CCCCCCCCCC", name="丙")], None)):
            signing.keep_team(self.c, was)
        self.assertEqual(self.on_disk(), s, "已经进不去原来的团队：照登录后的")

    def test_adopt_does_nothing_off_the_mac(self):
        with patch.object(install, "host_platform", return_value="windows"):
            signing.adopt(self.c, KEY)
        self.assertIsNone(self.c.device_sign)

    def teams(self, rc, text):
        run = lambda *a, **k: signing.subprocess.CompletedProcess(a, rc, "", text)
        W = install.win_install_mod(self.c)
        with patch.object(install, "plumesign_exe", return_value="/x/plumesign"), patch.object(W, "team_arg", return_value=True), patch.object(signing.subprocess, "run", run):
            return signing.list_teams(self.c, "a@example.com")

    def test_team_list_reads_the_tools_own_words(self):
        text = f"Error: S2A_TEAM_NOT_CHOSEN: this Apple ID is in 2 teams and none is chosen: Example (Old) ({T1}); Example Studio ({T2})\n"
        self.assertEqual(self.teams(1, text), ([dict(id=T1, name="Example (Old)"), dict(id=T2, name="Example Studio")], None))
        self.assertEqual(self.teams(0, ""), ([dict(id=T1, name="甲团队")], None))
        known, code = self.teams(1, "boom")
        self.assertEqual(known, [dict(id=T1, name="甲团队")])
        self.assertTrue(code)
        self.assertEqual(self.on_disk(), self.store, "只读")

    def test_team_list_failure_log_has_no_apple_id_or_team(self):
        # 12-28：列团队失败时作业日志留工具原文末尾 4000 字，诊断包会带走。期望（手写）：日志里没有任何 x@y.z 形状的地址，
        #   没有这个账号的团队号、括号里列出的别的团队号；工具说的错误本身留着
        text = (f"Error: login as a@example.com failed; contact admin@example.org for team Example Studio ({T2})\n"
                f"plumesign: account a@example.com team {T1}: HTTP 500 server error\n")
        _, code = self.teams(1, text)
        self.assertTrue(code)
        log = (self.c.logs / f"{self.c.task}-teams.log").read_text(encoding="utf-8")
        self.assertNotRegex(log, r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+")
        self.assertNotIn(T1, log); self.assertNotIn(T2, log)
        self.assertIn("HTTP 500 server error", log)

    def test_apps_with_and_without_the_phone(self):
        rows = {a["bundleId"]: a for a in signing.apps(self.c, KEY, self.rec())}
        self.assertEqual((rows[MINE]["mine"], rows[MINE]["using"], rows[MINE]["games"]), (True, True, 2))
        self.assertEqual((rows[OTHER]["mine"], rows[OTHER]["using"], rows[OTHER]["games"]), (False, False, 1))

    def test_apps_inside_livecontainer_are_listed_and_can_be_switched_both_ways(self):
        import livecontainer
        lc = dict(id="lc:one", displayName="LiveContainer / S2Arm / one")
        rec = dict(self.rec(), **{livecontainer.KEY: [lc], livecontainer.SELECTED: lc, "chosenBundleId": MINE,
                                  livecontainer.STATE: {"lc:one": dict(ledger={G: dict(state="present"), H: dict(state="removed")})}})
        rows = {a["bundleId"]: a for a in signing.apps(self.c, KEY, rec)}
        self.assertEqual({b: a["using"] for b, a in rows.items()}, {MINE: False, OTHER: False, "lc:one": True}, "用着里面的：外面的都不算使用中")
        self.assertEqual((rows["lc:one"]["mine"], rows["lc:one"]["games"], rows["lc:one"]["name"]), (False, 1, lc["displayName"]))
        rec.pop(livecontainer.SELECTED)
        self.assertEqual([a["bundleId"] for a in signing.apps(self.c, KEY, rec) if a["using"]], [MINE], "换回外面选过的那个")
        rec.pop("chosenBundleId"); rec.pop(livecontainer.STATE)
        rows = signing.apps(self.c, KEY, rec)
        self.assertEqual([a["bundleId"] for a in rows if a["using"]], [], "都没选过：和总览一样，还要选")
        self.assertIsNone(rows[-1]["games"], "没读过里面的清单：不写几款")

    def test_switching_app_carries_each_games_record(self):
        r = signing.switch_app(self.rec(), OTHER)
        self.assertEqual((sorted(r["games"]), sorted(r["otherApps"][MINE]["games"])), ([H], [G, H]))
        back = signing.switch_app(dict(r, chosenBundleId=OTHER), MINE)
        self.assertEqual((sorted(back["games"]), back["identity"]), ([G, H], dict(x=1)))


TV = dict(identifier="TV-ID", hardwareProperties=dict(platform="tvOS", deviceType="appleTV", productType="AppleTV14,1", udid="TV-UDID", reality="physical"),
          deviceProperties=dict(name="客厅", osVersionNumber="26.1"), connectionProperties=dict(transportType="localNetwork", pairingState="paired"))


class ForgetTV(PhoneCase):
    def setUp(self):
        super().setUp()
        self.bid = tvos.tv_bundle_id(T1)
        self.states, self.removed_tv = {}, []
        tvos.save_rec(self.c, "TV-UDID", dict(shellId="S", bundleId=self.bid, games={G: {}, H: {}}))

        def devicectl(c, *a, **k):
            if a[:3] == ("device", "info", "apps"):
                return 0, dict(result=dict(apps=[dict(bundleIdentifier=self.bid), dict(bundleIdentifier="com.example.x")])), ""
            if a[:3] == ("device", "uninstall", "app"):
                self.removed_tv.append(a[-1]); return 0, {}, ""
            raise AssertionError(a)
        for p in (patch.object(diag, "devicectl", devicectl), patch.object(tvos, "pick", lambda c, want=None: TV),
                  patch.object(tvos, "_listing", lambda c, d, b, s: {f"{G}/a": [1, 1]}),
                  patch.object(tvos, "backup_game", lambda c, d, b, g: dict(state=self.states.get(g, "backed-up")))):
            p.start(); self.addCleanup(p.stop)

    def test_backup_then_remove(self):
        self.ask(device="TV-UDID", tv=True, uninstall=True)
        got = signing.forget(self.c)
        self.assertEqual((got["backups"], self.removed_tv), (2, [self.bid]))
        self.assertFalse(tvos.rec_path(self.c, "TV-UDID").exists())

    def test_failed_backup_removes_nothing(self):
        self.states[H] = "unreachable"
        self.ask(device="TV-UDID", tv=True, uninstall=True)
        self.assertEqual(self.fails(signing.forget, "save_backup_failed").facts["gameId"], H)
        self.assertEqual(self.removed_tv, [])
        self.assertTrue(tvos.rec_path(self.c, "TV-UDID").exists())

    def test_team_of_this_tv(self):
        self.assertEqual(tvos.device_team(tvos.load_rec(self.c, "TV-UDID")), T1)
        self.ask(device="TV-UDID", tv=True, team=T2.lower(), teamName="乙团队")
        self.assertTrue(signing.apply(self.c)["pending"])
        self.assertEqual(tvos.device_team(tvos.load_rec(self.c, "TV-UDID")), T2)


if __name__ == "__main__":
    unittest.main()

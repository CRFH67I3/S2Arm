"""选择新位置（N58）：在玩家选的文件夹里找缺原件的几款，同一份才改记位置。全是合成文件，读取器换成按文件内容（JSON）回包信息的假件。"""
import json
import os
import unittest
from unittest import mock

from jobcase import JobCase
from core import Cancelled, Context, Failure, atomic
import library
import relink

A, B, OTHER = "0100000000001000", "0100000000002000", "0100000000003000"


def package(gid, kind="base", version=0, display="1.0.0"):
    tid = {"base": gid, "update": gid[:-3] + "800", "dlc": gid[:-4] + gid[-4] + "001"}[kind]
    return dict(titleId=tid, baseId=gid, type=kind, version=version, display=display, name="示例", guestIsa="aarch64", builds={},
                contentIds=[f"{int(tid, 16) + version:032x}"])


def write(path, *packages):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(packages))
    return path


class Relink(JobCase):
    def setUp(self):
        super().setUp()
        self.read = []
        def inspect(c, source, icons, *a, **k):
            self.read.append(source.name)
            text = source.read_text()
            if text == "broken": raise Failure("坏了", code="content_invalid")
            return json.loads(text)
        self.enterContext(mock.patch.object(library, "inspect", inspect))
        self.old, self.new = self.root / "gone", self.root / "new"
        self.new.mkdir()

    def catalog(self, **games):
        """游戏号 → [(包, 文件名)]；文件写到新位置，登记的旧位置不存在"""
        rows = []
        for gid, files in games.items():
            packages = []
            for p, name in files:
                body = json.dumps([p])
                packages.append({k: v for k, v in p.items() if k != "contentIds"} | dict(
                    path=str(self.old / name), size=len(body), sha256=library.source_identity([p], len(body))))
            rows.append(dict(id=gid[1:], name="示例", display="", packages=packages, hidden=False))
        atomic(self.c.library / "catalog.json", dict(schema=1, games=rows))

    def run_job(self, *paths, ids=(A, B)):
        self.events = []
        c = Context(self.request | dict(operation="relink", gameIds=list(ids), paths=[str(p) for p in (paths or [self.new])]))
        emit = c.emit
        c.emit = lambda kind="progress", *a, **k: (self.events.append(k["relink"]) if "relink" in k else None, emit(kind, *a, **k))[1]
        return relink.relink(c)

    def paths(self, gid):
        return [p["path"] for g in self.c.catalog()["games"] if g["id"] == gid for p in g["packages"]]

    def test_finds_both_and_stops_reading(self):
        a, b = package(A), package(B)
        self.catalog(**{"g" + A: [(a, "a.nsp")], "g" + B: [(b, "b.nsp")]})
        write(self.new / "sub/renamed.nsp", a); write(self.new / "sub/deep/b.nsp", b)
        for i in range(3): write(self.new / f"0-other{i}.nsp", package(OTHER, display="long name " * (i + 1)))
        self.assertEqual(self.run_job(), dict(found=[B, A], older={}, missing=[]))
        self.assertEqual(self.paths(A), [str((self.new / "sub/renamed.nsp").resolve())])
        self.assertEqual(self.read, ["b.nsp", "renamed.nsp"], "大小对得上的先读，找齐就停")
        self.assertEqual([g["id"] for g in self.c.catalog()["games"]], [A, B], "别的游戏不加进来")
        self.assertEqual([e["found"] for e in self.events][-1], [B, A])

    def test_all_files_of_a_game_are_needed(self):
        base, dlc = package(A), package(A, "dlc")
        self.catalog(**{"g" + A: [(base, "a.nsp"), (dlc, "dlc.nsp")]})
        write(self.new / "a.nsp", base)
        self.assertEqual(self.run_job(), dict(found=[], older={}, missing=[A]))
        self.assertEqual([f["name"] for f in library.missing_files(self.c, self.c.catalog()["games"][0])], ["dlc.nsp"], "还缺哪个")
        write(self.root / "third/dlc.nsp", dlc)
        self.assertEqual(self.run_job(self.root / "third")["found"], [A])

    def test_older_version_is_told_not_taken(self):
        base, update = package(A), package(A, "update", 131072, "1.2.0")
        self.catalog(**{"g" + A: [(base, "a.nsp"), (update, "u.nsp")]})
        write(self.new / "a.nsp", base); write(self.new / "u.nsp", package(A, "update", 65536, "1.1.0"))
        self.assertEqual(self.run_job(), dict(found=[], older={A: "1.1.0"}, missing=[A]))
        self.assertEqual(self.paths(A)[1], str(self.old / "u.nsp"))

    def test_nothing_there(self):
        self.catalog(**{"g" + A: [(package(A), "a.nsp")]})
        before = (self.c.library / "catalog.json").read_bytes()
        self.assertEqual(self.run_job(), dict(found=[], older={}, missing=[A]), "空文件夹")
        write(self.new / "x.nsp", package(OTHER)); (self.new / "bad.nsp").write_text("broken")
        self.assertEqual(self.run_job()["missing"], [A], "别的游戏、坏文件都不挡")
        self.assertEqual((self.c.library / "catalog.json").read_bytes(), before)

    def test_games_that_still_have_theirs_are_left_alone(self):
        a = package(A)
        self.catalog(**{"g" + A: [(a, "a.nsp")]})
        here = write(self.old / "a.nsp", a); write(self.new / "a.nsp", a)
        self.assertEqual(self.run_job(), dict(found=[], older={}, missing=[]))
        self.assertEqual(self.paths(A), [str(here)])

    def test_stop_keeps_what_was_found(self):
        a, b = package(A), package(B)
        self.catalog(**{"g" + A: [(a, "a.nsp")], "g" + B: [(b, "b.nsp")]})
        write(self.new / "1.nsp", a); write(self.new / "2.nsp", b)
        real = library.inspect
        def stop(c, source, icons, *k):
            if source.name == "2.nsp": raise Cancelled()
            return real(c, source, icons)
        with mock.patch.object(library, "inspect", stop), self.assertRaises(Cancelled):
            self.run_job()
        self.assertEqual(self.paths(A), [str((self.new / "1.nsp").resolve())]); self.assertEqual(self.paths(B), [str(self.old / "b.nsp")])

    @unittest.skipIf(os.name == "nt" or os.geteuid() == 0, "权限位")
    def test_unreadable_folder_is_an_error(self):
        self.catalog(**{"g" + A: [(package(A), "a.nsp")]})
        os.chmod(self.new, 0)
        self.addCleanup(os.chmod, self.new, 0o755)
        with self.assertRaises(Failure) as e: self.run_job()
        self.assertEqual(e.exception.code, "input_permission")


if __name__ == "__main__":
    unittest.main()

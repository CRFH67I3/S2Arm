// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import Foundation
import AppKit
import XCTest
@testable import NX2AppleUI
import S2ArmAppleAdapter

@MainActor final class ImportFlowTests: XCTestCase {
    private var root: URL!
    private var runner: ImportRunner!
    private var model: S2ArmLauncherModel!

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let jobs = root.appendingPathComponent("Engine/pack/jobs")
        try FileManager.default.createDirectory(at: jobs, withIntermediateDirectories: true)
        try Data().write(to: jobs.appendingPathComponent("main.py"))
        runner = ImportRunner()
        model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "fixture"),
            runner: runner))
    }

    // 先等模型发起的作业都落地再删目录（同 PlaySlotTests a38054b19f）：refresh 头一次读完游戏库会另起 Task 读总控台 / 建议更新，
    //   不等就删，那一单晚到执行器时请求文件已没了，XCTUnwrap 记在下一个用例头上（12-26 门禁：testRefreshKeepsTheConsoleSelected
    //   起的 phoneOverview 让 testRetryReplacesDirectoryPlaceholderWithExpandedSources 红）
    override func tearDown() async throws {
        for _ in 0..<1500 where model.loading || model.backgroundReads > 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(!model.loading && model.backgroundReads == 0, "tearDown 时本用例不该还有在途作业（读游戏库中：\(model.loading)；附带刷新未落地：\(model.backgroundReads)）")
        try? FileManager.default.removeItem(at: root)
    }

    func testControlImportKeepsFailureAndDoesNotOpenImportSheet() async throws {
        let control = try S2ArmControl(model: model) { XCTFail($0) }
        defer { control.stop() }
        let response = await control.handle(ControlRequest(method: "POST", path: "/games", headers: [:], body: ["paths": ["/fixture.nsp"]]))
        XCTAssertEqual(response.code, 200)
        await waitForImport()
        XCTAssertEqual(runner.imports.count, 1)
        XCTAssertNotEqual(runner.imports.first?["partialResults"] as? Bool, true)
        XCTAssertEqual(model.inlineFailure?.message, "Fixture failure")
        XCTAssertFalse(model.showAddGames)
        XCTAssertFalse(model.showKeys)
    }

    func testUserImportAndRetryOnlySubmitUnsuccessfulSourcesOnce() async {
        let a = URL(fileURLWithPath: "/first/game.nsp")
        let b = URL(fileURLWithPath: "/second/game.nsp")
        runner.response = { _ in ("succeeded", ["sources": [self.row("a", a, "imported"), self.row("b", b, "failed")]]) }
        model.importGames([a, b], partialResults: true)
        XCTAssertTrue(model.showAddGames)
        await waitForImport()
        XCTAssertEqual(ImportSheet(model: model, kind: .games).page, .results)
        XCTAssertEqual(model.importedSourceCount, 1)
        XCTAssertEqual(model.pendingSources.map(\.id), ["b"])
        runner.response = { _ in ("succeeded", ["sources": [self.row("b", b, "failed")]]) }
        model.retryImport()
        model.retryImport()
        await waitForImport()
        XCTAssertEqual(runner.imports.count, 2)
        XCTAssertEqual(runner.imports.last?["paths"] as? [String], [b.path])
        XCTAssertTrue(runner.imports.allSatisfy { $0["partialResults"] as? Bool == true })
        XCTAssertEqual(model.importedSourceCount, 1)
    }

    func testCancelRetryClosesImmediatelyAndDoesNotReopen() async {
        let a = URL(fileURLWithPath: "/first.nsp")
        let b = URL(fileURLWithPath: "/second.nsp")
        runner.response = { _ in ("succeeded", ["sources": [self.row("a", a, "imported"), self.row("b", b, "failed")]]) }
        model.importGames([a, b], partialResults: true)
        await waitForImport()
        runner.response = { _ in ("hold", [:]) }
        model.retryImport()
        // 等重试那次导入真发出去再取消（30 秒兜底）。原先只等 2 秒、等不到也照样取消：负载高时重试还没发出，取消计数 0 → 假红（11-19 门禁）
        for _ in 0..<3000 where runner.imports.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(runner.imports.count, 2, "重试那次导入 30 秒没发出")
        model.cancelImport()
        XCTAssertFalse(model.showAddGames)
        XCTAssertTrue(model.busy)
        await waitForImport()
        XCTAssertEqual(runner.cancellations, 1)
        XCTAssertEqual(runner.imports.last?["paths"] as? [String], [b.path])
        XCTAssertNil(model.importPage)
        XCTAssertFalse(model.showAddGames)
    }

    func testKeysContinuePendingSourcesInSameSheet() async {
        let a = URL(fileURLWithPath: "/first.nsp")
        let b = URL(fileURLWithPath: "/second.nsp")
        model.showKeys = true
        let c = URL(fileURLWithPath: "/broken.nsp"), d = URL(fileURLWithPath: "/keyless.nup")
        runner.response = { _ in ("succeeded", ["sources": [self.row("a", a, "imported"), self.row("b", b, "failed", code: "keys_outdated"),
                                                               self.row("c", c, "failed"), self.row("d", d, "imported", needsKeys: false)]]) }
        model.importGames([a, b, c, d], partialResults: true)
        await waitForImport()
        XCTAssertEqual(ImportSheet(model: model, kind: .keys).page, .results)
        XCTAssertTrue(ImportSheet(model: model, kind: .keys).showsKeyPicker, "密钥读不了：清单下面能换密钥")
        runner.response = { _ in ("succeeded", ["sources": [self.row("a", a, "duplicate"), self.row("b", b, "failed", code: "keys_outdated")]]) }
        model.importKeys(URL(fileURLWithPath: "/fixture.keys"))
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: model.importChecks.map { ($0.id, $0.state) }), ["a": .waiting, "b": .waiting, "c": .failed, "d": .ready], "没送去的几款结果留着")
        await waitForImport()
        XCTAssertEqual(Set(runner.imports.last?["paths"] as? [String] ?? []), [a.path, b.path], "要用密钥的都重读，坏档和不用密钥的不读")
        XCTAssertEqual(model.importChecks.map(\.id).sorted(), ["a", "b", "c", "d"])
        XCTAssertTrue(ImportSheet(model: model, kind: .keys).showsKeyPicker, "还是读不了：可以再换一份")
        XCTAssertTrue(model.showKeys)
        XCTAssertFalse(model.showAddGames)
        XCTAssertEqual(ImportSheet(model: model, kind: .keys).page, .results)
        XCTAssertEqual(model.importedSourceCount, 2)
        XCTAssertTrue(model.importFromKeys)
        model.finishImport()   // 「完成」：游戏库还是空的，选好的留着，可以再换一份密钥
        XCTAssertFalse(model.showKeys)
        XCTAssertEqual(model.pendingImport, [b, c])
        XCTAssertTrue(model.importSources.isEmpty)
    }

    /// 选的密钥文件读不了：原有密钥没变，清单照旧，原因写在左下角，放密钥的地方留着
    func testRejectedKeyFileKeepsTheResults() async {
        let a = URL(fileURLWithPath: "/first.nsp")
        runner.response = { _ in ("succeeded", ["sources": [self.row("a", a, "failed", code: "keys_outdated")]]) }
        model.importGames([a], partialResults: true)
        await waitForImport()
        runner.keysFail = true
        model.importKeys(URL(fileURLWithPath: "/broken.keys"))
        await waitForImport()
        XCTAssertEqual(runner.imports.count, 1, "密钥没换成：不重新检查")
        XCTAssertEqual(model.importChecks.map(\.state), [.failed])
        XCTAssertEqual(model.inlineFailure?.kind, .keys)
        XCTAssertTrue(model.showAddGames)
        XCTAssertTrue(ImportSheet(model: model, kind: .games).showsKeyPicker)
    }

    /// 放进来的和库里那份一样：说一声没有重复加入；同款的更新、一次几款都不说
    func testAlreadyInLibraryNotice() async {
        runner.catalog = [["id": "OLD", "name": "示例冒险", "version": "1.0.0", "buildable": true, "ready": true]]
        await withCheckedContinuation { done in model.refresh { done.resume() } }
        let a = URL(fileURLWithPath: "/first.nsp"), b = URL(fileURLWithPath: "/second.nsp")
        for (rows, expected) in [([row("a", a, "imported")], nil), ([row("a", a, "duplicate"), row("b", b, "duplicate")], nil), ([row("a", a, "duplicate")], "示例冒险")] as [([[String: Any]], String?)] {
            runner.response = { _ in ("succeeded", ["sources": rows, "imports": [["id": "OLD"]]]) }
            model.importGames([a], partialResults: true)
            await waitForImport()
            XCTAssertEqual(model.libraryNotice?.name, expected)
        }
        XCTAssertEqual(model.libraryNotice?.key, "s2arm.notice.already")
        XCTAssertEqual(model.selectedID, "OLD")
        XCTAssertFalse(model.showAddGames)
    }

    /// 先加游戏、后放密钥：没有密钥时不检查，只记下来；放好密钥自动接着检查，都读得了就关掉弹窗
    func testGamesFirstThenKeys() async {
        let game = URL(fileURLWithPath: "/first.nsp")
        runner.response = { _ in ("keys_missing", ["sources": [self.row("a", game, "unprocessed")]]) }
        model.importGames([game], partialResults: true)
        XCTAssertFalse(ImportSheet(model: model, kind: .games).checking, "没有密钥：不显示「正在检查」")
        await waitForImport()
        model.finishImport()   // 「完成」
        XCTAssertEqual(model.pendingImport, [game])
        XCTAssertNil(model.inlineFailure, "缺密钥不算失败")
        runner.response = { _ in ("succeeded", ["sources": [self.row("a", game, "imported")]]) }
        model.importKeys(URL(fileURLWithPath: "/fixture.keys"))
        XCTAssertTrue(ImportSheet(model: model, kind: .keys).checking)
        await waitForImport()
        XCTAssertEqual(runner.imports.map { $0["paths"] as? [String] }, [[game.path], [game.path]])
        XCTAssertTrue(model.pendingImport.isEmpty)
        XCTAssertFalse(model.showKeys)
    }

    /// 缺密钥：留在「添加游戏」弹窗里选密钥，只接着检查缺的几款；都读得了就关掉
    func testKeysAreChosenInTheAddGamesSheet() async {
        let folder = URL(fileURLWithPath: "/extracted"), game = URL(fileURLWithPath: "/first.nsp")
        runner.response = { _ in ("keys_missing", ["sources": [self.row("f", folder, "imported", needsKeys: false), self.row("a", game, "unprocessed")]]) }
        model.importGames([folder, game], partialResults: true)
        await waitForImport()
        XCTAssertTrue(model.showAddGames)
        XCTAssertFalse(model.showKeys, "不另开放密钥弹窗")
        XCTAssertTrue(ImportSheet(model: model, kind: .games).needsKeys)
        for status in ["failed", "imported"] {
            runner.response = { _ in ("succeeded", ["sources": [self.row("a", game, status, code: "keys_outdated")]]) }
            if status == "failed" { model.importKeys(URL(fileURLWithPath: "/fixture.keys")) } else { model.retryImport() }
            XCTAssertTrue(status == "imported" || ImportSheet(model: model, kind: .games).checking)
            await waitForImport()
            XCTAssertEqual(runner.imports.last?["paths"] as? [String], [game.path])
            XCTAssertFalse(ImportSheet(model: model, kind: .games).needsKeys)
            XCTAssertEqual(ImportSheet(model: model, kind: .games).showsKeyPicker, status == "failed")
            XCTAssertEqual(model.showAddGames, status == "failed", "有问题的留在弹窗里，都读得了就关掉")
        }
        XCTAssertTrue(model.pendingImport.isEmpty)
    }

    /// 混着添加、还没有密钥：不用密钥的先进游戏库，要密钥的等着；放好密钥只送等着的几款
    func testKeylessGamesDoNotWaitForKeys() async {
        let folder = URL(fileURLWithPath: "/extracted"), game = URL(fileURLWithPath: "/first.nsp")
        for folderFails in [false, true] {
            runner.imports = []
            runner.response = { _ in ("keys_missing", ["sources": [
                self.row("f", folder, folderFails ? "failed" : "imported", needsKeys: false), self.row("a", game, "unprocessed")]]) }
            model.importGames([folder, game], partialResults: true)
            await waitForImport()
            XCTAssertEqual(model.pendingImport, [game])
            XCTAssertTrue(ImportSheet(model: model, kind: .games).needsKeys)
            model.finishImport()   // 「完成」
            XCTAssertFalse(model.showAddGames)
            XCTAssertEqual(model.pendingImport, [game], "等密钥的不丢")
            runner.response = { _ in ("succeeded", ["sources": [self.row("a", game, "failed")]]) }
            model.importKeys(URL(fileURLWithPath: "/fixture.keys"))
            await waitForImport()
            XCTAssertEqual(runner.imports.last?["paths"] as? [String], [game.path])
            XCTAssertEqual(model.importedSourceCount, 0, "之前收进来的不算在这次放密钥的结果里")
            model.finishImport()
        }
    }

    /// 先放密钥、后加游戏：没有游戏时放密钥不跑检查；之后加的游戏照常检查
    func testKeysFirstThenGames() async {
        let game = URL(fileURLWithPath: "/first.nsp")
        model.showKeys = true
        model.importKeys(URL(fileURLWithPath: "/fixture.keys"))
        XCTAssertFalse(ImportSheet(model: model, kind: .keys).checking, "没有游戏：只放密钥")
        await waitForImport()
        XCTAssertTrue(runner.imports.isEmpty)
        XCTAssertFalse(model.showKeys)
        runner.response = { _ in ("succeeded", ["sources": [self.row("a", game, "imported")]]) }
        model.importGames([game], partialResults: true)
        await waitForImport()
        XCTAssertEqual(runner.imports.map { $0["paths"] as? [String] }, [[game.path]])
        XCTAssertTrue(model.pendingImport.isEmpty)
        XCTAssertFalse(model.showAddGames)
    }

    func testCopiedErrorsAreComplete() async throws {
        let source = URL(fileURLWithPath: "/sample.nup")
        let text = "First line\n" + String(repeating: "synthetic [REDACTED]\n", count: 300) + "Last line"
        runner.response = { _ in ("succeeded", ["sources": [self.row("a", source, "failed", needsKeys: false, diagnostic: text)]]) }
        model.showAddGames = true
        model.importGames([source], partialResults: true)
        await waitForImport()
        // 内存剪贴板：不碰系统剪贴板（门禁机无图形会话时拿不到剪贴板服务；有图形会话时会盖掉使用者的剪贴板）
        let clipboard = MemoryClipboard()
        XCTAssertTrue(ImportSheet.copyErrors(model.importChecks, to: clipboard))
        XCTAssertEqual(clipboard.text, "sample.nup\n游戏文件不完整 · content_truncated\n" + text)
        XCTAssertFalse(model.importFromKeys)
    }

    func testRetryReplacesDirectoryPlaceholderWithExpandedSources() async {
        let folder = URL(fileURLWithPath: "/folder", isDirectory: true)
        let child = folder.appendingPathComponent("child.nsp")
        let sibling = URL(fileURLWithPath: "/still-failing.nsp")
        runner.response = { _ in ("succeeded", ["sources": [
            self.row("folder", folder, "failed", needsKeys: false), self.row("sibling", sibling, "failed")]]) }
        model.importGames([folder, sibling], partialResults: true)
        await waitForImport()
        runner.response = { _ in ("succeeded", ["sources": [
            self.row("child", child, "imported"), self.row("sibling", sibling, "failed")]]) }
        model.retryImport()
        await waitForImport()
        XCTAssertEqual(model.importedSourceCount, 1)
        XCTAssertEqual(model.pendingSources.map(\.id), ["sibling"])
    }

    func testWelcomeMissingKeysContinuesWithExpandedSources() async {
        let folder = URL(fileURLWithPath: "/folder", isDirectory: true)
        let child = folder.appendingPathComponent("child.nsp")
        runner.response = { _ in ("keys_missing", ["sources": [self.row("child", child, "unprocessed")]]) }
        model.importGames([folder], partialResults: true)
        await waitForImport()
        XCTAssertTrue(ImportSheet(model: model, kind: .games).needsKeys)
        model.finishImport()   // 「完成」：回欢迎页，放密钥那一步接着用
        XCTAssertFalse(model.showAddGames)
        XCTAssertFalse(model.showKeys)
        XCTAssertEqual(model.pendingImport, [child])
        runner.response = { _ in ("succeeded", ["sources": [self.row("child", child, "failed")]]) }
        model.importKeys(URL(fileURLWithPath: "/fixture.keys"))
        await waitForImport()
        XCTAssertEqual(runner.imports.last?["paths"] as? [String], [child.path])
        XCTAssertTrue(model.showKeys)
        XCTAssertFalse(model.showAddGames)
        XCTAssertEqual(ImportSheet(model: model, kind: .keys).page, .results)
    }

    /// 一次放进几款新的：出包清单要等游戏库重读到它们，不能漏掉
    func testSeveralNewGamesAllReachTheBatchList() async {
        func game(_ id: String) -> [String: Any] { ["id": id, "name": id, "version": "1.0.0", "buildable": true, "ready": false] }
        runner.catalog = [game("OLD")]
        await withCheckedContinuation { done in model.refresh { done.resume() } }
        XCTAssertEqual(model.games.map(\.id), ["OLD"])
        let a = URL(fileURLWithPath: "/first/a.nsp"), b = URL(fileURLWithPath: "/second/b.nsp")
        runner.response = { _ in
            self.runner.catalog = [game("OLD"), game("NEW1"), game("NEW2")]
            return ("succeeded", ["sources": [self.row("a", a, "imported"), self.row("b", b, "imported")], "imports": [["id": "NEW1"], ["id": "NEW2"]]])
        }
        model.importGames([a, b], partialResults: true)
        await waitForImport()
        XCTAssertTrue(model.batchShown)
        XCTAssertEqual(model.batchDraft.map(\.id), ["NEW1", "NEW2", "OLD"], "刚加入的排最前面，后面是库里原有的")
    }

    /// 停在总控台时重读游戏库（推完、更新完都会重读）：不跳到第一款游戏
    func testRefreshKeepsTheConsoleSelected() async {
        runner.catalog = [["id": "OLD", "name": "OLD", "version": "1.0.0", "buildable": true, "ready": true]]
        model.selectedID = S2ArmLauncherModel.consoleID
        await withCheckedContinuation { done in model.refresh { done.resume() } }
        XCTAssertEqual(model.games.count, 1)
        XCTAssertTrue(model.consoleSelected)
    }

    private func row(_ id: String, _ path: URL, _ status: String, needsKeys: Bool = true, code: String = "content_truncated",
                     diagnostic: String = "Fixture diagnostic") -> [String: Any] {
        ["id": id, "path": path.path, "name": path.lastPathComponent, "fileName": path.lastPathComponent,
         "status": status, "needsKeys": needsKeys, "code": status == "failed" ? code as Any : NSNull(),
         "reason": "Fixture reason", "diagnostic": diagnostic]
    }

    private func waitForImport() async {
        for _ in 0..<3000 where model.busy { try? await Task.sleep(for: .milliseconds(10)) }   // 30 秒兜底（原 2 秒：负载高时导入还没收尾就往下判）
        XCTAssertFalse(model.busy)
    }
}

private final class ImportRunner: JobProcessRunner {
    final class Handle: JobProcessHandle {
        var cancel: (() -> Void)?
        func terminate() { cancel?() }
    }

    var imports: [[String: Any]] = []
    var catalog: [[String: Any]] = []
    var cancellations = 0
    var keysFail = false
    var response: (([String: Any]) -> (state: String, result: [String: Any]))?

    func start(executable: URL, arguments: [String], environment: [String: String],
               onLine: @escaping (Data) -> Void, onStderr: @escaping (Data) -> Void,
               onExit: @escaping (Int32) -> Void) throws -> JobProcessHandle {
        objc_sync_enter(self); defer { objc_sync_exit(self) }   // 作业客户端在并发线程池里同时调 start：替身状态串行改（无锁并发追加数组会 SIGSEGV 带崩整个测试进程）
        let url = URL(fileURLWithPath: try XCTUnwrap(arguments.last))
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let isImport = request["operation"] as? String == "import"
        if isImport { imports.append(request) }
        let outcome = keysFail && request["operation"] as? String == "keys" ? ("failed", [:]) : isImport ? (response?(request) ?? ("failed", [:])) : ("succeeded", ["games": catalog])
        let handle = Handle()
        func finish(_ state: String, _ result: [String: Any]) {
            let failed = state == "failed" || state == "keys_missing"
            var event: [String: Any] = ["schema": 1, "taskId": request["taskId"]!, "type": "result",
                "state": failed ? "failed" : state, "result": result, "message": failed ? "Fixture failure" : ""]
            if state == "keys_missing" { event["diagnostics"] = [["code": state]] }
            onLine(try! JSONSerialization.data(withJSONObject: event))
            onExit(state == "succeeded" ? 0 : state == "cancelled" ? 130 : 1)
        }
        if outcome.0 == "hold" {
            handle.cancel = {
                DispatchQueue.main.async {
                    self.cancellations += 1
                    finish("cancelled", [:])
                }
            }
        } else {
            DispatchQueue.main.async { finish(outcome.0, outcome.1) }
        }
        return handle
    }
}

private final class MemoryClipboard: ClipboardWriting {
    private(set) var text: String?
    @discardableResult func write(_ text: String) -> Bool { self.text = text; return true }
}

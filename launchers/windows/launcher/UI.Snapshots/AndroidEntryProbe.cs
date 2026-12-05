// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 安卓入口（0.7.0 开放安卓 Beta）：全新窗口按真实按钮点，期望手写（中文界面）：
//   ① 游戏库「导出…」：没做过 iPhone 版的款 → 出包页（build，平台卡有安卓）；做过 iPhone 版的款 → 导出确认页（exportgame，同 Mac homePrimary）
//   ② 欢迎页「下一步」→ 出包页（build），不是只有 iPhone 设备的导出确认页
//   ③ 批量出包清单：每款有「安卓（Beta）」勾选、表头有「全选 安卓（Beta）」；全选后批次条目每款带 android；勾了安卓有选手机行和
//      「这批每一款都会推到这台手机 / 推送卡住时两个文件已出好」的说明；选了手机，编排计划顶层带 androidSerial
//   ⑤ 设置 › 存放位置有「安卓包」一行：没出过写「还没出过」，出过列出 <库>/Android 文件夹
//   ④ 批量出完：安卓结果行写「安卓（Beta）」（不再被写成 Mac）；安卓出好没推上（android_install_failed）写「已出好，没推到手机」、不画红叉，
//      两种都给「在资源管理器中显示」
// 负对照：OpenExportOrBuild 换回一律 OpenExport → ①「没做过」不通；StartOneClick 换回 OpenExport → ② 不通；BatchRow 不带 android → ③ 不通。
//   调用方核退出码 0 和末行「✓」。
using System.Reflection;
using System.Text.Json;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Interactivity;
using Avalonia.Threading;
using Avalonia.VisualTree;
using S2Arm.Launcher;
using S2Arm.Launcher.Protocol;

static class AndroidEntryProbe
{
    const BindingFlags F = BindingFlags.NonPublic | BindingFlags.Instance | BindingFlags.Public;

    static LibraryGame Game(string id, string name, bool iphoneReady) => new(id, name, "v1.0.0", "", false, [], iphoneReady, null, false,
        [new("base", id, 917504, "v1.0.0", 1_000_000_000L, "")]);

    public static int Run(string outDir)
    {
        Directory.CreateDirectory(outDir);
        var fresh = Game("0100AAAA00000000", "Alpha Probe Game", false);
        var ready = Game("0100BBBB00000000", "Beta Probe Game", true);
        int fails = 0, total = 0;
        void Case(string name, Action<EnvironmentWindow> body)
        {
            total++;
            Exception? error = null;
            DispatcherUnhandledExceptionEventHandler trap = (_, e) => { error ??= e.Exception; e.Handled = true; };
            Dispatcher.UIThread.UnhandledException += trap;
            var w = new EnvironmentWindow { Width = 1280, Height = 900 };
            try
            {
                w.Show(); Dispatcher.UIThread.RunJobs();
                Set(w, "language", "zh-Hans");
                Set(w, "catalog", new LibraryCatalog([fresh, ready], true, "密钥已就绪"));
                Set(w, "connectedFolder", Path.Combine(outDir, "library")); Set(w, "libraryId", "probe-library");
                Set(w, "androidProbed", true);   // 不起 androidDevices 作业：手机列表由用例摆
                Set(w, "androidEnabled", true);
                body(w);
            }
            catch (Exception e) { error ??= e is TargetInvocationException { InnerException: { } inner } ? inner : e; }
            finally { Dispatcher.UIThread.UnhandledException -= trap; try { w.Close(); Dispatcher.UIThread.RunJobs(); } catch (Exception) { } }
            if (error is null) Console.WriteLine("通 " + name);
            else { fails++; Console.WriteLine($"不通 {name}：{error.GetType().Name}: {error.Message}"); }
        }

        foreach (var (game, want) in new[] { (fresh, "build"), (ready, "exportgame") })
            Case($"游戏库「导出…」·{(game.IphoneReady ? "做过" : "没做过")} iPhone 版 → {want}", w =>
            {
                Set(w, "selectedGame", game.Id); Set(w, "page", "library"); Render(w);
                Click(w, "library.hero.export");
                var page = (string)Get(w, "page")!;
                if (page != want) throw new InvalidOperationException($"进了 {page}，应进 {want}");
                if (want == "build" && !Ids(w).Contains("export.platform.android")) throw new InvalidOperationException("出包页没有安卓卡");
            });

        Case("欢迎页「下一步」→ 出包页", w =>
        {
            Set(w, "report", EnvironmentReport.Parse("{\"schema\":1,\"ready\":true,\"checks\":[{\"id\":\"host\",\"name\":\"Windows 64位\",\"status\":\"ok\",\"ok\":true,\"message\":\"就绪\",\"code\":null,\"action\":null}]}", 0));
            Set(w, "welcomeGameId", fresh.Id); Set(w, "page", "library"); Render(w);
            var next = T(w, "welcome.export");
            (Buttons(w).FirstOrDefault(b => Text(b) == next) ?? throw new InvalidOperationException("找不到「" + next + "」")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Dispatcher.UIThread.RunJobs();
            var page = (string)Get(w, "page")!;
            if (page != "build" || (string?)Get(w, "selectedGame") != fresh.Id) throw new InvalidOperationException($"进了 {page}（{Get(w, "selectedGame")}），应进这款的出包页 build");
            Shot(w, "android_entry_welcome_next_build");
        });

        Case("批量出包·安卓（Beta）一栏、全选、选手机、计划带 androidSerial", w =>
        {
            Set(w, "androidPhones", new List<(string Serial, string State, string Model)> { ("R5CT00PROBE", "device", "Pixel Probe") });
            w.GetType().GetMethod("OpenBatch", F)!.Invoke(w, [new List<string> { fresh.Id, ready.Id }, new List<ImportOutcome.Unrecognized>()]);
            Render(w);
            var problems = new List<string>();
            foreach (var g in new[] { fresh, ready })
                if (!Ids(w).Contains("batch.android." + g.Id)) problems.Add("没有 " + g.Name + " 的安卓勾选");
            if (!Ids(w).Contains("batch.all.android")) problems.Add("表头没有「全选 安卓（Beta）」");
            if (problems.Count > 0) throw new InvalidOperationException(string.Join("；", problems));
            Click(w, "batch.all.android");
            var entries = (System.Collections.IEnumerable)w.GetType().GetMethod("BatchDraftEntries", F)!.Invoke(w, [])!;
            var platforms = entries.Cast<BatchClient.Entry>().Select(e => string.Join("+", e.Platforms)).ToList();
            if (platforms.Count != 2 || platforms.Any(p => !p.Split('+').Contains("android"))) throw new InvalidOperationException("全选安卓后批次条目：" + string.Join(" / ", platforms));
            if (!Ids(w).Contains("batch.android.serial") || !Texts(w).Contains(T(w, "batch.android.serial"))) throw new InvalidOperationException("勾了安卓却没写「每一款都推到这台手机 / 卡住时文件已出好」");
            if (!Ids(w).Contains("export.android")) throw new InvalidOperationException("勾了安卓却没有选手机那一行");
            Shot(w, "android_entry_batch_draft");
            Set(w, "batchAndroidSerial", "R5CT00PROBE");
            var plan = (Dictionary<string, object?>)w.GetType().GetMethod("BatchExportPlan", F)!.Invoke(w, [])!;
            if (plan.GetValueOrDefault("source") as string != "batch" || plan.GetValueOrDefault("androidSerial") as string != "R5CT00PROBE")
                throw new InvalidOperationException("编排计划：" + JsonSerializer.Serialize(plan));
        });

        Case("批量出完·安卓结果行与「已出好，没推到手机」", w =>
        {
            var outcome = BatchClient.Read(JsonDocument.Parse("""
{"batch":{"schema":1,"location":null,"paused":null,"items":[
 {"gameId":"0100AAAA00000000","name":"Alpha Probe Game","platforms":["iphone","android"],"results":{"iphone":{"state":"completed","output":"/tmp/a.ipa"},"android":{"state":"completed","output":"/tmp/lib/Android/0100AAAA00000000"}}},
 {"gameId":"0100BBBB00000000","name":"Beta Probe Game","platforms":["android"],"results":{"android":{"state":"failed","message":"安卓包已出好，装到手机没成功。","code":"android_install_failed"}}}]},
 "next":null,"summary":{"total":2,"completed":1,"failed":1,"cancelled":0,"pending":0,"done":true}}
""").RootElement.Clone());
            Set(w, "batchState", outcome.State ?? throw new InvalidOperationException("批次夹具读不出：" + outcome.Error));
            w.GetType().GetMethod("Navigate", F, [typeof(string)])!.Invoke(w, ["batch"]); Dispatcher.UIThread.RunJobs();
            var texts = Texts(w);
            var android = T(w, "batch.android");
            var problems = new List<string>();
            if (!texts.Any(t => t.StartsWith(android + " · " + T(w, "batch.state.completed")))) problems.Add("出好的安卓行没写「" + android + " · 完成」");
            if (texts.Any(t => t.StartsWith("Mac · "))) problems.Add("有平台被写成 Mac");
            if (!texts.Any(t => t.StartsWith(android + " · " + T(w, "batch.android.unsent")))) problems.Add("推送没成的行没写「已出好，没推到手机」");
            if (texts.Contains("✕")) problems.Add("推送没成画了红叉");
            foreach (var g in new[] { fresh, ready })
                if (!Ids(w).Contains("batch.android.reveal." + g.Id)) problems.Add(g.Name + " 没有「在资源管理器中显示」");
            if (problems.Count > 0) throw new InvalidOperationException(string.Join("；", problems));
            Shot(w, "android_entry_batch_done");
        });

        Case("设置 › 存放位置·安卓包一行", w =>
        {
            var lib = Path.Combine(outDir, "library");
            Directory.CreateDirectory(lib);
            if (Directory.Exists(Path.Combine(lib, "Android"))) Directory.Delete(Path.Combine(lib, "Android"), true);
            void Open() { w.GetType().GetMethod("Navigate", F, [typeof(string)])!.Invoke(w, ["settings"]); Dispatcher.UIThread.RunJobs(); }
            Open();
            if (!Texts(w).Contains(T(w, "settings.locations.android")) || !Texts(w).Contains(T(w, "settings.locations.android_none")))
                throw new InvalidOperationException("没出过安卓包：没有「安卓包」一行或没写「还没出过」");
            Directory.CreateDirectory(Path.Combine(lib, "Android", fresh.Id));
            Render(w);
            if (Texts(w).Contains(T(w, "settings.locations.android_none")) || !Texts(w).Any(t => t.Contains(Path.Combine(lib, "Android"))))
                throw new InvalidOperationException("出过安卓包：还写「还没出过」或没列出 Android 文件夹");
            Shot(w, "android_entry_settings_locations");
        });

        Console.WriteLine($"{(fails == 0 ? "✓" : "✗")} 安卓入口：{total} 例，不通 {fails}");
        return fails == 0 ? 0 : 1;

        void Shot(EnvironmentWindow w, string name)
        {
            var bmp = w.CaptureRenderedFrame();
            if (bmp is not null) { using var s = File.OpenWrite(Path.Combine(outDir, name + ".png")); bmp.Save(s); }
        }
    }

    static void Render(EnvironmentWindow w) { w.GetType().GetMethod("Render", F, Type.EmptyTypes)!.Invoke(w, []); Dispatcher.UIThread.RunJobs(); }
    static string T(EnvironmentWindow w, string key) => (string)w.GetType().GetMethod("T", F, [typeof(string)])!.Invoke(w, [key])!;
    static IEnumerable<Button> Buttons(Window w) => w.GetVisualDescendants().OfType<Button>();
    static string? Id(Control c) => Avalonia.Automation.AutomationProperties.GetAutomationId(c);
    static List<string> Ids(Window w) => w.GetVisualDescendants().OfType<Control>().Select(Id).OfType<string>().ToList();
    static List<string> Texts(Window w) => w.GetVisualDescendants().OfType<TextBlock>().Select(t => t.Text ?? "").ToList();
    static string Text(Button b) => b.Content is TextBlock tb ? tb.Text ?? "" : b.Content?.ToString() ?? "";
    static void Click(EnvironmentWindow w, string id)
    {
        (Buttons(w).FirstOrDefault(b => Id(b) == id) ?? throw new InvalidOperationException("找不到按钮 " + id)).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Dispatcher.UIThread.RunJobs();
    }

    static void Set(object obj, string field, object? value)
    {
        var fi = obj.GetType().GetField(field, BindingFlags.NonPublic | BindingFlags.Instance);
        if (fi is not null) { fi.SetValue(obj, value); return; }
        (obj.GetType().GetProperty(field, F) ?? throw new MissingMemberException(field)).SetValue(obj, value);
    }

    static object? Get(object obj, string field)
    {
        var fi = obj.GetType().GetField(field, BindingFlags.NonPublic | BindingFlags.Instance);
        if (fi is not null) return fi.GetValue(obj);
        return (obj.GetType().GetProperty(field, F) ?? throw new MissingMemberException(field)).GetValue(obj);
    }
}

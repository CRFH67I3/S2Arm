// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 游戏库作业在跑时「添加游戏」不灰、不哑（D-Z7AW：删除 / 清缓存大目录要好几分钟，原先按钮灰着或点了没反应、不说为什么，玩家关启动器把作业杀了）。
// 无头窗口按真实页面跑，期望手写（中文界面）：登记一条「删除 Alpha Probe Game」的游戏库作业后——
//   ① 顶栏「添加游戏」可点；② 点了弹出添加窗口，写「正在删除「Alpha Probe Game」，完成后就能添加；也可以先取消它」，有「取消这个任务」；
//   ③ 不另起建库作业（作业登记仍只有那一条）；④ 点「取消这个任务」→ 那条作业的取消源已触发；⑤ 作业收尾后等待说明和取消按钮自己消失、弹窗还开着。
// 负对照：按钮 IsEnabled 仍写 !libraryBusy → ① 不通；OpenWelcomeGames 开头仍 if (libraryBusy) return → ② 不通。调用方核退出码 0 和末行「✓」。
using System.Collections;
using System.Reflection;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Threading;
using Avalonia.VisualTree;
using S2Arm.Launcher;
using S2Arm.Launcher.Protocol;

static class AddGameBusyProbe
{
    const BindingFlags F = BindingFlags.NonPublic | BindingFlags.Instance;

    public static int Run(string outDir)
    {
        Directory.CreateDirectory(outDir);
        var fails = new List<string>();
        Exception? uiError = null;
        DispatcherUnhandledExceptionEventHandler trap = (_, e) => { uiError ??= e.Exception; e.Handled = true; };
        Dispatcher.UIThread.UnhandledException += trap;
        try
        {
            var lib = Path.Combine(outDir, "library"); Directory.CreateDirectory(lib);
            var game = new LibraryGame("0100AAAA00000000", "Alpha Probe Game", "v1.0.0", "", false, []);
            var w = new EnvironmentWindow { Width = 1280, Height = 900 };
            w.Show(); Settle(w);
            Set(w, "language", "zh-Hans");
            Set(w, "catalog", new LibraryCatalog([game], true, "密钥已就绪"));
            Set(w, "connectedFolder", lib); Set(w, "libraryId", "probe-lib"); Set(w, "librarySummary", "library.working");
            Set(w, "page", "library");
            var kind = Enum.Parse(w.GetType().GetNestedType("JobKind", BindingFlags.NonPublic)!, "Library");
            var job = w.GetType().GetMethod("BeginJob", F)!.Invoke(w, [kind, game.Id])!;
            job.GetType().GetProperty("Operation")!.SetValue(job, "delete");
            Call(w, "Render"); Settle(w);

            var add = Find<Button>(w, "top.add_game");
            Check(fails, $"① 删除在跑时顶栏「添加游戏」可点（{add?.IsEnabled}）", add?.IsEnabled == true);
            Call(w, "OpenWelcomeGames"); Settle(w);
            var wait = Find<TextBlock>(w, "import.library.busy");
            Check(fails, $"② 弹窗说清在等哪个任务（{wait?.Text}）", wait?.Text == "正在删除「Alpha Probe Game」，完成后就能添加；也可以先取消它");
            var stop = Find<Button>(w, "import.library.busyCancel");
            Check(fails, "② 弹窗里有「取消这个任务」", stop is not null);
            var jobs = (IList)Get(w, "jobs")!;
            Check(fails, $"③ 没另起建库作业（登记 {jobs.Count} 条）", jobs.Count == 1);
            stop?.RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); Settle(w);
            var token = (CancellationToken)job.GetType().GetProperty("Token")!.GetValue(job)!;
            Check(fails, "④ 点「取消这个任务」→ 那条作业的取消源已触发", token.IsCancellationRequested);
            w.GetType().GetMethod("EndJob", F)!.Invoke(w, [job]);
            Call(w, "Render"); Settle(w);
            Check(fails, "⑤ 作业收尾后等待说明消失", Find<TextBlock>(w, "import.library.busy") is null && Find<Button>(w, "import.library.busyCancel") is null);
            Check(fails, "⑤ 弹窗还开着", Get(w, "importDialog") is not null);
            Check(fails, $"界面没有抛异常（{uiError?.GetType().Name}: {uiError?.Message}）", uiError is null);
            w.Close(); Settle(w);
        }
        catch (Exception e) { fails.Add($"探针自身出错：{e.GetType().Name}: {e.Message}\n{e.StackTrace}"); }
        finally { Dispatcher.UIThread.UnhandledException -= trap; }
        foreach (var f in fails) Console.WriteLine("不通 " + f);
        Console.WriteLine($"{(fails.Count == 0 ? "✓" : "✗")} 游戏库忙时添加游戏说清在等什么：不通 {fails.Count}");
        return fails.Count == 0 ? 0 : 1;
    }

    static T? Find<T>(Window w, string id) where T : Control =>
        w.GetVisualDescendants().OfType<T>().FirstOrDefault(c => AutomationProperties.GetAutomationId(c) == id && c.IsEffectivelyVisible);
    static void Call(object obj, string method) => obj.GetType().GetMethod(method, F, Type.EmptyTypes)!.Invoke(obj, null);
    static void Check(List<string> fails, string what, bool ok) { Console.WriteLine((ok ? "通 " : "不通 ") + what); if (!ok) fails.Add(what); }
    static void Settle(Window w) { Dispatcher.UIThread.RunJobs(); w.UpdateLayout(); Dispatcher.UIThread.RunJobs(); }
    static object? Get(object obj, string field) => obj.GetType().GetField(field, F)?.GetValue(obj) ?? obj.GetType().GetProperty(field, F)?.GetValue(obj);
    static void Set(object obj, string field, object? value)
    {
        var fi = obj.GetType().GetField(field, F);
        if (fi is not null) { fi.SetValue(obj, value); return; }
        (obj.GetType().GetProperty(field, F | BindingFlags.Public) ?? throw new MissingMemberException(field)).SetValue(obj, value);
    }
}

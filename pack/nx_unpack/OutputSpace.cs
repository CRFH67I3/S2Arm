// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
using System;
using System.IO;
using Microsoft.Win32.SafeHandles;

// 写不下：这一步要 Need 字节，当时那块盘只剩 Free 字节
sealed class DiskFullError : IOException {
    public readonly long Need, Free; public readonly string Dir;
    public DiskFullError(string dir, long need, long free, Exception inner) : base("disk full", inner) { Dir = dir; Need = need; Free = free; }
    internal static string Gb(long n) => (n / (double)(1L << 30)).ToString("F1", System.Globalization.CultureInfo.InvariantCulture);
    string Volume() {
        string full = Path.GetFullPath(Dir);
        if (OperatingSystem.IsWindows()) return (Path.GetPathRoot(full) ?? full).TrimEnd('\\');
        string[] parts = full.Split('/'); return parts.Length > 2 && parts[1] == "Volumes" ? parts[2] : "本机";
    }
    // 写满后量到的剩余比要的多（写的时候没腾出来、写完删了暂存又回来了）：不说「还差」负数，照实说写满了、再试
    public string Player => Free >= Need
        ? $"空间不够：解出这款的资源要 {Gb(Need)} GB，写的时候写满了（现在剩 {Gb(Free)} GB）。再试一次；还不行就多腾出几 GB。游戏文件没有坏，不用换"
        : $"空间不够：解出这款的资源要 {Gb(Need)} GB，现在只剩 {Gb(Free)} GB，还差 {Gb(Need - Free + (1L << 30) / 20)} GB。腾出空间后再试；游戏文件没有坏，不用换";
    // 与 tools/fullnote.py 同一种行：pack/jobs/errors.py 认它，给玩家带数字的句子
    public string Note => $"【写满】{Dir}（盘「{Volume()}」）所在盘剩 {Gb(Free)} GB，解出的游戏资源 要 {Gb(Need)} GB";
}
static class OutputSpace {
    // 新建一个定长输出文件、先占好空间。.NET 预占失败抛的 IOException 不带系统错误码（只有一句 "because the disk was full"），
    //   按错误码分类认不出，原先落进「文件被截断、换一份完整的」（D-WN5M：手机上差几 GB，玩家去重下游戏）。
    // D-M2CN：预占只认此刻空闲（statfs）；iOS / macOS 上系统可清除的空间（缓存等）要真往里写才腾——失败那次空闲 3.8 GB、「重要用途可用」9.8 GB，
    //   两分钟后重试空闲 3.7 GB 却解出 6.2 GB。所以预占放不下不当场报（不拦），退回不预占、边写边占；
    //   写的那一下真写满（ENOSPC），Full 按这份输出给出带数字的 DiskFullError（调用方 finally 已删暂存，量到的是删完的剩余）
    static (string Dir, long Total)? s_open;
    static long Free(string dir) => new DriveInfo(dir).AvailableFreeSpace;
    internal static SafeFileHandle Create(string path, long total) {
        string dir = Path.GetDirectoryName(Path.GetFullPath(path));
        SafeFileHandle handle;
        try { handle = File.OpenHandle(path, FileMode.CreateNew, FileAccess.Write, FileShare.None, FileOptions.None, total); }
        catch (IOException e) {
            long free;
            try { free = Free(dir); } catch (Exception x) when (x is IOException or UnauthorizedAccessException or ArgumentException) { throw e; }
            if (free >= total) throw;
            Console.WriteLine($"🟡 预占 {DiskFullError.Gb(total)} GB 没成（此刻空闲 {DiskFullError.Gb(free)} GB），改为边写边占：系统可清除的空间写的时候会腾出来");
            if (File.Exists(path)) File.Delete(path);   // .NET 预占失败自己会删；万一留了个空壳，下面 CreateNew 会撞
            handle = File.OpenHandle(path, FileMode.CreateNew, FileAccess.Write, FileShare.None);
        }
        s_open = (dir, total);
        return handle;
    }
    // 这份输出发布了（挪到正式位置）：之后的写满不再算在它头上
    internal static void Published() => s_open = null;
    // 写的那一下写满（ENOSPC 原样异常）→ 带数字的 DiskFullError；没有在写的定长输出 / 量不了剩余 → null（照旧报不带数字的那句）
    internal static DiskFullError Full(IOException e) {
        if (s_open is not { } o) return null;
        try { return new DiskFullError(o.Dir, o.Total, Free(o.Dir), e); }
        catch (Exception x) when (x is IOException or UnauthorizedAccessException or ArgumentException) { return null; }
    }
}

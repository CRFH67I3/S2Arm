using System;
using System.Collections.Generic;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using Ryujinx.Audio.Common;
using S2A.Audio.AAudio;

static class Program
{
    [DllImport("s2arm_android")] private static extern void s2a_aaudio_set_output_allowed(int allowed);
    [DllImport("s2arm_android")] private static extern int test_emit_frame();
    [DllImport("s2arm_android")] private static extern int test_pull(int frames);

    // 蓝牙 A2DP 这一档：设备每次拉 960 帧。客人按 audout 的办法留 3 块 × 240 帧，放回一块才补一块。
    // 放回要等整块被设备拿完时，每次拉之前设备里只有 720 帧，缺 240 帧。期望手算：后 20 次拉共缺 4800 帧。
    // 已交设备的样本按一次拉取提前算作已播之后，拉之前客人已经补上，缺 0 帧。
    static long PullShortfall(AAudioHardwareDeviceSession session)
    {
        const int frames = 240, pull = 960, keep = 3;
        var live = new Queue<AudioBuffer>();
        ulong next = 1;
        void Fill()
        {
            while (live.Count > 0 && session.WasBufferFullyConsumed(live.Peek())) live.Dequeue();
            while (live.Count < keep)
            {
                var data = new byte[frames * 4];
                for (int i = 0; i < data.Length; i += 2) { data[i] = 0xE8; data[i + 1] = 0x03; }
                var buffer = new AudioBuffer { DataPointer = next++, DataSize = (ulong)data.Length, Data = data };
                session.QueueBuffer(buffer);
                live.Enqueue(buffer);
            }
        }
        Fill();
        long shortfall = 0;
        for (int k = 0; k < 40; k++)
        {
            int real = test_pull(pull);
            if (real < 0) throw new Exception("pull callback missing");
            if (k >= 20) shortfall += pull - real;
            long until = Environment.TickCount64 + 20;
            while (Environment.TickCount64 < until)
            {
                Fill();
                Thread.Sleep(1);
            }
        }
        return shortfall;
    }

    static int Main(string[] args)
    {
        string path = args[0];
        IntPtr Resolve(string name, Assembly _, DllImportSearchPath? __) =>
            name == "s2arm_android" ? NativeLibrary.Load(path) : IntPtr.Zero;
        NativeLibrary.SetDllImportResolver(typeof(AAudioSink).Assembly, Resolve);
        NativeLibrary.SetDllImportResolver(typeof(Program).Assembly, Resolve);
        using (var pullDriver = new AAudioHardwareDeviceDriver())
        using (var pullSession = new AAudioHardwareDeviceSession(pullDriver, null, SampleFormat.PcmInt16, 48000, 2))
        {
            pullSession.Start();
            long shortfall = PullShortfall(pullSession);
            if (shortfall != 0) throw new Exception($"960-frame pull shortfall {shortfall}, expected 0");
            Console.WriteLine("AAudio 960-frame pull: 3 x 240 queued buffers refilled before the pull, shortfall 0");
        }
        // 停播（Stop：流暂停、环里留着已入环的样本）期间不放回任何缓冲；再开播不把停的那段当设备卡住一次放完。
        //   期望手算：3 块各 48000 帧（1 秒），环 65536 帧 → 已入环 65536 帧；设备拉 240 帧后停播。只交回 240 帧、第一块差 47760 帧，
        //   停 2.5 秒放回 0 块；开播后 100 ms 内（设备没回调，卡住判据 40 ms 后按采样率涨约 60 ms = 2880 帧）仍放回 0 块。
        //   不守停播时：停播中闲置唤醒（≤1 秒）按「设备静默」把已入环的第一块整块放回，放回 ≥ 1 块。
        using (var stopDriver = new AAudioHardwareDeviceDriver())
        using (var stopSession = new AAudioHardwareDeviceSession(stopDriver, null, SampleFormat.PcmInt16, 48000, 2))
        {
            stopSession.Start();
            const int second = 48000 * 4;
            for (ulong i = 0; i < 3; i++)
                stopSession.QueueBuffer(new AudioBuffer { DataPointer = 2001 + i, DataSize = second, Data = new byte[second] });
            if (test_pull(240) < 0) throw new Exception("pull callback missing");
            stopSession.Stop();
            Thread.Sleep(2500);
            long whileStopped = stopSession.PaceCounters.ReleasedBuffers;
            if (whileStopped != 0) throw new Exception($"released {whileStopped} buffers while stopped, expected 0");
            stopSession.Start();
            Thread.Sleep(100);
            long afterStart = stopSession.PaceCounters.ReleasedBuffers;
            if (afterStart != 0) throw new Exception($"released {afterStart} buffers 100 ms after restart, expected 0");
            stopSession.Stop();
            Console.WriteLine("AAudio stop: no buffer released while stopped (2.5 s) nor right after restart");
        }
        using var driver = new AAudioHardwareDeviceDriver();
        using var session = new AAudioHardwareDeviceSession(driver, null, SampleFormat.PcmInt16, 48000, 2);
        session.Start();
        var buffer = new AudioBuffer { DataPointer = 123, DataSize = 4, Data = new byte[] { 0x12, 0x34, 0x56, 0x78 } };
        session.QueueBuffer(buffer);
        var queued = session.PaceCounters;
        if (queued.AppendedFrames != 1 || queued.AppendedBuffers != 1 || queued.ReleasedBuffers != 0 || queued.Queued != 1 || queued.LastBufferFrames != 1 || queued.ShortFrames != 0)
            throw new Exception($"pace after queue: frames {queued.AppendedFrames} buffers {queued.AppendedBuffers} released {queued.ReleasedBuffers} queued {queued.Queued} last {queued.LastBufferFrames} short {queued.ShortFrames}");
        if (session.WasBufferFullyConsumed(buffer)) throw new Exception("buffer returned before consumption");
        s2a_aaudio_set_output_allowed(0);
        if (test_emit_frame() != 1) throw new Exception("focus-lost callback was not silent");
        if (!SpinWait.SpinUntil(() => session.WasBufferFullyConsumed(buffer), 3000))
            throw new Exception("focus-lost buffer was not returned by the managed session");
        if (session.GetPlayedSampleCount() != 1) throw new Exception("played frame count incorrect");
        var released = session.PaceCounters;
        if (released.ReleasedBuffers != 1 || released.Queued != 0 || released.AppendedFrames != 1)
            throw new Exception($"pace after release: released {released.ReleasedBuffers} queued {released.Queued} frames {released.AppendedFrames}");
        Console.WriteLine("AAudio focus loss: silent output, production managed session returned the buffer");

        // #2946 在途深度（IS2AOutputDepth）：深度 = 排队未入环 + 已入环未出环；丢积压后深度恰为保留量，之后照常随出环减少。
        //   期望手算：环 1000 ms × 48 kHz × 4 字节 = 192000 字节，按 2 的幂取整为 262144 字节 = 65536 帧。
        //   排两段各 65536 帧（共 131072），出 5 帧 → 深度 131067；保留 80000 → 丢 51067（未入环的有 65531，够丢）、深度 80000；再出 3 帧 → 79997。
        //   已播（游戏看到的）按 PlaybackCredit：假设备出完 5 帧就不再回调，静默 40 ms 后放回按采样率追到已入环为止 —— 入环 = 环满 65536 + 出 5 帧腾出的 5 帧 = 65541，
        //   已播 = 焦点用例 1 + 65541 = 65542（深度只看回调真取走的，不受影响）；丢积压按已播记账 → 65542 + 51067 = 116609。
        s2a_aaudio_set_output_allowed(1);
        const int big = 65536 * 4;
        var b1 = new AudioBuffer { DataPointer = 1001, DataSize = big, Data = new byte[big] };
        var b2 = new AudioBuffer { DataPointer = 1002, DataSize = big, Data = new byte[big] };
        session.QueueBuffer(b1); session.QueueBuffer(b2);
        for (int i = 0; i < 5; i++) if (test_emit_frame() < 0) throw new Exception("no callback");
        if (!SpinWait.SpinUntil(() => session.S2ABufferedFrames == 131067 && session.GetPlayedSampleCount() == 65542, 5000))
            throw new Exception($"depth before drop {session.S2ABufferedFrames}, want 131067 (played {session.GetPlayedSampleCount()}, want 65542)");
        long dropped = session.S2ADropQueuedBeyond(80000);
        if (dropped != 51067) throw new Exception($"dropped {dropped}, want 51067");
        if (session.S2ABufferedFrames != 80000) throw new Exception($"depth after drop {session.S2ABufferedFrames}, want 80000");
        if (session.GetPlayedSampleCount() != 65542 + 51067) throw new Exception($"played after drop {session.GetPlayedSampleCount()}, want 116609");
        for (int i = 0; i < 3; i++) test_emit_frame();
        if (!SpinWait.SpinUntil(() => session.S2ABufferedFrames == 79997, 3000))
            throw new Exception($"depth after 3 more frames {session.S2ABufferedFrames}, want 79997");
        Console.WriteLine("AAudio output depth: queued + in ring, exact after dropping a backlog");
        return 0;
    }
}

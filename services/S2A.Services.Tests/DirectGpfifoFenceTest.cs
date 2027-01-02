using Ryujinx.Audio.Backends.Dummy;
using Ryujinx.HLE;
using Ryujinx.HLE.HOS.SystemState;
using System;
using System.IO;
using System.Text;

namespace S2A.Services.Tests
{
    // #3594（安卓 NVN 直连，一款回合制 RPG 起局卡死）：游戏自己在 GPU 通道上提交 GPFIFO（带「完成后递增围栏」），随即在 nvhost-ctrl 上
    //   EventWaitAsync 等这个围栏；真机应答 NvResult 5（Timeout：同步点没到、等待已挂上），之后再没有 IPC。
    //   安卓 NVN 直连会话不建托管 GPU（AndroidGameRuntime：direct composition: managed GPU disabled），提交的命令没人执行、同步点永远不推进。
    //   直连判定 S2ADirect.On 原先只问原生 s2a_gfx_mode()，安卓上它只在 vk 直连时为 1，NVN 直连时是 0：提交走了托管执行那条路。
    // 期望按 nvdrv 语义手算（不跑被测实现推）：
    //   ① 有托管 GPU 的会话、GPU 线程没取命令（同真机这局：没人执行）：提交后同步点没到 → EventWaitAsync 挂上等待 → NvResult 5
    //   ② 平台声明「没有托管 GPU」：提交当场推进同步点 → 同一个等待立即到达 → NvResult 0
    //   ③ 声明从 Host.ManagedGpu 经 Host.Boot 交到 S2ADirect：false → On=1；true → On=0；没声明 → 问原生（单测主程序没有 s2a_gfx_mode 导出）→ On=0
    public static unsafe partial class Program
    {
        [SoloTest("--direct-gpfifo-fence", Booted = true)]
        private static void DirectGpfifoFence()
        {
            // nvhost-as 要按 pid 找显卡侧进程：先照 PrepoSendTest 的夹具登记一个应用（Homebrew.npdm + 空 NACP）
            string root = Path.Combine(Path.GetTempPath(), $"s2a_direct_gpfifo_{Environment.ProcessId}");
            try
            {
                Directory.CreateDirectory(Path.Combine(root, "exefs"));
                Directory.CreateDirectory(Path.Combine(root, "ctl"));
                Directory.CreateDirectory(Path.Combine(root, "romfs"));
                File.Copy(Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "../../../../../compat/tree/src/Ryujinx.HLE/Homebrew.npdm")), Path.Combine(root, "exefs", "main.npdm"));
                File.WriteAllBytes(Path.Combine(root, "ctl", "control.nacp"), new byte[0x4000]);
                Host.Device.System.ServiceTable.WaitServicesReady();
                Application.Register(Host.Device, root);
                DirectGpfifoFenceCases();
            }
            finally
            {
                try { Directory.Delete(root, true); } catch { }
            }
        }

        private static void DirectGpfifoFenceCases()
        {
            byte* port = _game;
            Encoding.ASCII.GetBytes("sm:\0").CopyTo(new Span<byte>(port, 4));
            uint sm = (uint)Svc(0x1F, 0, 0, (ulong)port).Regs[1];
            Msg init = Msg.Cmif(0, Bytes(0L));
            init.SendPid = true;
            Call(sm, init);
            Reply gs = Call(sm, Msg.Cmif(1, Name8("nvdrv")));
            uint nv = gs.Move.Count == 1 ? gs.Move[0] : 0;
            uint tmem = FakeNative.TmemCreate((ulong)(_game + 0x8000), 0x4000, 3);
            Msg ni = Msg.Cmif(3, Bytes((long)0x4000));
            ni.Copy.Add(0xFFFF8001);
            ni.Copy.Add(tmem);
            Call(nv, ni);

            byte* path = _game + 0x100;
            int OpenDev(string dev)
            {
                byte[] p = Encoding.ASCII.GetBytes(dev);
                p.CopyTo(new Span<byte>(path, p.Length));
                Msg o = Msg.Cmif(0);
                o.A.Add(((ulong)path, (ulong)p.Length));
                return *(int*)Call(nv, o).Data;
            }

            uint Ioctl(int dfd, uint cmd, byte* args, int len)
            {
                Msg m = Msg.Cmif(1, Bytes(dfd, cmd));
                m.A.Add(((ulong)args, (ulong)len));
                m.B.Add(((ulong)args, (ulong)len));
                return *(uint*)Call(nv, m).Data;
            }

            int ctrlFd = OpenDev("/dev/nvhost-ctrl");
            // 每段各开一条 GPU 通道（各有自己的同步点）：① 那次提交的围栏没人执行，同步点停在半路，② 不能接着用它
            int Channel()
            {
                int asFd = OpenDev("/dev/nvhost-as-gpu");
                int gpuFd = OpenDev("/dev/nvhost-gpu");
                byte* bind = _game + 0x200;
                *(int*)bind = gpuFd;
                Ioctl(asFd, 0xC0044101, bind, 4);   // nvhost-as BindChannel
                return gpuFd;
            }

            // 提交 0 条命令、带「完成后递增围栏」（标志位 1 << 1）；回来的是本次的围栏 { 同步点, 值 }
            // 再登记事件槽、EventWaitAsync 等这个围栏（超时 -1 = 一直等），回 NvResult
            uint SubmitThenWait(int gpuFd, uint slot, out uint id, out uint value)
            {
                byte* sg = _game + 0x300;   // SubmitGpfifoArguments { Address, NumEntries, Flags, Fence { Id, Value } }
                *(long*)sg = 0; *(int*)(sg + 8) = 0; *(int*)(sg + 12) = 1 << 1; *(uint*)(sg + 16) = 0; *(uint*)(sg + 20) = 0;
                // nvhost-gpu Ioctl2（命令 11）：头 + 内联条目缓冲（同真机这局的 0xC018481B；普通 Ioctl 上这个号回 NotSupported）
                Msg sm2 = Msg.Cmif(11, Bytes(gpuFd, 0xC018481Bu));
                sm2.A.Add(((ulong)sg, 0x18)); sm2.A.Add(((ulong)(sg + 0x40), 8)); sm2.B.Add(((ulong)sg, 0x18));
                uint sr = *(uint*)Call(nv, sm2).Data;
                id = *(uint*)(sg + 16); value = *(uint*)(sg + 20);
                if (sr != 0) return 0xFFFF0000 | sr;
                byte* reg = _game + 0x400;
                *(uint*)reg = slot;
                Ioctl(ctrlFd, 0xC004001F, reg, 4);   // EventRegister
                byte* ew = _game + 0x500;   // EventWaitArguments { Fence { Id, Value }, Timeout, Value = 事件槽 }
                *(uint*)ew = id; *(uint*)(ew + 4) = value; *(int*)(ew + 8) = -1; *(uint*)(ew + 12) = slot;
                return Ioctl(ctrlFd, 0xC010001E, ew, 0x10);   // EventWaitAsync
            }

            bool before = S2ADirect.On;
            uint r1 = SubmitThenWait(Channel(), 0xb, out uint id1, out uint v1);
            Check("#3594 ① 有托管 GPU、没人执行：提交后 EventWaitAsync 等本次围栏（5 = 等待已挂上）", "S2ADirect.On=0、NvResult 5",
                $"S2ADirect.On={(before ? 1 : 0)}、NvResult {r1}");
            Console.WriteLine($"① 本次围栏 同步点 {id1} 值 {v1}");

            S2ADirect.BeginSession(managedGpu: false);
            uint r2 = SubmitThenWait(Channel(), 0xc, out uint id2, out uint v2);
            bool expired = Host.Device.System.HostSyncpoint.IsSyncpointExpired(id2, v2);
            Check("#3594 ② 声明没有托管 GPU：提交后 EventWaitAsync 等本次围栏", "S2ADirect.On=1、围栏当场到达、NvResult 0",
                $"S2ADirect.On={(S2ADirect.On ? 1 : 0)}、围栏{(expired ? "当场到达" : "没到")}、NvResult {r2}");
            Console.WriteLine($"② 本次围栏 同步点 {id2} 值 {v2}");
            S2ADirect.BeginSession(null);
        }

        [SoloTest("--direct-managed-gpu-declaration")]
        private static int DirectManagedGpuDeclaration()
        {
            string root = Path.Combine(Path.GetTempPath(), $"s2a_direct_decl_{Environment.ProcessId}");
            Directory.CreateDirectory(root);
            try
            {
                FakeNative.Install();
                string game = Path.Combine(root, "game"); Directory.CreateDirectory(game);
                AttachTestTimeZone(game);
                string state = Path.Combine(root, "state");
                var cfg = new HostConfiguration(game, state, SystemLanguage.AmericanEnglish, RegionCode.USA, "UTC", false, new HostUi());
                string BootOn(bool? managedGpu)
                {
                    Host.ManagedGpu = managedGpu;
                    Host.Boot(new StubRenderer(), new DummyHardwareDeviceDriver(), state, cfg);
                    string on = S2ADirect.On ? "1" : "0";
                    Host.ShutdownSessionServices();
                    Host.FinishShutdownSession();
                    return on;
                }
                string got = $"{BootOn(false)} / {BootOn(true)} / {BootOn(null)}";
                bool ok = got == "1 / 0 / 0";
                Console.WriteLine($"#3594 ③ Host.ManagedGpu = false / true / 没声明 → S2ADirect.On：期望 1 / 0 / 0 → 真结果 {got} {(ok ? "✓" : "✗")}");
                return ok ? 0 : 1;
            }
            finally { Host.ManagedGpu = null; try { Directory.Delete(root, true); } catch { } }
        }
    }
}

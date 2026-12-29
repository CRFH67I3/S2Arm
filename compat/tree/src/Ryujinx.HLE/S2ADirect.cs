using System.Runtime.InteropServices;

namespace Ryujinx.HLE
{
    /// <summary>
    /// S2A：双轨直连模式（docs/设计_直连架构.md §12.1 / §12.2）。直连模式下游戏的 NVN 由直连图形层接管，Ryujinx 这边剩下的 nvdrv / vi 调用
    /// 只回「没东西可画」：GPFIFO 提交直接成功、不执行（栅栏当场到达），vi 取到的帧直接放回、不出图。
    /// 模式起局判定一次：平台声明了本局有没有托管 GPU 就按声明（安卓），没声明就问原生层 s2a_gfx_mode()（0 通用 / 1 直连）；主程序没有这个导出（Ryujinx 自己的测试、没带直连的构建）按通用走
    /// </summary>
    public static unsafe class S2ADirect
    {
        public static bool On { get; private set; } = Probe(out _);

        private static int s_gpfifoNoted, s_frameNoted;

        /// <summary>
        /// 起局定一次。managedGpu：平台组装声明本局有没有托管 GPU 在跑（取走 GPFIFO 执行、把 vi 帧出图）。没有托管 GPU 时游戏提交的命令
        /// 没人执行、同步点永远不推进，等栅栏的线程就卡死（#3594：安卓 NVN 直连会话托管 GPU 不建，原生 s2a_gfx_mode 却只在 vk 直连时为 1）。
        /// null = 平台没声明（iOS / Mac / 鸿蒙），照旧问原生层 s2a_gfx_mode
        /// </summary>
        public static void BeginSession(bool? managedGpu = null)
        {
            string why;
            if (managedGpu.HasValue)
            {
                On = !managedGpu.Value;
                why = managedGpu.Value ? "平台声明：托管 GPU 在跑" : "平台声明：没有托管 GPU";
            }
            else
            {
                On = Probe(out why);
            }

            s_gpfifoNoted = 0;
            s_frameNoted = 0;
            System.Console.Error.WriteLine($"[s2a] 直连判定：S2ADirect.On={(On ? 1 : 0)}（{why}）");
        }

        /// <summary>直连下第一次吸收 GPFIFO 提交 / 放回 vi 帧时各记一行（读数：这条路本局有没有走到）</summary>
        internal static void NoteGpfifo(uint id, uint value)
        {
            if (System.Threading.Interlocked.Exchange(ref s_gpfifoNoted, 1) == 0)
            {
                System.Console.Error.WriteLine($"[s2a] 直连：首次 GPFIFO 提交不执行、栅栏当场到达（同步点 {id} → {value}）");
            }
        }

        internal static void NoteFrame()
        {
            if (System.Threading.Interlocked.Exchange(ref s_frameNoted, 1) == 0)
            {
                System.Console.Error.WriteLine("[s2a] 直连：首次 vi 帧直接放回、不交托管出图");
            }
        }

        /// <summary>直连图形层给一段客体内存（NVN 内存池）开 nvmap 句柄，返回句柄号（nvnTextureGetNvRmSurfaceNVX 用）</summary>
        public static int NvMapFromGuest(ulong address, uint size) => HOS.Services.Nv.NvDrvServices.NvMap.NvMapDeviceFile.S2AFromGuest(address, size);

        private static bool Probe(out string why)
        {
            if (!NativeLibrary.TryGetExport(NativeLibrary.GetMainProgramHandle(), "s2a_gfx_mode", out nint f))
            {
                why = "探测：主程序没有 s2a_gfx_mode 导出";
                return false;
            }

            int mode = ((delegate* unmanaged<int>)f)();
            why = $"探测：s2a_gfx_mode()={mode}";
            return mode == 1;
        }
    }
}

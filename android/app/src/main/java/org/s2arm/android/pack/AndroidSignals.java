package org.s2arm.android.pack;

import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;

/** GlibcProcess 取消用的信号（App 只能给自己 uid 的进程发；进程已退出的 ESRCH 忽略）。 */
public final class AndroidSignals implements GlibcProcess.Signals {
    @Override public void stop(int pid) { send(pid, OsConstants.SIGSTOP); }

    @Override public void kill(int pid) { send(pid, OsConstants.SIGKILL); }

    private static void send(int pid, int sig) {
        try {
            Os.kill(pid, sig);
        } catch (ErrnoException ignored) {
            // 已退出
        }
    }
}

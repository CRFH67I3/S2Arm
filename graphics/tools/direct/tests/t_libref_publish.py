#!/usr/bin/env python3
# 发布打包中途不动缓存仓（graphics/tools/direct/dsh/batch/Build.cs Metal.Packed / CommitRefs）：发布每写进分片一段 iOS 库，仓里那条要换成指向产物的引用。
#   引用记的是最终目录（<输出>/b-<链>），发布时分片还在 <输出>.stage.<进程号> 里。原先写一段就当场换：同一仓键在这次发布里再被读一次（两个库名字节相同），
#   原键已删、引用指向还不存在的最终目录 → 读不到 →「写分片 / 索引失败：缓存仓里 mtl/ios/… 的库读不到」整单失败。同链号重出时最终目录里正好有
#   布局相同的旧分片、读得到，所以只在换了链号（改翻译器、升级后再出包）时出现。
#   dsh_batch --libref-sim 走真实的 Store / LoadLib / Packed：k1 原键上是本次编的库字节，k2 只剩指向上一链号产物的引用；各有两个库名指着。
#   期望（按规则手算，不调被测实现）：首读取到 k1 原字节；k1、k2 各写进分片一段后再读，都取回原字节（发布中途仓不变）；提交后 k1 原键不在、
#   两条引用都指向本次最终目录且分片号 / 偏移 / 长度 / sha256 对、共写 2 条。
#   负对照（本脚本内置）：把 dsh/batch 拷一份、Packed 改回写一段当场换（= 改前），编出来跑同一例，两次再读都必须取不回（= 改前报红的样子）。
import atexit, os, shutil, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '../../../../translator')); import dsh_batch
CMD, _ = dsh_batch.get()
fails = []
def check(cond, msg):
    print(('  ✓ ' if cond else '  ✗ ') + msg)
    if not cond: fails.append(msg)

def run(cmd):
    with tempfile.TemporaryDirectory() as t:
        p = subprocess.run(cmd + ['--libref-sim', t], capture_output=True, text=True, timeout=120)
        line = (p.stdout.strip().splitlines() or [''])[-1]
        kv = dict(x.split('=', 1) for x in line.split() if '=' in x)
        return p.returncode, {k: int(v) for k, v in kv.items() if v.lstrip('-').isdigit()}, (p.stdout + p.stderr)[-400:]

rc, r, tail = run(CMD)
check(rc == 0, f'测试入口退 0（{tail if rc else "0"}）')
check(r.get('first') == 1, f'发布前按 k1 取回本次编的库字节（{r.get("first")}）')
check(r.get('reread_lib') == 1, f'k1 写进分片后同一次发布里再读，取回原字节（{r.get("reread_lib")}，期望 1）')
check(r.get('reread_oldref') == 1, f'k2（上一链号的引用）写进分片后再读，取回原字节（{r.get("reread_oldref")}，期望 1）')
check(r.get('orig_left') == 0, f'提交后 k1 原键那条库字节已删（{r.get("orig_left")}，期望 0：仓里不与产物两份并存）')
check(r.get('ref_to_new') == 2, f'提交后两条引用都指向本次最终目录、分片号 / 偏移 / 长度 / sha256 对（{r.get("ref_to_new")}，期望 2）')
check(r.get('refs') == 2, f'写了 {r.get("refs")} 条引用（期望 2：两个仓键各一条，同键的第二个库名不另记）')

print('【负对照开始】', flush=True)
BATCH = os.path.join(dsh_batch.DSH, 'batch'); neg_src = os.path.join(dsh_batch.DSH, f'.neg_batch_{os.getpid()}'); neg_out = tempfile.mkdtemp(prefix='t_libref_neg_')
atexit.register(lambda: (shutil.rmtree(neg_src, True), shutil.rmtree(neg_out, True)))
shutil.copytree(BATCH, neg_src, ignore=shutil.ignore_patterns('bin', 'obj'))
sp = os.path.join(neg_src, 'Build.cs'); src = open(sp, encoding='utf-8').read()
o = '        PendingRefs[key] = $"{RefDir}\\t{shard}\\t{off}\\t{len}\\t{sha}";\n'
check(src.count(o) == 1, '负对照改写点（Packed 里只记下引用那一行）命中 1 处')
open(sp, 'w', encoding='utf-8').write(src.replace(o, '        PendingRefs[key] = $"{RefDir}\\t{shard}\\t{off}\\t{len}\\t{sha}"; CommitRefs();   // 负对照：写一段当场换（改前）\n'))
dn = dsh_batch._dotnet()
with dsh_batch.xlock.held(os.path.join(dsh_batch.OUT, '.lock')):
    b = subprocess.run([dn, 'build', os.path.join(neg_src, 'dsh_batch.csproj'), '-c', 'Release', '-o', neg_out, '-nodeReuse:false', '-p:UseSharedCompilation=false', '-v', 'q', '-nologo'],
                       capture_output=True, text=True, timeout=1200)
check(b.returncode == 0, f'负对照编得出来（{(b.stdout + b.stderr).strip()[-300:] if b.returncode else "退出 0"}）')
if b.returncode == 0:
    rc, r, tail = run([dn, os.path.join(neg_out, 'dsh_batch.dll')])
    check(rc == 0 and r.get('reread_lib') == 0 and r.get('reread_oldref') == 0,
          f'负对照：写一段当场换后再读 k1 {r.get("reread_lib")}、k2 {r.get("reread_oldref")}（期望都 0，即改前出包报红的样子）')
print('【负对照结束】', flush=True)
print(f'{"✗" if fails else "✓"} t_libref_publish：{len(fails)} 处不符')
sys.exit(1 if fails else 0)

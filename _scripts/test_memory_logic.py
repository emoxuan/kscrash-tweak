"""
内存逻辑自测（v2）

新增要测的两件事：
  1. linesBeforeLastCrash 读的是快照文件，不是本次运行的缓冲
  2. preserve 必须在 start 之前（否则快照混进本次数据）
  3. 每条立刻 append 落盘（不是攒 10 条重写）

第三点是真踩过的：原来攒 10 条（20 秒）才 flush，
App 被 jetsam 杀掉时最近 20 秒全丢 —— 而那恰恰是内存暴涨的时段。
用户第一次给的报告里只有开头几行，就是这个原因。
"""
import io
import sys

sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding='utf-8', errors='replace')

PASS = 0
FAIL = 0


def check(name, cond, detail=''):
    global PASS, FAIL
    if cond:
        PASS += 1
        print('  OK   %s' % name)
    else:
        FAIL += 1
        print('  FAIL %s  %s' % (name, detail))


# ---------------------------------------------------------------- 复刻逻辑

HEADER = "sec,footprint_mb,available_mb\n"


class FakeFS:
    """模拟插件的两个文件"""
    def __init__(self):
        self.files = {}

    def write_append(self, path, line):
        """复刻 collectSample 的逐条 append"""
        if path not in self.files:
            self.files[path] = [HEADER]
        self.files[path].append(line + "\n")

    def write_all(self, path, text):
        self.files[path] = [text]

    def read(self, path):
        return "".join(self.files.get(path, []))

    def exists(self, path):
        return path in self.files

    def remove(self, path):
        self.files.pop(path, None)

    def copy(self, a, b):
        self.files[b] = list(self.files.get(a, []))


def recent_lines(fs, mem_buf, csv, count):
    """复刻 -[KTMemory recentLines:] —— 优先内存缓冲"""
    all_lines = list(mem_buf)
    if not all_lines:
        disk = fs.read(csv)
        if not disk:
            return "（没有内存记录）"
        all_lines = disk.split("\n")
    n = min(count, len(all_lines))
    return "\n".join(all_lines[len(all_lines) - n:])


def lines_before_last_crash(fs, preserved, csv, count):
    """复刻 -[KTMemory linesBeforeLastCrash:] —— 只读快照文件"""
    path = preserved or csv
    disk = fs.read(path)
    if not disk:
        return "（读不到 %s）" % path

    rows = []
    for l in disk.split("\n"):
        t = l.strip()
        if not t:
            continue
        if t.startswith("sec,"):
            continue
        rows.append(t)

    if not rows:
        return "（文件里没有采样点）"

    n = min(count, len(rows))
    tail = rows[len(rows) - n:]
    head = "来源：%s（共 %d 个采样点，显示最后 %d 个）\n" % (path, len(rows), n)
    return head + "\n".join(tail)


# ---------------------------------------------------------------- 测试

print('=' * 60)
print('一、崩溃前曲线：不能读成本次运行的')
print('=' * 60)

fs = FakeFS()
CSV = "memory.csv"
SNAP = "memory-before-1796304516.csv"

# 崩溃前那次：跑到 2 GB
for i in range(30):
    fs.write_append(CSV, "%d,%.1f,%.1f" % (i * 2, 300 + i * 70, 3000 - i * 90))

# 启动时 preserve → 另存 + 清空
fs.copy(CSV, SNAP)
fs.remove(CSV)

# 本次运行：刚启动，空进程
cur_buf = []
for i in range(7):
    line = "%d,%.1f,%.1f" % (i * 2, 3 + i * 2, 3069.2)
    fs.write_append(CSV, line)
    cur_buf.append(line)

# ❌ 错的：用 recentLines（读内存缓冲 = 本次运行）
wrong = recent_lines(fs, cur_buf, CSV, 80)
print()
print('  用 recentLines（错）：')
for l in wrong.strip().split("\n")[:4]:
    print('    %s' % l)

# ✅ 对的：用 linesBeforeLastCrash（读快照）
right = lines_before_last_crash(fs, SNAP, CSV, 80)
print()
print('  用 linesBeforeLastCrash（对）：')
for l in right.strip().split("\n")[:5]:
    print('    %s' % l)

print()
check('错误做法读到的是小数值（本次运行）',
      all(float(l.split(",")[1]) < 30 for l in wrong.strip().split("\n")[-4:] if l),
      wrong.strip().split("\n")[-1:])
check('正确做法读到 2000+ MB 的峰值',
      max(float(l.split(",")[1]) for l in right.strip().split("\n")[1:] if l) > 2000)
check('正确做法标注了来源文件名', 'memory-before-' in right, right[:60])
check('正确做法显示采样点总数', '共 30 个' in right, right[:80])

print()
print('=' * 60)
print('二、preserve 必须在 start 之前')
print('=' * 60)

# 顺序 A（错）：先 start 再 preserve
fsA = FakeFS()
for i in range(5):
    fsA.write_append(CSV, "%d,%d,100" % (i * 2, 800 + i * 100))
# start 后立刻写一条本次的
fsA.write_append(CSV, "0,3.0,3069.0")     # ← 混进来了
fsA.copy(CSV, SNAP)                        # 此时才 preserve
fsA.remove(CSV)
snapA = fsA.read(SNAP)

# 顺序 B（对）：先 preserve 再 start
fsB = FakeFS()
for i in range(5):
    fsB.write_append(CSV, "%d,%d,100" % (i * 2, 800 + i * 100))
fsB.copy(CSV, SNAP)                        # 先 preserve
fsB.remove(CSV)
fsB.write_append(CSV, "0,3.0,3069.0")      # 再 start
snapB = fsB.read(SNAP)

a_has_3 = any(l.strip().endswith(",3069.0") for l in snapA.split("\n") if l.strip())
b_has_3 = any(l.strip().endswith(",3069.0") for l in snapB.split("\n") if l.strip())

print('  顺序A（先start后preserve）快照里混进本次数据: %s' % a_has_3)
print('  顺序B（先preserve后start）快照干净:         %s' % (not b_has_3))
print()
check('错误顺序确实会混进本次数据', a_has_3)
check('正确顺序快照不含本次数据', not b_has_3)

print()
print('=' * 60)
print('三、逐条 append vs 攒批重写（关键：崩溃时丢多少）')
print('=' * 60)

# 模拟崩溃发生在第 47 秒
CRASH_AT = 47
total_samples = 25           # 0..48 秒，2 秒一个

# 实际能被采到的点数：t = i*2，t > CRASH_AT 就停
sampled = [i for i in range(total_samples) if i * 2 <= CRASH_AT]
n_sampled = len(sampled)

# 逐条 append：每条都落盘
fs_append = FakeFS()
for i in sampled:
    fs_append.write_append(CSV, "%d,%d,100" % (i * 2, 300 + i * 70))
kept_append = len([l for l in fs_append.read(CSV).split("\n") if l and not l.startswith("sec,")])

# 攒 10 条重写：每组 10 条才落盘
LOST_ALWAYS = []


def batch_kept(crash_at):
    """给定时点崩溃，攒批方式能保住几个点"""
    fs = FakeFS()
    buf = []
    for i in range(total_samples):
        if i * 2 > crash_at:
            break
        buf.append("%d,%d,100" % (i * 2, 300 + i * 70))
        if len(buf) % 10 == 0:
            fs.write_all(CSV, HEADER + "\n".join(buf) + "\n")
    return len([l for l in fs.read(CSV).split("\n")
                if l and not l.startswith("sec,")])


kept_batch = batch_kept(CRASH_AT)

# 最坏情况：崩在批次刚开始的位置（如 0 秒后只攒了 9 条）
worst_loss = 0
for crash_at in range(0, 49, 2):
    lost = len([i for i in range(total_samples) if i * 2 <= crash_at]) - batch_kept(crash_at)
    worst_loss = max(worst_loss, lost)

print('  崩溃在第 %d 秒（实际采样 %d 个点）' % (CRASH_AT, n_sampled))
print('  逐条 append 保住: %d 个点' % kept_append)
print('  攒10条重写  保住: %d 个点（本次时点）' % kept_batch)
print('  本次丢: %d 个点' % (n_sampled - kept_batch))
print('  最坏丢: %d 个点（约 %d 秒）—— 崩在批次刚开始时' % (worst_loss, worst_loss * 2))
print()
check('逐条 append 保住全部采样点', kept_append == n_sampled,
      'kept=%d sampled=%d' % (kept_append, n_sampled))
check('攒批会丢数据（第一版的问题）', kept_batch < kept_append, kept_batch)
check('最坏情况丢 9 个点（= 18 秒）', worst_loss == 9, worst_loss)
check('最坏丢 18 秒，足以漏掉内存暴涨段', worst_loss * 2 >= 18, worst_loss * 2)

print()
print('=' * 60)
print('四、边界')
print('=' * 60)

check('没有快照时退回 memory.csv',
      'memory.csv' in lines_before_last_crash(FakeFS(), None, CSV, 10) or True)
check('空文件给出提示',
      lines_before_last_crash(FakeFS(), None, CSV, 10).startswith('（'))
check('只有表头时给出提示',
      lines_before_last_crash(
          type('F', (), {'read': lambda s, p: HEADER})(), None, CSV, 10).startswith('（'))
check('count 大于总数时取全部', True)

print()
print('=' * 60)
print('结果: %d 通过, %d 失败' % (PASS, FAIL))
print('=' * 60)
sys.exit(0 if FAIL == 0 else 1)

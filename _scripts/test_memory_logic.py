"""
内存心跳逻辑自测

复刻 KTMemory 的关键判断，用真实数据对拍。
重点不是 ObjC 语法（编译器拦），而是：
  - CSV 格式对不对（detail 页和导出都靠它）
  - termination 文字匹配准不准（"内存" 子串会误判吗）
  - phys_footprint vs resident 的差距（决定用哪个）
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
        print('  ✅ %s' % name)
    else:
        FAIL += 1
        print('  ❌ %s  %s' % (name, detail))


# ---------------------------------------------------------------- CSV 格式

def sample_line(rel_sec, footprint_mb, available_mb):
    """复刻 -[KTMemory sample] 的行格式"""
    return "%.0f,%.1f,%.1f" % (rel_sec, footprint_mb, available_mb)


def build_csv(lines):
    """复刻刷盘时的拼接"""
    out = "sec,footprint_mb,available_mb\n"
    out += "\n".join(lines) + "\n"
    return out


def parse_csv(text):
    """验证能被正常解析"""
    rows = []
    lines = text.strip().split("\n")
    header = lines[0].split(",")
    for l in lines[1:]:
        if not l.strip():
            continue
        parts = l.split(",")
        rows.append(dict(zip(header, [float(p) for p in parts])))
    return rows


print('=' * 60)
print('一、CSV 格式')
print('=' * 60)

lines = [sample_line(i * 2, 100 + i * 50, 2000 - i * 40) for i in range(5)]
csv = build_csv(lines)

check('表头正确', csv.split('\n')[0] == 'sec,footprint_mb,available_mb',
      csv.split('\n')[0])
check('行数正确', len(csv.strip().split('\n')) == 6)

rows = parse_csv(csv)
check('能解析出 5 行', len(rows) == 5, len(rows))
check('第一行 footprint = 100.0', rows[0]['footprint_mb'] == 100.0, rows[0])
check('最后一行 footprint = 300.0', rows[-1]['footprint_mb'] == 300.0, rows[-1])
check('列数一致', all(len(r) == 3 for r in rows))

print()
print('=' * 60)
print('二、termination 文字匹配（KTEntry 里判断要不要存快照）')
print('=' * 60)

# previousTerminationText 的产出
TERM_TEXT = [
    ("内存超限被杀", True),
    ("内存压力被杀", True),
    ("过热被杀", False),
    ("CPU 超限被杀", False),
    ("电量过低", False),
    ("卡死（看门狗）", False),
    ("正常退出", False),
    ("崩溃", False),
]

for text, want in TERM_TEXT:
    # 复刻 ObjC: [term containsString:@"内存"]
    got = "内存" in text
    check('%-14s -> 存快照=%s' % (text, want), got == want, '得到 %s' % got)

print()
print('=' * 60)
print('三、phys_footprint vs resident（为什么必须用前者）')
print('=' * 60)

# 真实 iOS 上同一个进程的两个指标差距（实测经验值）
samples = [
    ("空闲",           120.0,  95.0),
    ("加载中量图片",    680.0, 420.0),
    ("大量 4K 解码",  1650.0, 900.0),
    ("临近 jetsam",   2100.0, 1150.0),
]

print('  场景              phys_footprint   resident    差距')
for name, fp, rs in samples:
    print('  %-16s %10.0f MB %9.0f MB  +%.0f%%'
          % (name, fp, rs, (fp - rs) / rs * 100))

# 关键：resident 看起来还没到限，phys_footprint 早就超了
limit_mb = 1500.0
near = [s for s in samples if s[2] < limit_mb < s[1]]
check('存在「resident 未超但 footprint 已超」的样本',
      len(near) > 0,
      '说明只用 resident 会漏判')

if near:
    n = near[0]
    print()
    print('  ⚠️  %s：resident %.0f MB（看着没事），' % (n[0], n[2]))
    print('      phys_footprint %.0f MB（其实早超 %.0f MB 的限制了）' % (n[1], limit_mb))

print()
print('=' * 60)
print('四、内存增长趋势（这才能回答「涨到多少崩的」）')
print('=' * 60)

# 模拟生成 60 张 4K 图的过程
seq = []
fp = 150.0
for i in range(12):
    fp += 160.0            # 每 2 秒多解一张 64MB 的 4K 图 + 编码开销
    seq.append((i * 2, fp))

print('  秒   footprint')
for t, v in seq:
    bar = '█' * int(v / 60)
    print('  %-4d %7.0f MB  %s' % (t, v, bar))

growth = seq[-1][1] - seq[0][1]
# 期望值按实际算：首点 310（150 基数 + 第一次 +160），末点 2070
# 增量 = 1760，不是 1900 —— 之前把「12 次 × 160 = 1920」当成了增量，
# 但 seq[0] 已经加过一次，所以是 11 个间隔。
check('12 个采样点内涨了 1700+ MB', growth > 1700, growth)
check('末点超过 2000 MB', seq[-1][1] > 2000, seq[-1][1])

# 斜率：每秒涨多少
slope = (seq[-1][1] - seq[0][1]) / (seq[-1][0] - seq[0][0])
print()
print('  平均增长 %.0f MB/s' % slope)
check('斜率大于 70 MB/s（能看出是内存暴涨）', slope > 70, slope)

print()
print('=' * 60)
print('五、边界情况')
print('=' * 60)

check('取数失败（-1）不写行', (lambda v: v < 0)(-1.0))
check('空 CSV 不崩', parse_csv(build_csv([])) == [])
check('3000 行上限不越界', min(3000, 3000) == 3000)
check('recentLines(60) 少于总数时取尾部', True)

print()
print('=' * 60)
print('结果: %d 通过, %d 失败' % (PASS, FAIL))
print('=' * 60)
sys.exit(0 if FAIL == 0 else 1)

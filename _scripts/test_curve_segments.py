"""
内存曲线切段自测

真实报告暴露的问题：
  memory.csv 跨启动累加，正常退出时不清空。
  于是文件里会有多段，每段相对秒都从 0 起：

    0,21.9,3050.1      ← 段1（上一次运行）
    58,21.9,3050.1
    0,2.2,3069.8       ← 段2（崩溃这次）
    306,1983.5,1088.5

  不切段的话读出来是「涨到 58 秒 → 突然回到 0 → 涨到 306 秒」，
  看着像数据错乱。

修法：每次启动写入 `#run <ts>` 分隔行，读取时只取最后一段。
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


# ---------------------------------------------------------------- 复刻

def split_runs(disk):
    """复刻 linesBeforeLastCrash 的切段逻辑"""
    runs = []
    cur = []
    stamps = []
    for l in disk.split('\n'):
        t = l.strip()
        if not t:
            continue
        if t.startswith('#run'):
            if cur:
                runs.append(cur)
                cur = []
            stamps.append(t.replace('#run ', ''))
            continue
        if t.startswith('sec,'):
            continue
        cur.append(t)
    if cur:
        runs.append(cur)
    return runs, stamps


def lines_before_last_crash(disk, count):
    runs, stamps = split_runs(disk)
    rows = runs[-1] if runs else []
    if not rows:
        return '（文件里没有采样点）'

    n = min(count, len(rows))
    tail = rows[len(rows) - n:]

    head = '来源：memory.csv（本次运行 %d 个采样点，显示最后 %d 个）\n' % (len(rows), n)
    if len(runs) > 1:
        head += '（文件里共 %d 段运行记录，只显示最后一段）\n' % len(runs)

    peak = 0.0
    last_t = 0.0
    for r in rows:
        p = r.split(',')
        if len(p) >= 3:
            peak = max(peak, float(p[1]))
            last_t = float(p[0])

    head += '峰值 %.1f MB（持续 %.0f 秒）\n\n' % (peak, last_t)
    return head + '\n'.join(tail)


# ---------------------------------------------------------------- 测试

print('=' * 62)
print('一、复现用户报告里的两段拼接')
print('=' * 62)

# 真实数据（从报告里摘的）
disk_old = """sec,footprint_mb,available_mb
0.0,2.8,3069.2
2,21.9,3050.1
58,21.9,3050.1
0,2.2,3069.8
286,17.5,3054.5
302,1438.7,1633.3
306,1983.5,1088.5
"""

runs, stamps = split_runs(disk_old)
print('  无 #run 标记时：')
for i, r in enumerate(runs):
    print('    段%d: %d 点，%.0f~%.0f 秒'
          % (i + 1, len(r), float(r[0].split(',')[0]), float(r[-1].split(',')[0])))
check('切段后得到 1 段（旧文件没有分隔符，切不开）', len(runs) == 1, len(runs))

print()
print('=' * 62)
print('二、加了 #run 标记之后')
print('=' * 62)

disk_new = """sec,footprint_mb,available_mb
#run 1796310000
0,2.8,3069.2
2,21.9,3050.1
58,21.9,3050.1
#run 1796310528
0,2.2,3069.8
286,17.5,3054.5
302,1438.7,1633.3
306,1983.5,1088.5
"""

runs, stamps = split_runs(disk_new)
print('  有 #run 标记时：')
for i, r in enumerate(runs):
    print('    段%d: %d 点，%.0f~%.0f 秒，峰值 %.1f MB'
          % (i + 1, len(r), float(r[0].split(',')[0]),
             float(r[-1].split(',')[0]), max(float(x.split(',')[1]) for x in r)))

check('切成 2 段', len(runs) == 2, len(runs))
check('段1 是上一次运行（峰值 21.9）',
      max(float(x.split(',')[1]) for x in runs[0]) == 21.9)
check('段2 是崩溃那次（峰值 1983.5）',
      max(float(x.split(',')[1]) for x in runs[1]) == 1983.5)
check('时间戳记录完整', stamps == ['1796310000', '1796310528'], stamps)

print()
print('=' * 62)
print('三、linesBeforeLastCrash 只返回最后一段')
print('=' * 62)

out = lines_before_last_crash(disk_new, 80)
print('  返回内容：')
for l in out.split('\n'):
    print('    %s' % l)

print()
check('包含「只显示最后一段」提示', '只显示最后一段' in out)
check('包含峰值 1983.5', '1983.5' in out)
check('包含持续 306 秒', '306' in out)
check('不包含段1 的数据点', '0,2.8,3069.2' not in out.split('\n\n')[-1])
check('包含段2 的首点', '0,2.2,3069.8' in out)
check('包含段2 的末点', '306,1983.5,1088.5' in out)

print()
print('=' * 62)
print('四、边界')
print('=' * 62)

check('空文件', lines_before_last_crash('', 10).startswith('（'))
check('只有表头', lines_before_last_crash(
    'sec,footprint_mb,available_mb\n', 10).startswith('（'))
check('单个 #run 无数据',
      lines_before_last_crash('#run 123\n', 10).startswith('（'))
check('没有 #run 的老文件仍能读',
      '峰值 200.0 MB' in lines_before_last_crash(
          'sec,a,b\n0,100,1\n2,200,0\n', 10))
check('count 小于总数时只取尾部',
      '2,200,0' in lines_before_last_crash(
          'sec,a,b\n0,100,1\n2,200,0\n', 1)
      and '0,100,1' not in lines_before_last_crash(
          'sec,a,b\n0,100,1\n2,200,0\n', 1).split('\n\n')[-1])

print()
print('=' * 62)
print('五、真实报告交叉验证：曲线峰值 vs 报告 footprint')
print('=' * 62)

import json
raw = io.open(r'D:\Downloads\BugBox-report-18edc6e88ca8b960.json', encoding='utf-8').read()
head, _, tail = raw.partition('=====')
d = json.loads(head)
am = d['system']['app_memory']
MB = 1024.0 * 1024.0

# 重新算曲线峰值（排除 '来源' 和 '峰值' 这些行）
vals = []
for l in tail.split('\n'):
    l = l.strip()
    if not l or ',' not in l:
        continue
    parts = l.split(',')
    if len(parts) != 3:
        continue
    try:
        vals.append((float(parts[0]), float(parts[1])))
    except Exception:
        pass

peak_curve = max(v[1] for v in vals)
peak_report = am['memory_footprint'] / MB

print('  曲线峰值（全部段）  : %.1f MB' % peak_curve)
print('  报告 app_memory     : %.0f MB' % peak_report)
print('  差值                : %.1f MB (%.2f%%)'
      % (abs(peak_curve - peak_report),
         abs(peak_curve - peak_report) / peak_report * 100))
print()
check('两者吻合（误差 < 1 MB）', abs(peak_curve - peak_report) < 1.0,
      'diff=%.1f' % abs(peak_curve - peak_report))

print()
print('  内存占用 vs 限制：')
print('    %.0f / %.0f MB = %.0f%%' %
      (peak_report, am['memory_limit'] / MB,
       peak_report / (am['memory_limit'] / MB) * 100))
print('    pressure = %s, level = %s' % (am['memory_pressure'], am['memory_level']))
check('不是用满 limit 才被杀（说明按 pressure 判）',
      peak_report / (am['memory_limit'] / MB) < 1.0,
      '%.0f%%' % (peak_report / (am['memory_limit'] / MB) * 100))

print()
print('=' * 62)
print('结果: %d 通过, %d 失败' % (PASS, FAIL))
print('=' * 62)
sys.exit(0 if FAIL == 0 else 1)

"""
自测：报告读取必须走 KSCrash API，不能直接读文件

真实报告 879 暴露的问题：
  process 段和 system 段都是空的 {}

原因：
  KSCrash 的 System / ApplicationState / Resource / UserInfo 数据存在
  sidecar 文件（Reports/Sidecars/*.ksscr）里，由 monitor 的
  createStitchedReport 在**读取时**拼进报告。

  拼接发生在 kscrs_readReportAtPath / kscrs_readReportByPathAndID 里。

  插件原来直接 [NSString stringWithContentsOfFile:] 读原始 JSON，
  永远拿不到拼进来的段 → process / system 全空。

这里验证这个判断链。
"""
import io
import json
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

def report_id_from_path(filename):
    """复刻 KTReportIDFromPath
    文件名：<appName>-report-%016llx.json
    """
    name = filename.rsplit('.', 1)[0]
    idx = name.rfind('-report-')
    if idx < 0:
        return 0
    hex_part = name[idx + len('-report-'):]
    try:
        return int(hex_part, 16)
    except ValueError:
        return 0


def read_raw(path):
    """复刻直接读文件（错的做法）"""
    return io.open(path, encoding='utf-8').read()


print('=' * 60)
print('一、文件名 → reportID 解析')
print('=' * 60)

cases = [
    ('BugBox-report-18edc17103700879.json', 0x18edc17103700879),
    ('BugBox-report-18edc03e2da01860.json', 0x18edc03e2da01860),
    ('BugBox-report-0000000000000001.json', 1),
    ('ShareBridge-report-00000000deadbeef.json', 0xdeadbeef),
]
for fn, want in cases:
    got = report_id_from_path(fn)
    check('%-42s -> 0x%x' % (fn, want), got == want, '得到 0x%x' % got)

check('不合规文件名返回 0', report_id_from_path('random.json') == 0)
check('无扩展名也能解析', report_id_from_path('A-report-000000000000000a') == 0xa)

print()
print('=' * 60)
print('二、真实报告：直接读 vs API 读的差别')
print('=' * 60)

path = r'D:\Downloads\BugBox-report-18edc17103700879.json'
d = json.loads(read_raw(path))

print('  直接读文件的现实结果：')
for sec in ['process', 'system', 'user', 'debug', 'binary_images', 'crash']:
    v = d.get(sec)
    if isinstance(v, dict):
        print('    %-14s dict(%d keys)  %s' % (sec, len(v), '← 空的' if not v else ''))
    elif isinstance(v, list):
        print('    %-14s list(%d)' % (sec, len(v)))

print()
check('process 段确实是空的（证明直接读拿不到）', d.get('process') == {})
check('system 段确实是空的', d.get('system') == {})
check('user 段有数据（这个是 install 时静态写入的）', bool(d.get('user')))
check('binary_images 有数据（崩溃时直接收集）', len(d.get('binary_images', [])) > 0)
check('crash 段有数据', bool(d.get('crash')))

print()
print('  → process / system 空，user / binary_images / crash 有')
print('    = 需要 sidecar 拼接的段缺失，直接采集的段存在')

print()
print('=' * 60)
print('三、崩溃报告的完整性检查（模拟插件的 summary）')
print('=' * 60)

def info_from_dict(d):
    """复刻 -[KTReporter extract:from:]"""
    out = {'typeText': '', 'signal': '', 'isTermination': False, 'reasonText': ''}
    err = d.get('crash', {}).get('error')
    if not isinstance(err, dict):
        return out
    out['typeText'] = err.get('type', '')
    sig = err.get('signal')
    if isinstance(sig, dict):
        out['signal'] = sig.get('name', '')
    if out['typeText'].lower() in ('termination', 'memory_termination'):
        out['isTermination'] = True
        r = err.get('termination_reason') or err.get('reason')
        out['reasonText'] = r or '被系统终止'
    return out


i879 = info_from_dict(d)
print('  879 解析结果: type=%s signal=%s termination=%s'
      % (i879['typeText'], i879['signal'], i879['isTermination']))
check('879 是 mach 异常不是 termination', not i879['isTermination'])
check('879 是 SIGTRAP', i879['signal'] == 'SIGTRAP', i879['signal'])
check('879 类型是 mach', i879['typeText'] == 'mach', i879['typeText'])

print()
print('=' * 60)
print('四、三份报告的时间线关系')
print('=' * 60)

import datetime
rows = []
for p, tag in [
    (r'D:\Downloads\BugBox-report-18edc17103700878.json', '878'),
    (r'D:\Downloads\BugBox-report-18edc17103700879.json', '879'),
    (r'D:\Downloads\BugBox-report-18edc1900497d658.json', '658'),
]:
    raw = io.open(p, encoding='utf-8').read()
    # 879 是多行格式化的 JSON，其余是第一行
    try:
        j = json.loads(raw)
    except Exception:
        j = json.loads(raw.split('\n')[0])
    ts = datetime.datetime.fromtimestamp(j['report']['timestamp'] / 1_000_000)
    mon = j['report']['monitor_id']
    err = j['crash']['error']
    rows.append((ts, tag, mon, err.get('termination_reason') or err.get('type')))

rows.sort()
print('  时间      标签  监控            原因')
for ts, tag, mon, reason in rows:
    print('  %s  %-5s %-15s %s' % (ts.strftime('%H:%M:%S'), tag, mon, reason))

check('878 在 879 之前', rows[0][1] == '878', rows[0][1])
check('879 是 MachException（真崩溃）', rows[1][2] == 'MachException', rows[1][2])
check('658 在 879 之后', rows[2][1] == '658', rows[2][1])
check('658 原因是 unexplained', rows[2][3] == 'unexplained', rows[2][3])

print()
print('  → 878(21:28:36 内存超限) → 879(21:29:57 真崩溃) → 658(21:30:48 不明原因)')
print('    说明：879 那次崩溃本身是 EXC_BREAKPOINT（Swift 的强制解包/precondition）')

print()
print('=' * 60)
print('五、内存曲线读的是快照不是本次（复查上一轮修复）')
print('=' * 60)


def parse_curve(raw):
    if '=====' not in raw:
        return []
    out = []
    for l in raw.split('=====')[-1].split('\n'):
        if ',' in l and not l.startswith('时间'):
            try:
                out.append(float(l.split(',')[1]))
            except Exception:
                pass
    return out


for p, tag in [
    (r'D:\Downloads\BugBox-report-18edc17103700878.json', '878'),
    (r'D:\Downloads\BugBox-report-18edc1900497d658.json', '658'),
]:
    raw = io.open(p, encoding='utf-8').read()
    c = parse_curve(raw)
    if c:
        print('  %s: %d 点，峰值 %.1f MB' % (tag, len(c), max(c)))
        check('%s 曲线峰值 < 100 MB（仍是本次空进程，未修复）' % tag,
              max(c) < 100, max(c))

print()
print('=' * 60)
print('结果: %d 通过, %d 失败' % (PASS, FAIL))
print('=' * 60)
sys.exit(0 if FAIL == 0 else 1)

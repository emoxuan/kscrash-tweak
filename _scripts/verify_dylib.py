import io
import os
import struct
import sys

sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding='utf-8', errors='replace')

# 文件已经用 PowerShell 下载好了（Python 的 SSL 证书链在这台机器上不通）
OUT = r'D:\.dsh-wd\kscrash-tweak\dist\KSCrashTweak-2269fa2.dylib'
if not os.path.exists(OUT):
    print('缺少 %s，先用 PowerShell 下载：' % OUT)
    print('  Invoke-WebRequest <url> -OutFile "%s"' % OUT)
    sys.exit(2)

d = open(OUT, 'rb').read()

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


def has_ascii(needles):
    return all(n in d for n in needles)


def has_cn(strings):
    """ObjC 的 @"中文" 编译成 UTF-16LE，不是 UTF-8"""
    return all(s.encode('utf-16-le') in d for s in strings)


print()
print('=== Mach-O 头 ===')
magic = struct.unpack('<I', d[:4])[0]
cputype, cpusubtype, filetype = struct.unpack('<iiI', d[4:16])
check('magic 0xFEEDFACF (arm64)', magic == 0xFEEDFACF, hex(magic))
check('cputype arm64', cputype == 16777228, cputype)
check('filetype MH_DYLIB (6)', filetype == 6, filetype)
print('  大小 %.1f KB' % (len(d) / 1024))

print()
print('=== 一、崩溃捕获（4 类 + termination） ===')
check('Signal 监控', b'KSCrashMonitor_Signal' in d)
check('Mach 异常监控', b'KSCrashMonitor_MachException' in d)
check('C++ 异常监控', b'KSCrashMonitor_CPPException' in d)
check('ObjC 异常监控', b'KSCrashMonitor_NSException' in d)
check('Termination 监控', b'kscm_termination_getAPI' in d)
check('termination_reason 字段', b'termination_reason' in d)

print()
print('=== 二、报告落盘（.json + /Reports） ===')
check('文件名格式 -report-', b'-report-' in d)
check('后缀 .json', b'.json' in d)
check('Reports 子目录', b'Reports' in d)
check('共享目录路径', b'/var/mobile/Documents/KSCrashTweak' in d)

print()
print('=== 三、报告解析 ===')
check('KTReportInfo 类', b'KTReportInfo' in d)
check('summaryText', b'summaryText' in d)
check('isTermination 标记', b'isTermination' in d)
check('13 种终止原因常量', has_ascii([b'memory_limit', b'memory_pressure',
                                      b'thermal', b'low_battery', b'unexplained']))
check('中文原因文案', has_cn(['内存压力被杀', '内存超限被杀', '无栈（系统终止）']))

print()
print('=== 四、UI ===')
check('悬浮球独立 window', b'KTFloatingWindow' in d)
check('hitTarget 精确命中', b'hitTarget' in d)
check('旧 hitTestSubview 已移除', b'hitTestSubview' not in d)
check('报告列表 VC', b'KTCrashListVC' in d)
check('报告详情 VC', b'KTCrashDetailVC' in d)
check('插件日志', b'KTLog' in d)
check('列表空态文案', has_cn(['还没有崩溃报告']))
check('导出（UIActivityViewController）', b'UIActivityViewController' in d)

print()
print('=== 五、入口 ===')
check('constructor 入口', b'KSCrashTweakInit' in d)
check('init 段存在', b'__mod_init_func' in d or b'__init_offsets' in d)

print()
print('=' * 50)
print('结果: %d 通过, %d 失败' % (PASS, FAIL))
print('=' * 50)
sys.exit(0 if FAIL == 0 else 1)

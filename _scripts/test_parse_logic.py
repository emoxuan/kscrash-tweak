"""
KSCrashTweak 逻辑自测

为什么用 Python 自测：
  这台机器没有 macOS / Xcode，编不了 XCTest。
  但真正容易错的**不是** ObjC 语法（编译器会拦），
  而是**解析逻辑**：.ips / .json 的格式差异、字段名、终止原因映射。
  这些东西 ObjC 编译得过、运行时却静默出错，只能用真实数据对拍。

这里把 ObjC 的解析逻辑一比一复刻成 Python，跑真实格式样本。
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
        print('  ✅ %s' % name)
    else:
        FAIL += 1
        print('  ❌ %s  %s' % (name, detail))


# ---------------------------------------------------------------- 样本构造

# Apple .ips：第一行元数据 + 正文
IPS_HEADER = json.dumps({
    "app_name": "BugBox", "timestamp": "2026-12-03 20:30:00.00 +0800",
    "bug_type": "309", "os_version": "iPhone OS 16.4.1 (20E252)",
    "name": "BugBox", "bundleID": "com.emoxuan.bugbox",
})

# KSCrash 自己的 .json：单段完整 JSON
JSON_TERMINATION = json.dumps({
    "report": {"id": "X1", "version": {"major": 3, "minor": 0},
               "monitorId": "Termination"},
    "crash": {"error": {
        "type": "termination",
        "termination_reason": "memory_pressure",
        "is_fatal": True,
        "is_clean_exit": False,
        "signal": {"signal": 9, "name": "SIGKILL", "code": 0},
    }},
})

JSON_SIGSEGV = json.dumps({
    "crash": {"error": {
        "type": "signal",
        "signal": {"signal": 11, "name": "SIGSEGV", "code": 1},
    }},
    "threads": [{"index": 0, "crashed": True}],
})

JSON_NSX = json.dumps({
    "crash": {"error": {
        "type": "nsexception",
        "nsexception": {"name": "NSRangeException",
                        "reason": "index 5 beyond bounds"},
        "signal": {"signal": 6, "name": "SIGABRT", "code": 0},
    }},
})


# ---------------------------------------------------------------- 复刻 ObjC 逻辑

TERM_MAP = {
    "clean": "正常退出", "crash": "崩溃", "hang": "卡死（看门狗）",
    "first_launch": "首次启动", "low_battery": "电量过低",
    "memory_limit": "内存超限被杀", "memory_pressure": "内存压力被杀",
    "thermal": "过热被杀", "cpu": "CPU 超限被杀",
    "os_upgrade": "系统升级后", "app_upgrade": "App 升级后",
    "reboot": "设备重启", "unexplained": "不明原因终止", "none": "未知",
}


def human_termination(raw):
    return TERM_MAP.get(raw.lower(), raw)


def info_for_report(text):
    """复刻 -[KTReporter infoForReportAtPath:] 的解析部分"""
    out = {"typeText": "", "signal": "", "isTermination": False, "reasonText": ""}

    head = text[:256 * 1024]

    for raw in head.split("\n"):
        line = raw.strip()
        if len(line) < 8:
            continue
        if not line.startswith("{"):
            continue
        try:
            d = json.loads(line)
        except Exception:
            continue
        if not isinstance(d, dict):
            continue
        if not isinstance(d.get("crash"), dict):
            continue

        err = d["crash"].get("error")
        if not isinstance(err, dict):
            break

        t = err.get("type")
        if isinstance(t, str):
            out["typeText"] = t

        sig = err.get("signal")
        if isinstance(sig, dict):
            n = sig.get("name")
            if isinstance(n, str):
                out["signal"] = n

        lt = out["typeText"].lower()
        if lt in ("termination", "memory_termination"):
            out["isTermination"] = True
            r = err.get("termination_reason") or err.get("reason")
            out["reasonText"] = human_termination(r) if isinstance(r, str) else "被系统终止"
        break

    return out


def summary_text(info):
    """复刻 -[KTReportInfo summaryText]"""
    if info["isTermination"]:
        return "%s · 无栈（系统终止）" % info["reasonText"]
    if info["signal"]:
        return "%s · %s" % (info["signal"], info["typeText"])
    return info["typeText"]


# ---------------------------------------------------------------- 测试

print('=' * 60)
print('一、报告后缀识别')
print('=' * 60)


def recognizable(ext):
    """复刻 reportPaths 里的后缀判断"""
    return ext.lower() in ("ips", "json")


check('.json 被识别（KSCrash 实际用的）', recognizable('json'))
check('.ips 被识别（Apple 格式）', recognizable('ips'))
check('.txt 被排除', not recognizable('txt'))
check('.ksscr 被排除（侧车文件）', not recognizable('ksscr'))

print()
print('=' * 60)
print('二、.ips 两段式解析（曾经读不到 crash 段）')
print('=' * 60)

ips = IPS_HEADER + '\n' + JSON_SIGSEGV
r = info_for_report(ips)
check('.ips 能读到 crash 段', r['typeText'] == 'signal', '得到 %r' % r['typeText'])
check('.ips 能读到信号名', r['signal'] == 'SIGSEGV', '得到 %r' % r['signal'])

print()
print('=' * 60)
print('三、KSCrash .json 单段解析')
print('=' * 60)

r = info_for_report(JSON_TERMINATION)
check('.json termination 类型', r['typeText'] == 'termination', '得到 %r' % r['typeText'])
check('.json termination 标记', r['isTermination'] is True)
check('.json 终止原因翻译', r['reasonText'] == '内存压力被杀', '得到 %r' % r['reasonText'])
check('summary 写明无栈', '无栈' in summary_text(r), summary_text(r))

r2 = info_for_report(JSON_SIGSEGV)
check('普通崩溃不算 termination', r2['isTermination'] is False)
check('普通崩溃 summary 带信号', summary_text(r2) == 'SIGSEGV · signal', summary_text(r2))

r3 = info_for_report(JSON_NSX)
check('nsexception 类型', r3['typeText'] == 'nsexception')
check('nsexception 信号 SIGABRT', r3['signal'] == 'SIGABRT')

print()
print('=' * 60)
print('四、终止原因映射（13 个精确值）')
print('=' * 60)

for raw, want in [
    ('memory_limit', '内存超限被杀'),
    ('memory_pressure', '内存压力被杀'),   # 前缀与上一项相同，测会不会串
    ('thermal', '过热被杀'),
    ('cpu', 'CPU 超限被杀'),
    ('low_battery', '电量过低'),
    ('unexplained', '不明原因终止'),
    ('hang', '卡死（看门狗）'),
]:
    got = human_termination(raw)
    check('%-16s -> %s' % (raw, want), got == want, '得到 %r' % got)

print()
print('=' * 60)
print('五、边界情况')
print('=' * 60)

check('空文件不崩', info_for_report('')['typeText'] == '')
check('纯垃圾文本不崩', info_for_report('hello\nworld\n')['typeText'] == '')
check('元数据只有 JSON 但无 crash 段', info_for_report(IPS_HEADER)['typeText'] == '')
check('crash 段缺 error 不崩', info_for_report(json.dumps({"crash": {}}))['typeText'] == '')

# 老版本 KSCrash 的 memory_termination
old = json.dumps({"crash": {"error": {"type": "memory_termination",
                                      "termination_reason": "memory_limit"}}})
r_old = info_for_report(old)
check('老版 memory_termination 也认', r_old['isTermination'] is True, r_old)
check('老版原因翻译正确', r_old['reasonText'] == '内存超限被杀', r_old['reasonText'])

print()
print('=' * 60)
print('结果: %d 通过, %d 失败' % (PASS, FAIL))
print('=' * 60)
sys.exit(0 if FAIL == 0 else 1)

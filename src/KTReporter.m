#import "KTReporter.h"
#import "KTMemory.h"
#import "KTLog.h"

// KSCrash 的引入方式要兼容两种情况：
//   1. SPM 依赖 —— 头文件在模块映射里，用 <KSCrashRecording/...>
//   2. 万一是 framework —— @import 更稳
// 用 __has_include 判断，两种都能编。
#if __has_include(<KSCrashRecording/KSCrash.h>)
#import <KSCrashRecording/KSCrash.h>
#import <KSCrashRecording/KSCrashConfiguration.h>
#import <KSCrashRecording/KSCrashReportStore.h>
#import <KSCrashRecording/KSCrashReport.h>
#else
@import KSCrashRecording;
#endif

@implementation KTReportInfo

- (NSString *)summaryText {
    if (self.isTermination) {
        return [NSString stringWithFormat:@"%@ · 无栈（系统终止）", self.reasonText];
    }
    if (self.signal.length) {
        return [NSString stringWithFormat:@"%@ · %@", self.signal, self.typeText];
    }
    return self.typeText;
}

@end

@implementation KTReporter {
    BOOL _installed;
    NSString *_installError;
}

+ (instancetype)shared {
    static KTReporter *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [KTReporter new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _installed = NO;
    }
    return self;
}

- (BOOL)installed { return _installed; }
- (NSString *)installError { return _installError; }

- (NSString *)reportDir {
    // ⚠️ 关键：KSCrash 会自己再拼一层 "Reports"
    //
    // 源码里（KSCrash.m）：
    //   reportsPath = [installPath stringByAppendingPathComponent:
    //                     [KSCrashReportStore defaultInstallSubfolder]];
    // 而 defaultInstallSubfolder 返回 @KSCRS_DEFAULT_REPORTS_FOLDER，
    // 定义是 #define KSCRS_DEFAULT_REPORTS_FOLDER "Reports"
    //
    // 所以真实路径是 <installPath>/Reports/<appName>-report-%016llx.json
    NSString *dir = [[KTLog storageDir] stringByAppendingPathComponent:@"Reports"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return dir;
}

- (void)installIfNeeded {
    if (_installed) return;

    KSCrashConfiguration *cfg = [KSCrashConfiguration new];

    // 监控类型
    //
    // 前四个捕获「进程自己崩」：信号 / Mach 异常 / C++ / ObjC 异常。
    //
    // Termination 负责「进程被系统杀掉」：内存超限 / 内存压力 / 过热 /
    // CPU 超限 / 电量过低 / 不明原因。这类终止进程自己感知不到
    // （SIGKILL 拦不住），KSCrash 在**下次启动时**读 run context 补写。
    //
    // System / ApplicationState / UserInfo / Resource 属于
    // KSCrashMonitorTypeRequired —— 无论传什么都强制加上。
    cfg.monitors = KSCrashMonitorTypeSignal
                 | KSCrashMonitorTypeMachException
                 | KSCrashMonitorTypeCPPException
                 | KSCrashMonitorTypeNSException
                 | KSCrashMonitorTypeTermination;

    NSString *hostName = [NSBundle mainBundle].infoDictionary[@"CFBundleName"] ?: @"?";
    NSString *hostVer  = [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"?";
    NSString *hostBid  = [NSBundle mainBundle].bundleIdentifier ?: @"?";
    cfg.userInfoJSON = @{
        @"kscrash_tweak_host_name": hostName,
        @"kscrash_tweak_host_version": hostVer,
        @"kscrash_tweak_host_bundle": hostBid,
    };

    cfg.installPath = [KTLog storageDir];
    cfg.reportStoreConfiguration.maxReportCount = 30;
    cfg.addConsoleLogToReport = YES;
    cfg.enableSwiftAsyncStackTraces = YES;

    NSError *err = nil;
    @try {
        _installed = [[KSCrash sharedInstance] installWithConfiguration:cfg error:&err];
    } @catch (NSException *e) {
        _installed = NO;
        _installError = [NSString stringWithFormat:@"异常: %@", e.reason];
    }

    if (_installed) {
        [[KTLog shared] log:@"KSCrash 已安装，报告目录 %@", [self reportDir]];
        [[KTLog shared] log:@"宿主: %@ %@ (%@)", hostName, hostVer, hostBid];
        [[KTLog shared] log:@"监控: signal/mach/cpp/ns/termination"];
    } else {
        _installError = _installError ?: err.localizedDescription ?: @"未知原因";
        [[KTLog shared] error:@"KSCrash 安装失败: %@", _installError];
    }
}

- (NSArray<NSString *> *)reportPaths {
    NSString *dir = [self reportDir];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *names = [fm contentsOfDirectoryAtPath:dir error:nil];
    if (!names) return @[];

    // KSCrash 的报告后缀是 .json（文件名 <appName>-report-%016llx.json）。
    // .ips 是 Apple 系统日志的后缀，两种都收以防混放。
    NSMutableArray *ips = [NSMutableArray array];
    for (NSString *n in names) {
        NSString *ext = n.pathExtension.lowercaseString;
        if ([ext isEqualToString:@"ips"] || [ext isEqualToString:@"json"]) {
            [ips addObject:[dir stringByAppendingPathComponent:n]];
        }
    }

    [ips sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSDate *da = [fm attributesOfItemAtPath:a error:nil].fileModificationDate ?: [NSDate distantPast];
        NSDate *db = [fm attributesOfItemAtPath:b error:nil].fileModificationDate ?: [NSDate distantPast];
        return [db compare:da];
    }];
    return ips;
}

/// 从文件名解析 reportID
///
/// 文件名格式：<appName>-report-%016llx.json
/// 例：BugBox-report-18edc03e2da01860.json → 0x18edc03e2da01860
static int64_t KTReportIDFromPath(NSString *path) {
    NSString *name = path.lastPathComponent.stringByDeletingPathExtension;
    NSRange r = [name rangeOfString:@"-report-" options:NSBackwardsSearch];
    if (r.location == NSNotFound) return 0;
    NSString *hex = [name substringFromIndex:NSMaxRange(r)];
    unsigned long long v = 0;
    if (![[NSScanner scannerWithString:hex] scanHexLongLong:&v]) return 0;
    return (int64_t)v;
}

- (NSString *)textForReportAtPath:(NSString *)path {
    // ⚠️ 必须用 KSCrash 的 API 读，**不能直接 [NSString stringWithContentsOfFile:]**
    //
    // 原因：KSCrash 有一批「sidecar」文件（<storage>/Reports/Sidecars/...ksscr），
    // System / ApplicationState / Resource / UserInfo 这些监控的数据都存在那里，
    // 由 monitor 的 createStitchedReport 在**读取时**拼进报告。
    //
    // 拼接发生在 kscrs_readReportAtPath / kscrs_readReportByPathAndID 里
    // （KSCrashReportStoreC.m，持有 g_mutex 的 read → stitch → write-back 序列）。
    //
    // 直接读文件拿到的是**未拼接的原始 JSON** —— 实测踩过：
    //   报告里 process 段和 system 段是空的 {}，
    //   看不到进程名、PID、系统版本、机型。
    //
    // 用 reportForID: 走 KSCrash 自己的读路径，才能拿到完整报告。
    int64_t rid = KTReportIDFromPath(path);
    if (rid > 0 && _installed) {
        KSCrashReportDictionary *rep =
            [[KSCrash sharedInstance].reportStore reportForID:(KSCrashReportID)rid];
        if (rep && rep.value) {
            NSData *json = [NSJSONSerialization dataWithJSONObject:rep.value
                                                           options:NSJSONWritingPrettyPrinted
                                                             error:nil];
            if (json) {
                NSString *s = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
                if (s.length) return s;
            }
        }
        [[KTLog shared] warn:@"reportForID:%lld 拿不到，退回读原始文件", (long long)rid];
    }

    // 兜底：直接读文件（可能缺 sidecar 拼进来的段）
    NSString *s = [NSString stringWithContentsOfFile:path
                                            encoding:NSUTF8StringEncoding
                                               error:nil];
    return s.length ? s : @"（读取失败）";
}

// MARK: - 报告元信息

- (KTReportInfo *)infoForReportAtPath:(NSString *)path {
    KTReportInfo *info = [KTReportInfo new];
    info.path = path;

    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    info.size = [attrs fileSize];
    info.date = attrs.fileModificationDate;

    // 同样用 API 读，理由见 textForReportAtPath
    int64_t rid = KTReportIDFromPath(path);
    NSDictionary *dict = nil;

    if (rid > 0 && _installed) {
        KSCrashReportDictionary *rep =
            [[KSCrash sharedInstance].reportStore reportForID:(KSCrashReportID)rid];
        if ([rep.value isKindOfClass:NSDictionary.class]) {
            dict = rep.value;
        }
    }

    if (!dict) {
        // 兜底解析：读文件，逐行找含 crash 段的那一行
        //
        // .ips 是两段式（第 1 行元数据 + 第 2 行起报告），
        // KSCrash 的 .json 是单段完整 JSON。
        // 所以必须逐行**单独**解析，只认含 crash 的那行 ——
        // 不能「累加到能解析就 break」，否则会在元数据行就跳出。
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (data.length) {
            NSUInteger len = MIN(data.length, 256 * 1024);
            NSString *head = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, len)]
                                                   encoding:NSUTF8StringEncoding];
            for (NSString *raw in [head componentsSeparatedByString:@"\n"]) {
                NSString *line = [raw stringByTrimmingCharactersInSet:
                                  NSCharacterSet.whitespaceCharacterSet];
                if (line.length < 8 || ![line hasPrefix:@"{"]) continue;
                id obj = [NSJSONSerialization JSONObjectWithData:
                          [line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                if (![obj isKindOfClass:NSDictionary.class]) continue;
                if (![((NSDictionary *)obj)[@"crash"] isKindOfClass:NSDictionary.class]) continue;
                dict = obj;
                break;
            }
        }
    }

    if (dict) [self extract:info from:dict];
    return info;
}

- (void)extract:(KTReportInfo *)info from:(NSDictionary *)dict {
    NSDictionary *crash = dict[@"crash"];
    NSDictionary *error = crash[@"error"];
    if (![error isKindOfClass:NSDictionary.class]) return;

    NSString *type = error[@"type"];
    if ([type isKindOfClass:NSString.class]) info.typeText = type;

    id sig = error[@"signal"];
    if ([sig isKindOfClass:NSDictionary.class]) {
        NSString *n = ((NSDictionary *)sig)[@"name"];
        if ([n isKindOfClass:NSString.class]) info.signal = n;
    } else if ([sig isKindOfClass:NSString.class]) {
        info.signal = (NSString *)sig;
    }

    // termination 报告：error.type == "termination"
    // 它是**下次启动时合成的** —— 进程被 SIGKILL 时自己来不及写东西。
    // 所以没有线程栈，只有终止原因。
    //
    // 老版本 KSCrash（2.5.x 及更早）用 "memory_termination"，一并兼容。
    NSString *lt = info.typeText.lowercaseString;
    if ([lt isEqualToString:@"termination"] || [lt isEqualToString:@"memory_termination"]) {
        info.isTermination = YES;
        id reason = error[@"termination_reason"] ?: error[@"reason"];
        if ([reason isKindOfClass:NSString.class]) {
            info.reasonText = [self humanTermination:(NSString *)reason];
        } else {
            info.reasonText = @"被系统终止";
        }
    }
}

- (NSString *)humanTermination:(NSString *)raw {
    // 这些字符串来自 KSCrash 的 kstermination_reasonToString()，共 13 个。
    // 用精确查表而不是 containsString —— 后者会被
    // "memory_limit" / "memory_pressure" 这种同前缀的值串掉。
    static NSDictionary<NSString *, NSString *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"clean":           @"正常退出",
            @"crash":           @"崩溃",
            @"hang":            @"卡死（看门狗）",
            @"first_launch":    @"首次启动",
            @"low_battery":     @"电量过低",
            @"memory_limit":    @"内存超限被杀",
            @"memory_pressure": @"内存压力被杀",
            @"thermal":         @"过热被杀",
            @"cpu":             @"CPU 超限被杀",
            @"os_upgrade":      @"系统升级后",
            @"app_upgrade":     @"App 升级后",
            @"reboot":          @"设备重启",
            @"unexplained":     @"不明原因终止",
            @"none":            @"未知",
        };
    });

    NSString *hit = map[raw.lowercaseString];
    return hit ?: raw;
}

// MARK: - 状态

- (BOOL)crashedLastLaunch {
    return _installed && [KSCrash sharedInstance].crashedLastLaunch;
}

- (NSString *)previousTerminationText {
    if (!_installed) return @"未知（KSCrash 未安装）";

    switch ([KSCrash sharedInstance].previousTerminationReason) {
        case 0:  return @"正常退出";
        case 1:  return @"正常退出";
        case 2:  return @"崩溃";
        case 3:  return @"卡死（看门狗）";
        case 4:  return @"首次启动";
        case 5:  return @"系统升级后";
        case 6:  return @"App 升级后";
        case 7:  return @"设备重启";
        case 8:  return @"电量过低";
        case 9:  return @"内存超限被杀";
        case 10: return @"内存压力被杀";
        case 11: return @"过热被杀";
        case 12: return @"CPU 超限被杀";
        case 13: return @"不明原因";
        default: return [NSString stringWithFormat:@"未知(%ld)",
                         (long)[KSCrash sharedInstance].previousTerminationReason];
    }
}

- (void)deleteAllReports {
    [[KSCrash sharedInstance].reportStore deleteAllReports];
    for (NSString *p in [self reportPaths]) {
        [[NSFileManager defaultManager] removeItemAtPath:p error:nil];
    }
    [[KTLog shared] warn:@"已清空所有崩溃报告"];
}

@end

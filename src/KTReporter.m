#import "KTReporter.h"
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
    // 和 tweak.log 放同一层，方便一起导出
    NSString *dir = [[KTLog storageDir] stringByAppendingPathComponent:@"reports"];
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
    // **第五个 Termination 必须要** —— 它负责「进程被系统杀掉」这一类：
    //   内存超限 (jetsam) / 内存压力 / 过热 / CPU 超限 / 电量过低 / 不明原因
    //
    // 这类终止**进程自己感知不到**（SIGKILL 拦不住），KSCrash 的做法是：
    //   运行中把状态写进 run context
    //   → 下次启动时 notifyPostSystemEnable 读上一次的 context
    //   → 判定是哪种 termination → 补写一份**合成报告**
    //     （error.type = termination，signal 标成合成的 SIGKILL）
    //
    // 不开它的话，内存被杀就只在 previousTerminationReason 里留个原因，
    // **一份 .ips 都不会有**。实测踩过：
    //   用 60 张 4K 图把 App 撑爆，重开后只有 tweak.log 写了「内存压力被杀」，
    //   报告列表是空的。
    //
    // 不开 Resource（1<<12）—— 那个是周期采样内存/CPU/热量的快照，
    // 注入到别人 App 里没必要。Termination 只在启动时判一次，开销可忽略。
    cfg.monitors = KSCrashMonitorTypeSignal
                 | KSCrashMonitorTypeMachException
                 | KSCrashMonitorTypeCPPException
                 | KSCrashMonitorTypeNSException
                 | KSCrashMonitorTypeTermination;

    // 报告里带上宿主 App 的身份，一份目录里混着多个 App 的崩溃时能区分
    NSString *hostName = [NSBundle mainBundle].infoDictionary[@"CFBundleName"] ?: @"?";
    NSString *hostVer  = [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"?";
    NSString *hostBid  = [NSBundle mainBundle].bundleIdentifier ?: @"?";
    cfg.userInfoJSON = @{
        @"kscrash_tweak_host_name": hostName,
        @"kscrash_tweak_host_version": hostVer,
        @"kscrash_tweak_host_bundle": hostBid,
    };

    cfg.installPath = [self reportDir];

    // 保留最近 30 份，超了按策略清理
    cfg.reportStoreConfiguration.maxReportCount = 30;

    // 崩溃前的 NSLog 也塞进报告
    cfg.addConsoleLogToReport = YES;

    // Swift async 栈（宿主是 Swift App 时有用）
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

    NSMutableArray *ips = [NSMutableArray array];
    for (NSString *n in names) {
        if ([n.pathExtension.lowercaseString isEqualToString:@"ips"]) {
            [ips addObject:[dir stringByAppendingPathComponent:n]];
        }
    }

    // 按修改时间倒序，新的在前
    [ips sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSDate *da = [fm attributesOfItemAtPath:a error:nil].fileModificationDate ?: [NSDate distantPast];
        NSDate *db = [fm attributesOfItemAtPath:b error:nil].fileModificationDate ?: [NSDate distantPast];
        return [db compare:da];
    }];
    return ips;
}

- (NSString *)textForReportAtPath:(NSString *)path {
    // .ips 第一行是 JSON 元数据，后面是正文。
    // 原样给出 —— Apple 和 Xcode 都能解析，自己改格式反而丢信息。
    NSString *s = [NSString stringWithContentsOfFile:path
                                            encoding:NSUTF8StringEncoding
                                               error:nil];
    return s ?: @"（读取失败）";
}

// MARK: - 报告元信息

- (KTReportInfo *)infoForReportAtPath:(NSString *)path {
    KTReportInfo *info = [KTReportInfo new];
    info.path = path;

    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    info.size = [attrs fileSize];
    info.date = attrs.fileModificationDate;

    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return info;

    // .ips 的格式是**两段 JSON**：
    //   第 1 行 = 元数据（Apple 规范，含 bug_type / app_name / timestamp）
    //   第 2 行起 = 真正的报告（含 crash / threads / system）
    //
    // 所以必须**逐行单独解析**，挑出含 "crash" 的那一行。
    //
    // ⚠️ 踩过的错：之前是「逐行累加到能解析为止，第一次成功就 break」——
    // 第一行元数据本身就是合法 JSON，于是第一轮就 break 了，
    // 拿到的是元数据字典，里面没有 crash 段，typeText 永远是空。
    // 表现：报告列表所有条目的类型都显示 "?"。
    //
    // 只读前 256 KB —— 报告头部足够，超大报告（几 MB 的线程栈）不用全读。
    NSUInteger len = MIN(data.length, 256 * 1024);
    NSString *head = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, len)]
                                           encoding:NSUTF8StringEncoding];
    if (!head) return info;

    for (NSString *raw in [head componentsSeparatedByString:@"\n"]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:
                          NSCharacterSet.whitespaceCharacterSet];
        // 快速跳过：报告正文一定是 JSON 对象
        if (line.length < 8) continue;
        if (![line hasPrefix:@"{"]) continue;

        NSData *d = [line dataUsingEncoding:NSUTF8StringEncoding];
        id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if (![obj isKindOfClass:NSDictionary.class]) continue;

        // 只认带 crash 段的那一行
        NSDictionary *dict = (NSDictionary *)obj;
        if (![dict[@"crash"] isKindOfClass:NSDictionary.class]) continue;

        [self extract:info from:dict];
        break;
    }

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
    // 老版本 KSCrash（2.5.x 及更早）用的是 "memory_termination"，
    // 现在保留读取兼容，否则看历史报告会显示不出来。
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
    // 这些字符串来自 KSCrash 的 kstermination_reasonToString()，
    // 一共 13 个，直接精确匹配比 containsString 可靠 ——
    // containsString 会被 "memory_limit" / "memory_pressure" 这类前缀相同的值串掉。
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

    // 用 rawValue 判断，不用 case 名 ——
    // C 头里是 KSTerminationReasonCPU，Swift 自动改名不一定产出 .cpu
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
    // 顺便清掉目录里可能残留的 .ips（KSCrash 只管自己的 store）
    for (NSString *p in [self reportPaths]) {
        [[NSFileManager defaultManager] removeItemAtPath:p error:nil];
    }
    [[KTLog shared] warn:@"已清空所有崩溃报告"];
}

@end

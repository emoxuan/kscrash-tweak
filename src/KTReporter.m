#import "KTReporter.h"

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

    // 只要这四类。不开 CPU / 磁盘 / 启动时间那些周期采样的监控 ——
    // 注入到别人的 App 里，要尽量减少副作用。
    cfg.monitors = KSCrashMonitorTypeSignal
                 | KSCrashMonitorTypeMachException
                 | KSCrashMonitorTypeCPPException
                 | KSCrashMonitorTypeNSException;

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

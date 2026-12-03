#import <Foundation/Foundation.h>
#import "KTLog.h"

/// KSCrash 的安装与报告读取
///
/// 为什么用 KSCrash 而不是自己写信号处理器：
/// 自己写要凑齐 sigaltstack + SA_ONSTACK + SA_SIGINFO + 栈回溯 +
/// 信号安全格式化 + 信号安全锁，缺一项崩溃时就二次崩溃，什么也留不下。
/// KSCrash 全做了，而且能给出完整线程栈和故障地址。
///
/// 详见 skill 的 references/crash-capture-vs-kscrash.md
@interface KTReporter : NSObject

+ (instancetype)shared;

/// 安装。重复调用安全（内部只装一次）
- (void)installIfNeeded;

/// 是否装上了
@property (nonatomic, readonly) BOOL installed;
@property (nonatomic, readonly) NSString *installError;

/// 报告目录（KSCrash 把 .ips 写这里）
- (NSString *)reportDir;

/// 列出报告文件路径，新的在前
- (NSArray<NSString *> *)reportPaths;

/// 读一份报告的可读文本
- (NSString *)textForReportAtPath:(NSString *)path;

/// 上次运行是不是崩了
- (BOOL)crashedLastLaunch;

/// 上次被系统终止的原因（人话）
- (NSString *)previousTerminationText;

/// 删所有报告
- (void)deleteAllReports;

@end

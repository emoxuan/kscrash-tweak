#import <Foundation/Foundation.h>
#import "KTLog.h"

/// 一份崩溃报告的元信息
///
/// 为什么要单独解析：
///   列表上要显示「什么类型崩的」。KSCrash 的 .ips 第一行是元数据 JSON、
///   后面是正文 JSON，直接在列表里对每个文件跑两次 JSONSerialization 太浪费。
///   这里只读前 64 KB，并只取需要的几个字段。
@interface KTReportInfo : NSObject

@property (nonatomic, copy) NSString *path;
@property (nonatomic, assign) unsigned long long size;
@property (nonatomic, strong) NSDate *date;

/// crash.error.type，比如 EXC_BAD_ACCESS / EXC_CRASH / termination
@property (nonatomic, copy) NSString *typeText;

/// 信号名，比如 SIGSEGV / SIGKILL
@property (nonatomic, copy) NSString *signal;

/// 是不是「系统终止」类报告（内存被杀等）
///
/// 这类报告是**下次启动时补写的**，没有线程栈 —— 列表上要标出来，
/// 否则用户会以为报告坏了。
@property (nonatomic, assign) BOOL isTermination;

/// 终止原因（人话），仅 isTermination 时有值
@property (nonatomic, copy) NSString *reasonText;

/// 列表副标题用的单行摘要
@property (nonatomic, readonly) NSString *summaryText;

@end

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

/// 解析一份报告的元信息
- (KTReportInfo *)infoForReportAtPath:(NSString *)path;

/// 读一份报告的可读文本
- (NSString *)textForReportAtPath:(NSString *)path;

/// 上次运行是不是崩了
- (BOOL)crashedLastLaunch;

/// 上次被系统终止的原因（人话）
- (NSString *)previousTerminationText;

/// 删所有报告
- (void)deleteAllReports;

@end

#import <Foundation/Foundation.h>

/// 内存心跳记录
///
/// 为什么需要它：
///   被 jetsam 杀掉时，KSCrash 只能给出「上次是怎么死的」（termination_reason），
///   报告里**没有当时的实际内存数据** —— 因为进程被 SIGKILL 时什么都来不及写，
///   那份报告是下次启动补的。
///
///   所以想让报告有用，必须**在活着的时候**把内存曲线记下来。
///
/// 记什么：
///   - phys_footprint    进程实际占用（jetsam 就是按这个判的，不是 resident）
///   - available         系统还给这个进程多少余量（os_proc_available_memory）
///
/// 什么时候记：
///   每 2 秒一次，只在前台记。后台被回收不关分页的事，记了也是噪音。
///
/// 落盘：
///   <storage>/memory.csv，最多 3000 行，满了砍掉前半。
///   每次启动如果是「内存相关终止」，把当前文件另存为 memory-before-<run>.csv，
///   这样下次进来还能看到那次崩溃前的曲线。
@interface KTMemory : NSObject

+ (instancetype)shared;

/// 开始计时（前台时调）
- (void)start;

/// 停（进后台时调）
- (void)stop;

/// 当前占用，MB。拿不到返回 -1
+ (double)currentFootprintMB;

/// 系统还剩多少可用内存，MB。拿不到返回 -1
+ (double)availableMB;

/// 记录文件路径
- (NSString *)csvPath;

/// 上次内存相关终止前保存的快照（可能为 nil）
- (NSString *)preservedPathForLastCrash;

/// 本次运行的最近 N 行，给 UI 看实时曲线用
- (NSString *)recentLines:(NSInteger)count;

/// **上次崩溃前那次运行**的曲线，给 termination 报告用
///
/// 为什么不能用 recentLines：
///   recentLines 优先读内存缓冲，那是**本次启动**的采样。
///   而 termination 报告要看的是上次死之前的数据。
///   这个方法读 memory-before-*.csv。
- (NSString *)linesBeforeLastCrash:(NSInteger)count;

/// 保存本轮快照（下次启动前若被内存杀掉，这份数据还在）
- (void)preserveForCurrentRun;

@end

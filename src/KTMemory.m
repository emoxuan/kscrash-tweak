#import "KTMemory.h"
#import "KTLog.h"

#import <mach/mach.h>
#import <os/proc.h>
#import <sys/sysctl.h>
#import <UIKit/UIKit.h>

@implementation KTMemory {
    dispatch_source_t _timer;
    NSMutableArray<NSString *> *_buf;
    NSLock *_lock;
    BOOL _preserved;
    double _t0;
}

+ (instancetype)shared {
    static KTMemory *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [KTMemory new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _buf = [NSMutableArray array];
        _lock = [NSLock new];
        _t0 = [NSDate date].timeIntervalSince1970;
    }
    return self;
}

// MARK: - 取数

+ (double)currentFootprintMB {
    // ⚠️ 必须用 phys_footprint，不能用 resident_size
    //
    // jetsam 是按 phys_footprint 判的（含压缩后的脏页、I/O 缓冲等）。
    // 用 resident_size 会明显偏低 —— 实测一个把 4K 图解码进内存的 App，
    // resident 显示 900 MB 而 phys_footprint 已经 1650 MB，差 83%，早超限了。
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO,
                                 (task_info_t)&info, &count);
    if (kr != KERN_SUCCESS) return -1;
    return (double)info.phys_footprint / 1024.0 / 1024.0;
}

+ (double)availableMB {
    // os_proc_available_memory：iOS 13+，返回本进程还能用多少。
    // 这是系统直接告诉你「还能涨多少」，比自己算准。
    if (@available(iOS 13.0, *)) {
        size_t avail = os_proc_available_memory();
        if (avail > 0) return (double)avail / 1024.0 / 1024.0;
    }
    return -1;
}

// MARK: - 路径

- (NSString *)csvPath {
    return [[KTLog storageDir] stringByAppendingPathComponent:@"memory.csv"];
}

- (NSString *)preservedPathForLastCrash {
    NSString *dir = [KTLog storageDir];
    NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    NSString *best = nil;
    NSDate *bestDate = nil;
    for (NSString *n in names) {
        if (![n hasPrefix:@"memory-before-"] || ![n hasSuffix:@".csv"]) continue;
        NSString *p = [dir stringByAppendingPathComponent:n];
        NSDate *d = [[NSFileManager defaultManager] attributesOfItemAtPath:p
                                                                    error:nil].fileModificationDate;
        if (!bestDate || [d compare:bestDate] == NSOrderedDescending) {
            bestDate = d;
            best = p;
        }
    }
    return best;
}

// MARK: - 计时

- (void)start {
    if (_timer) return;

    // 2 秒一次。太密本身增加开销和功耗；太疏会漏掉尖峰。
    // 内存被打爆通常有几秒的过程，2 秒能抓住趋势。
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                    dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(_timer,
                              dispatch_time(DISPATCH_TIME_NOW, 0),
                              2ull * NSEC_PER_SEC,
                              1ull * NSEC_PER_SEC);

    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{
        [weakSelf sample];
    });
    dispatch_resume(_timer);

    [[KTLog shared] log:@"内存心跳已启动（2s，逐条追加落盘）"];
}

- (void)stop {
    if (!_timer) return;
    dispatch_source_cancel(_timer);
    _timer = nil;
    [[KTLog shared] log:@"内存心跳已停止"];
}

- (void)sample {
    double fp = [KTMemory currentFootprintMB];
    double av = [KTMemory availableMB];
    if (fp < 0) return;

    double rel = [NSDate date].timeIntervalSince1970 - _t0;
    NSString *line = [NSString stringWithFormat:@"%.0f,%.1f,%.1f", rel, fp, av];

    [_lock lock];
    [_buf addObject:line];
    if (_buf.count > 3000) {
        [_buf removeObjectsInRange:NSMakeRange(0, 500)];
    }
    [_lock unlock];

    // ⚠️ 每条都立刻追加落盘，不是攒够 10 条再全量重写
    //
    // 踩过：原来是每 10 个点（约 20s）把整个缓冲重写一遍。
    // 问题是 —— App 被 jetsam 杀掉时，**最近 20 秒的采样全丢**。
    // 而那恰恰是最关键的（内存暴涨就是最后几十秒）。
    //
    // 实测：用户跑 60 张 4K 崩了，报告里只有刚开始的几行，
    // 因为 crash 发生在两次 flush 之间。
    //
    // 现在改成 append（一行 30 字节，开销可忽略，2 秒一次毫无压力）。
    NSData *d = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    NSString *path = [self csvPath];
    NSFileManager *fm = [NSFileManager defaultManager];

    if (![fm fileExistsAtPath:path]) {
        NSString *header = @"sec,footprint_mb,available_mb\n";
        [header writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }

    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
    if (h) {
        @try {
            [h seekToEndOfFile];
            [h writeData:d];
            // fsync：不加的话进程被 SIGKILL 时页缓存里的内容全丢
            fsync(h.fileDescriptor);
        } @catch (NSException *e) {
            // 写内存日志失败不能影响宿主 App
        } @finally {
            [h closeFile];
        }
    }
}

// MARK: - 读取

- (NSString *)recentLines:(NSInteger)count {
    [_lock lock];
    NSArray *all = [_buf copy];
    [_lock unlock];

    if (all.count == 0) {
        NSString *disk = [NSString stringWithContentsOfFile:[self csvPath]
                                                  encoding:NSUTF8StringEncoding
                                                     error:nil];
        if (disk.length == 0) return @"（没有内存记录）";
        all = [disk componentsSeparatedByString:@"\n"];
    }

    NSInteger n = MIN((NSInteger)count, (NSInteger)all.count);
    NSArray *tail = [all subarrayWithRange:NSMakeRange(all.count - n, n)];
    return [tail componentsJoinedByString:@"\n"];
}

- (NSString *)linesBeforeLastCrash:(NSInteger)count {
    // ⚠️ 关键：termination 报告要读**崩溃前那次运行**的曲线，
    // 不是本次运行的。
    //
    // 踩过：详情页调 recentLines:，它优先用内存里的 _buf ——
    // 那是**本次启动**的采样。于是用户看到的是刚启动的空进程
    // （footprint 只有 3~16 MB），完全不是崩溃前那个 2 GB 的进程。
    //
    // 崩溃前的数据在 memory-before-*.csv（启动时另存的）。
    NSString *preserved = [self preservedPathForLastCrash];
    NSString *path = preserved ?: [self csvPath];

    NSString *disk = [NSString stringWithContentsOfFile:path
                                              encoding:NSUTF8StringEncoding
                                                 error:nil];
    if (disk.length == 0) {
        return [NSString stringWithFormat:@"（读不到 %@）",
                path.lastPathComponent ?: @"memory.csv"];
    }

    // 去掉表头
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *l in [disk componentsSeparatedByString:@"\n"]) {
        NSString *t = [l stringByTrimmingCharactersInSet:
                       NSCharacterSet.whitespaceCharacterSet];
        if (t.length == 0) continue;
        if ([t hasPrefix:@"sec,"]) continue;
        [rows addObject:t];
    }

    if (rows.count == 0) return @"（文件里没有采样点）";

    NSInteger n = MIN((NSInteger)count, (NSInteger)rows.count);
    NSArray *tail = [rows subarrayWithRange:NSMakeRange(rows.count - n, n)];

    NSString *head = [NSString stringWithFormat:
                      @"来源：%@（共 %lu 个采样点，显示最后 %ld 个）\n",
                      path.lastPathComponent, (unsigned long)rows.count, (long)n];

    return [head stringByAppendingString:[tail componentsJoinedByString:@"\n"]];
}

// MARK: - 快照

- (void)preserveForCurrentRun {
    if (_preserved) return;
    _preserved = YES;

    NSString *src = [self csvPath];
    if (![[NSFileManager defaultManager] fileExistsAtPath:src]) {
        [[KTLog shared] warn:@"没有 memory.csv，跳过快照"];
        return;
    }

    NSString *stamp = [NSString stringWithFormat:@"%.0f", [NSDate date].timeIntervalSince1970];
    NSString *dst = [[KTLog storageDir]
                     stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"memory-before-%@.csv", stamp]];

    [[NSFileManager defaultManager] copyItemAtPath:src toPath:dst error:nil];
    [[KTLog shared] warn:@"已保存崩溃前内存快照 %@", dst.lastPathComponent];

    // 立刻把 memory.csv 清掉，让本次运行从干净的 0 开始。
    // 不清的话，新数据会接在旧数据后面 —— 而相对秒都从 0 起，
    // 曲线会变成「0,2,4...0,2,4...」两段，看不出哪段是哪次。
    [[NSFileManager defaultManager] removeItemAtPath:src error:nil];
}

@end

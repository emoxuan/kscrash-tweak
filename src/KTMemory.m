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
    }
    return self;
}

// MARK: - 取数

+ (double)currentFootprintMB {
    // ⚠️ 必须用 phys_footprint，不能用 resident_size
    //
    // jetsam 是按 phys_footprint 判的（含压缩后的脏页、I/O 缓冲等）。
    // 用 resident_size 会明显偏低 —— 实测一个把 4K 图解码进内存的 App，
    // resident 显示 900 MB 而 phys_footprint 已经 1.6 GB，早超限了。
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO,
                                 (task_info_t)&info, &count);
    if (kr != KERN_SUCCESS) return -1;
    return (double)info.phys_footprint / 1024.0 / 1024.0;
}

+ (double)availableMB {
    // os_proc_available_memory：iOS 13+，返回本进程还能用多少
    // 这是系统告诉你的「还能涨多少」，比算（总内存 - 已用）准
    if (@available(iOS 13.0, *)) {
        size_t avail = os_proc_available_memory();
        if (avail > 0) return (double)avail / 1024.0 / 1024.0;
    }
    return -1;
}

+ (double)totalMB {
    return (double)[NSProcessInfo processInfo].physicalMemory / 1024.0 / 1024.0;
}

// MARK: - 落盘

- (NSString *)csvPath {
    return [[KTLog storageDir] stringByAppendingPathComponent:@"memory.csv"];
}

- (NSString *)preservedPathForLastCrash {
    // 找最新的 memory-before-*.csv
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

    // 2 秒一次。太密本身会增加开销和功耗；太疏会漏掉尖峰。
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

    [[KTLog shared] log:@"内存心跳已启动（2s）"];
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

    // 一行：相对秒数,footprint_mb,available_mb
    // 用相对时间而不是绝对时间 —— 崩溃那一刻的绝对时间不重要，
    // 重要的是「涨到多少崩的」，相对刻度更直观。
    static double t0 = 0;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ t0 = [NSDate date].timeIntervalSince1970; });
    double rel = [NSDate date].timeIntervalSince1970 - t0;

    NSString *line = [NSString stringWithFormat:@"%.0f,%.1f,%.1f", rel, fp, av];

    [_lock lock];
    [_buf addObject:line];
    // 3000 行 × 2s ≈ 100 分钟，够看
    if (_buf.count > 3000) {
        [_buf removeObjectsInRange:NSMakeRange(0, 500)];
    }
    // 每 10 个点刷一次盘（约 20s），减少 IO
    BOOL shouldFlush = (_buf.count % 10 == 0);
    NSArray *snapshot = shouldFlush ? [_buf copy] : nil;
    [_lock unlock];

    if (shouldFlush && snapshot) {
        NSMutableString *out = [NSMutableString stringWithString:@"sec,footprint_mb,available_mb\n"];
        [out appendString:[snapshot componentsJoinedByString:@"\n"]];
        [out appendString:@"\n"];
        [out writeToFile:[self csvPath] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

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

- (void)preserveForCurrentRun {
    if (_preserved) return;
    _preserved = YES;

    NSString *src = [self csvPath];
    if (![[NSFileManager defaultManager] fileExistsAtPath:src]) return;

    // 另存一份，标记是哪次启动的
    NSString *stamp = [NSString stringWithFormat:@"%.0f", [NSDate date].timeIntervalSince1970];
    NSString *dst = [[KTLog storageDir]
                     stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"memory-before-%@.csv", stamp]];

    [[NSFileManager defaultManager] copyItemAtPath:src toPath:dst error:nil];
    [[KTLog shared] warn:@"已保存内存快照 %@", dst.lastPathComponent];
}

@end

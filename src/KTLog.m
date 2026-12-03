#import "KTLog.h"
#import <stdarg.h>

@implementation KTLog {
    NSMutableArray<NSString *> *_ring;
    NSLock *_lock;
}

+ (instancetype)shared {
    static KTLog *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [KTLog new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _ring = [NSMutableArray array];
        _lock = [NSLock new];
    }
    return self;
}

+ (NSString *)storageDir {
    // 优先共享目录：所有注入目标都写同一处，一个入口能看全部
    //
    // /var/mobile/Documents 要 no-sandbox 才能写。
    // TrollStore 装的 App 有这个权限；App Store 装的没有，
    // 会自动退回宿主沙盒（虽然分散，但至少能用）。
    static NSString *cached;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *shared = @"/var/mobile/Documents/KSCrashTweak";
        NSFileManager *fm = [NSFileManager defaultManager];
        NSError *err = nil;

        if (![fm fileExistsAtPath:shared]) {
            [fm createDirectoryAtPath:shared
          withIntermediateDirectories:YES
                           attributes:nil
                                error:&err];
        }

        // 探一下真能不能写（能建目录不代表能写文件）
        NSString *probe = [shared stringByAppendingPathComponent:@".probe"];
        BOOL ok = [[NSData data] writeToFile:probe atomically:YES];
        if (ok) {
            [fm removeItemAtPath:probe error:nil];
            cached = shared;
            return;
        }

        // 退回宿主沙盒
        NSString *docs = NSSearchPathForDirectoriesInDomains(
            NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *fallback = [docs stringByAppendingPathComponent:@"KSCrashTweak"];
        if (![fm fileExistsAtPath:fallback]) {
            [fm createDirectoryAtPath:fallback
          withIntermediateDirectories:YES
                           attributes:nil
                                error:nil];
        }
        cached = fallback;
    });
    return cached;
}

- (NSString *)logFilePath {
    return [[KTLog storageDir] stringByAppendingPathComponent:@"tweak.log"];
}

- (void)write:(NSString *)level fmt:(NSString *)fmt args:(va_list)args {
    NSString *body = [[NSString alloc] initWithFormat:fmt arguments:args];

    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"MM-dd HH:mm:ss.SSS";
    NSString *line = [NSString stringWithFormat:@"%@ %-3s %@",
                      [f stringFromDate:[NSDate date]],
                      level.UTF8String, body];

    [_lock lock];

    [_ring addObject:line];
    if (_ring.count > 2000) {
        [_ring removeObjectsInRange:NSMakeRange(0, _ring.count - 2000)];
    }

    // 立刻落盘。崩溃时内存里的缓冲会丢，
    // 而「崩溃前最后几行」恰恰最需要。
    NSData *d = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    NSString *path = [self logFilePath];

    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) {
        [d writeToFile:path atomically:YES];
    } else {
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
        if (h) {
            @try {
                [h seekToEndOfFile];
                [h writeData:d];
                // fsync：不加的话进程被 SIGSEGV 杀掉时页缓存里的内容全丢
                fsync(h.fileDescriptor);
            } @catch (NSException *e) {
                // 写日志失败不能影响宿主 App
            } @finally {
                [h closeFile];
            }
        }
    }

    [_lock unlock];
}

- (void)log:(NSString *)fmt, ... {
    va_list a; va_start(a, fmt);
    [self write:@"INF" fmt:fmt args:a];
    va_end(a);
}

- (void)warn:(NSString *)fmt, ... {
    va_list a; va_start(a, fmt);
    [self write:@"WRN" fmt:fmt args:a];
    va_end(a);
}

- (void)error:(NSString *)fmt, ... {
    va_list a; va_start(a, fmt);
    [self write:@"ERR" fmt:fmt args:a];
    va_end(a);
}

- (NSString *)allText {
    [_lock lock];
    NSArray *snapshot = [_ring copy];
    [_lock unlock];

    NSMutableString *out = [NSMutableString string];
    NSString *file = [NSString stringWithContentsOfFile:[self logFilePath]
                                              encoding:NSUTF8StringEncoding
                                                 error:nil];
    if (file.length) [out appendString:file];

    if (snapshot.count) {
        [out appendString:@"\n----- 内存中尚未写入的 -----\n"];
        [out appendString:[snapshot componentsJoinedByString:@"\n"]];
        [out appendString:@"\n"];
    }
    return out;
}

- (void)clear {
    [_lock lock];
    [_ring removeAllObjects];
    [_lock unlock];
    [[NSFileManager defaultManager] removeItemAtPath:[self logFilePath] error:nil];
}

@end

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

/// 插件的统一日志（和崩溃报告分开）
///
/// 为什么单独一份：
///   崩溃报告是 KSCrash 写的（.ips 格式，给分析用）
///   这份是插件自己的运行线索（.log 格式，给排查插件本身用）
/// 两者混在一起，插件自身出问题时反而看不清。
///
/// 落盘位置：和崩溃报告同一个共享目录，方便一起导出。
@interface KTLog : NSObject

+ (instancetype)shared;

/// 共享目录。优先 /var/mobile/Documents/KSCrashTweak
/// 拿不到就退回宿主 App 自己的 Documents
+ (NSString *)storageDir;

/// 写一条
- (void)log:(NSString *)fmt, ... NS_FORMAT_FUNCTION(1, 2);
- (void)warn:(NSString *)fmt, ... NS_FORMAT_FUNCTION(1, 2);
- (void)error:(NSString *)fmt, ... NS_FORMAT_FUNCTION(1, 2);

/// 全部日志文本（文件 + 内存合并）
- (NSString *)allText;

/// 清空
- (void)clear;

@end

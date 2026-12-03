#import <UIKit/UIKit.h>

/// 崩溃报告列表
///
/// 两个分区：
///   1. 崩溃报告（KSCrash 写的 .ips）
///   2. 插件日志（tweak.log）
///
/// 都支持导出 —— 用户要能把文件发给别人分析。
@interface KTCrashListVC : UITableViewController
@end

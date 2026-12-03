#import <UIKit/UIKit.h>

/// 崩溃报告列表
///
/// 两个分区：
///   1. 崩溃报告（KSCrash 写的 .ips）
///   2. 插件日志（tweak.log）
///
/// 都支持导出 —— 用户要能把文件发给别人分析。
@interface KTCrashListVC : UITableViewController

/// 关闭时回调（无论点「完成」还是下滑关闭）
///
/// 悬浮球那边靠这个把悬浮窗恢复显示 ——
/// 列表呈现时要把悬浮窗藏起来，否则球会浮在模态视图上面。
@property (nonatomic, copy) void (^onClose)(void);

@end

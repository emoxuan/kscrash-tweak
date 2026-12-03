#import <UIKit/UIKit.h>

/// 报告详情：单个 .ips 的完整内容
@interface KTCrashDetailVC : UIViewController

- (instancetype)initWithTitle:(NSString *)title
                         text:(NSString *)text
                     filename:(NSString *)filename;

@end

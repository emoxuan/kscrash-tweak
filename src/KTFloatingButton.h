#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

/// 悬浮球：插件唯一入口
///
/// 为什么用悬浮球而不是导航栏按钮：
///   注入到别人的 App 里，导航栏结构千差万别，
///   有的 App 没有导航栏，有的是自定义的，
///   硬塞按钮很容易失效或破坏原布局。
///   悬浮球独立于宿主 UI 层级，任何 App 都能用。
///
/// 位置：右侧靠下。不遮挡常见的主操作区（左上返回、右上完成、
/// 底部 Tab）。
@interface KTFloatingButton : NSObject

+ (instancetype)shared;

/// 装上悬浮球。宿主 App 的 window 就绪后才调
- (void)installOnWindow:(UIWindow *)window;

/// 已装过就跳过
@property (nonatomic, readonly) BOOL installed;

@end

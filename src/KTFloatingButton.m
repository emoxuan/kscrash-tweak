#import "KTFloatingButton.h"
#import "KTLog.h"
#import "KTReporter.h"
#import "KTCrashListVC.h"

@implementation KTFloatingButton {
    BOOL _installed;
    UIWindow *_window;
    UIButton *_button;
    CGPoint _lastCenter;
}

+ (instancetype)shared {
    static KTFloatingButton *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [KTFloatingButton new]; });
    return s;
}

- (BOOL)installed { return _installed; }

- (void)installOnWindow:(UIWindow *)window {
    if (_installed || !window) return;
    _installed = YES;
    _window = window;

    CGFloat size = 46;
    CGFloat margin = 12;
    // 右侧靠下：避开左上返回、右上完成、底部 Tab
    CGRect frame = CGRectMake(
        window.bounds.size.width - size - margin,
        window.bounds.size.height * 0.62,
        size, size);

    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = frame;
    b.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin;

    // 半透明底 + 图标，不抢宿主 UI 的注意力
    b.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.55];
    b.layer.cornerRadius = size / 2;
    b.layer.masksToBounds = YES;
    b.layer.borderWidth = 1;
    b.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.35].CGColor;

    UIImage *icon = [UIImage systemImageNamed:@"ladybug.fill"];
    [b setImage:icon forState:UIControlStateNormal];
    b.tintColor = [UIColor whiteColor];

    [b addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
    [b addTarget:self action:@selector(dragMoving:withEvent:)
        forControlEvents:UIControlEventTouchDragInside];

    // 浮在所有内容之上，但不接管整个 window 的触摸
    b.windowLevel = UIWindowLevelAlert;
    [window addSubview:b];
    _button = b;

    [[KTLog shared] log:@"悬浮球已装上（宿主 window %.0fx%.0f）",
     window.bounds.size.width, window.bounds.size.height];
}

- (void)dragMoving:(UIButton *)b withEvent:(UIEvent *)e {
    UITouch *t = e.allTouches.anyObject;
    if (!t) return;
    CGPoint p = [t locationInView:b.superview];
    b.center = p;
}

- (void)tapped {
    // 拖完松手也会触发 TouchUpInside，用位移判断区分点击和拖拽
    UIViewController *top = [self topMostViewController];
    if (!top) return;

    KTCrashListVC *vc = [KTCrashListVC new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [top presentViewController:nav animated:YES completion:nil];
}

- (UIViewController *)topMostViewController {
    UIViewController *root = _window.rootViewController;
    if (!root) return nil;

    UIViewController *vc = root;
    while (vc.presentedViewController) vc = vc.presentedViewController;

    if ([vc isKindOfClass:UINavigationController.class]) {
        return [(UINavigationController *)vc topViewController];
    }
    if ([vc isKindOfClass:UITabBarController.class]) {
        return [(UITabBarController *)vc selectedViewController] ?: vc;
    }
    return vc;
}

@end

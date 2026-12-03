#import "KTFloatingButton.h"
#import "KTLog.h"
#import "KTReporter.h"
#import "KTCrashListVC.h"

/// 悬浮球所在的高层窗口
///
/// 为什么不用 window.addSubview：
///   加到宿主 window 上会被宿主的 view 层级影响（有的 App 会重排 subview），
///   也不能保证在最上层。用一个独立的 UIWindow 最稳。
///
/// 关键：这个 window 设 hidden = NO 但 userInteractionEnabled 只在自己身上，
/// 且 windowLevel 高于宿主，所以球永远可见、可点，且不挡宿主其他控件。
@interface KTFloatingWindow : UIWindow
@end

@implementation KTFloatingWindow
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    // 只有球本身接收触摸，其余区域透传给宿主 App
    //
    // 注意：球挂在 rootViewController.view 上，不是 window 的直接 subview，
    // 所以要递归找。直接遍历 self.subviews 会漏掉它 —— 表现为球点不动。
    UIView *hit = [self hitTestSubview:self.rootViewController.view
                                point:[self convertPoint:point
                                                   toView:self.rootViewController.view]];

    // 命中按钮（或按钮的子视图）才接管；命中空白区就透传
    return hit != nil && hit != self.rootViewController.view;
}

- (UIView *)hitTestSubview:(UIView *)root point:(CGPoint)point {
    if (!root || root.hidden || !root.userInteractionEnabled) return nil;
    for (UIView *sub in [root.subviews reverseObjectEnumerator]) {
        if (!sub.userInteractionEnabled || sub.hidden || sub.alpha < 0.01) continue;
        CGPoint p = [root convertPoint:point toView:sub];
        if (CGRectContainsPoint(sub.bounds, p)) {
            return sub;
        }
    }
    return nil;
}
@end

@implementation KTFloatingButton {
    BOOL _installed;
    KTFloatingWindow *_win;
    UIButton *_button;
    UIPanGestureRecognizer *_pan;
}

+ (instancetype)shared {
    static KTFloatingButton *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [KTFloatingButton new]; });
    return s;
}

- (BOOL)installed { return _installed; }

- (void)installOnWindow:(UIWindow *)hostWindow {
    if (_installed || !hostWindow) return;
    _installed = YES;

    UIWindowScene *scene = hostWindow.windowScene;
    if (!scene) {
        // 老系统或特殊宿主：没有 scene 就退回加 subview
        [self installAsSubviewOfWindow:hostWindow];
        return;
    }

    CGFloat size = 46;
    CGFloat margin = 12;

    KTFloatingWindow *w = [[KTFloatingWindow alloc] initWithWindowScene:scene];
    w.frame = hostWindow.bounds;
    w.windowLevel = UIWindowLevelAlert + 1;
    w.backgroundColor = UIColor.clearColor;
    w.rootViewController = [UIViewController new];
    w.rootViewController.view.backgroundColor = UIColor.clearColor;

    CGRect frame = CGRectMake(
        w.bounds.size.width - size - margin,
        w.bounds.size.height * 0.62,
        size, size);

    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = frame;
    b.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin;

    b.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.55];
    b.layer.cornerRadius = size / 2;
    b.layer.masksToBounds = YES;
    b.layer.borderWidth = 1;
    b.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.35].CGColor;

    [b setImage:[UIImage systemImageNamed:@"ladybug.fill"] forState:UIControlStateNormal];
    b.tintColor = UIColor.whiteColor;

    [b addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];

    // 拖拽用 pan，比 TouchDragInside 稳（后者在快速移动时会丢）
    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panned:)];
    [b addGestureRecognizer:pan];
    _pan = pan;

    [w.rootViewController.view addSubview:b];

    w.hidden = NO;
    _win = w;
    _button = b;

    [[KTLog shared] log:@"悬浮球已装上（独立 window，%.0fx%.0f）",
     w.bounds.size.width, w.bounds.size.height];
}

/// 没有 windowScene 时的退路：直接加到宿主 window
- (void)installAsSubviewOfWindow:(UIWindow *)hostWindow {
    CGFloat size = 46;
    CGFloat margin = 12;
    CGRect frame = CGRectMake(
        hostWindow.bounds.size.width - size - margin,
        hostWindow.bounds.size.height * 0.62,
        size, size);

    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = frame;
    b.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin;
    b.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.55];
    b.layer.cornerRadius = size / 2;
    b.layer.masksToBounds = YES;
    [b setImage:[UIImage systemImageNamed:@"ladybug.fill"] forState:UIControlStateNormal];
    b.tintColor = UIColor.whiteColor;
    [b addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panned:)];
    [b addGestureRecognizer:pan];
    _pan = pan;

    [hostWindow addSubview:b];
    _button = b;

    [[KTLog shared] warn:@"无 windowScene，悬浮球直接加到宿主 window"];
}

- (void)panned:(UIPanGestureRecognizer *)g {
    UIView *sv = _button.superview;
    if (!sv) return;

    CGPoint t = [g translationInView:sv];
    CGPoint c = CGPointMake(_button.center.x + t.x, _button.center.y + t.y);

    // 限制在可拖范围内，避免拖出屏幕后找不回来
    CGFloat half = _button.bounds.size.width / 2;
    CGFloat minX = half + 4, maxX = sv.bounds.size.width - half - 4;
    CGFloat minY = half + 40, maxY = sv.bounds.size.height - half - 40;
    c.x = MAX(minX, MIN(maxX, c.x));
    c.y = MAX(minY, MIN(maxY, c.y));

    _button.center = c;
    [g setTranslation:CGPointZero inView:sv];
}

- (void)tapped {
    UIViewController *top = [self topMostViewController];
    if (!top) {
        [[KTLog shared] warn:@"找不到可呈现的 VC"];
        return;
    }

    KTCrashListVC *vc = [KTCrashListVC new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];

    // iPad 上 pageSheet 比 fullScreen 更自然，也不遮挡宿主状态栏
    nav.modalPresentationStyle = UIModalPresentationPageSheet;

    [top presentViewController:nav animated:YES completion:nil];
}

- (UIViewController *)topMostViewController {
    // 优先从自己的 window 的 root 找，避免拿到宿主弹窗里的 VC
    UIViewController *root = _win.rootViewController ?: UIApplication.sharedApplication.keyWindow.rootViewController;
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

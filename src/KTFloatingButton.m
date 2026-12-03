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
/// **关键：这个 window 必须只在自己那颗球上接收触摸，其余一律透传。**
/// 上一版这里是错的 —— `pointInside` 返回 YES 的范围包含了整块 root view，
/// 于是整块屏幕的触摸都被这个透明 window 吃掉，宿主 App 收不到。
/// 表现就是用户说的「点啥也点不了，反而微信本身在动」
/// （微信在动是因为它自己还在响应别的手势/动画，但 taps 全被截了）。
@interface KTFloatingWindow : UIWindow
@property (nonatomic, weak) UIView *hitTarget;
@end

@implementation KTFloatingWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    // 直接在这里判定，**不用 pointInside**。
    //
    // pointInside 只能回答「整块区域要不要」，粒度太粗；
    // 我们要的是「只有球这一块要」，所以必须重写 hitTest 本身：
    //   命中球 → 返回球（这个 window 接管）
    //   没命中 → 返回 nil（这个 window 完全不参与，事件落到宿主 window）
    UIView *target = self.hitTarget;
    if (!target || target.hidden || target.alpha < 0.01) return nil;
    if (!target.window) return nil;

    CGPoint p = [target convertPoint:point fromView:self];
    if (CGRectContainsPoint(target.bounds, p)) {
        return target;
    }
    return nil;
}

@end

@implementation KTFloatingButton {
    BOOL _installed;
    KTFloatingWindow *_win;
    UIButton *_button;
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
        [self installAsSubviewOfWindow:hostWindow];
        return;
    }

    CGFloat size = 46;
    CGFloat margin = 12;

    KTFloatingWindow *w = [[KTFloatingWindow alloc] initWithWindowScene:scene];
    w.frame = hostWindow.bounds;
    // 比宿主高一层就够。不用 Alert+1，避免盖住系统的弹窗/键盘
    w.windowLevel = UIWindowLevelNormal + 1;
    w.backgroundColor = UIColor.clearColor;
    w.rootViewController = [UIViewController new];
    w.rootViewController.view.backgroundColor = UIColor.clearColor;
    // root view 自己不能截触摸
    w.rootViewController.view.userInteractionEnabled = YES;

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

    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panned:)];
    [b addGestureRecognizer:pan];

    [w.rootViewController.view addSubview:b];
    w.hitTarget = b;      // 告诉 window「只有这颗球归我管」

    w.hidden = NO;
    _win = w;
    _button = b;

    [[KTLog shared] log:@"悬浮球已装上（独立 window %.0fx%.0f，仅球接收触摸）",
     w.bounds.size.width, w.bounds.size.height];
}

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

    [hostWindow addSubview:b];
    _button = b;

    [[KTLog shared] warn:@"无 windowScene，悬浮球直接加到宿主 window"];
}

- (void)panned:(UIPanGestureRecognizer *)g {
    UIView *sv = _button.superview;
    if (!sv) return;

    CGPoint t = [g translationInView:sv];
    CGPoint c = CGPointMake(_button.center.x + t.x, _button.center.y + t.y);

    CGFloat half = _button.bounds.size.width / 2;
    CGFloat minX = half + 4, maxX = sv.bounds.size.width - half - 4;
    CGFloat minY = half + 40, maxY = sv.bounds.size.height - half - 40;
    c.x = MAX(minX, MIN(maxX, c.x));
    c.y = MAX(minY, MIN(maxY, c.y));

    _button.center = c;
    [g setTranslation:CGPointZero inView:sv];
}

- (void)tapped {
    // 往上钻到「能 present 的那个 VC」
    //
    // 上一版从 _win.rootViewController 起找，那是**我们自己的**空 VC，
    // 它下面没有任何 presentedViewController，于是 present 请求落在
    // 一个已经承载着独立 window 的 VC 上 —— iOS 会报
    //   "Attempt to present ... on ... whose view is not in the window hierarchy"
    // 或者干脆静默失败，看起来就是「点了没反应」。
    //
    // 正确做法：从宿主 App 真正在最前面的 VC 往上 present。
    UIViewController *host = [self hostTopViewController];
    if (!host) {
        [[KTLog shared] warn:@"找不到宿主 VC，改用自有 window 呈现"];
        host = _win.rootViewController;
    }
    if (!host) return;

    KTCrashListVC *vc = [KTCrashListVC new];

    // 列表呈现时把自己的 window 藏起来：
    //   1. 球不会浮在模态视图上面遮住内容
    //   2. 更重要的是 —— 我们那个 window 的 hitTest 只放行球，
    //      但它依然在宿主 window 之上。iOS 的模态呈现会把新 window 压到
    //      我们的 windowLevel 之下（Normal+1），如果宿主 window 不是 key，
    //      模态视图的触摸可能被我们的 window 干扰。
    //      藏起来最干净。
    _win.hidden = YES;

    vc.onClose = ^{
        // 关掉列表后把球放回来
        self->_win.hidden = NO;
    };

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];

    // iPhone 用 pageSheet 够用；iPad 会自动变成卡片
    nav.modalPresentationStyle = UIModalPresentationPageSheet;

    if (!host.view.window) {
        [[KTLog shared] warn:@"宿主 view 不在 window 层级，退回自有 window"];
        host = _win.rootViewController;
        _win.hidden = NO;   // 退回自有 window 时不能藏着
    }

    [[KTLog shared] log:@"呈现报告列表（由 %@ 发起）", NSStringFromClass(host.class)];

    [host presentViewController:nav animated:YES completion:^{
        [[KTLog shared] log:@"报告列表已呈现"];
    }];
}

/// 宿主 App 真正在最前面的 VC
- (UIViewController *)hostTopViewController {
    // 遍历所有 window，跳过我们自己那个，取 level 最高且可见的
    UIWindow *candidate = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w == _win) continue;
            if (w.hidden || w.alpha < 0.01) continue;
            if (w.bounds.size.width < 1) continue;
            if (!candidate || w.windowLevel >= candidate.windowLevel) {
                candidate = w;
            }
        }
    }
    if (!candidate) candidate = UIApplication.sharedApplication.keyWindow;

    UIViewController *vc = candidate.rootViewController;
    if (!vc) return nil;

    while (vc.presentedViewController) vc = vc.presentedViewController;

    if ([vc isKindOfClass:UINavigationController.class]) {
        UIViewController *top = [(UINavigationController *)vc topViewController];
        if (top) return top;
    }
    if ([vc isKindOfClass:UITabBarController.class]) {
        UIViewController *sel = [(UITabBarController *)vc selectedViewController];
        if (sel) return sel;
    }
    return vc;
}

@end

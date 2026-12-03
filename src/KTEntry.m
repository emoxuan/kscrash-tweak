#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#import "KTLog.h"
#import "KTReporter.h"
#import "KTFloatingButton.h"
#import "KTMemory.h"

/// 插件入口
///
/// 加载时机：
///   TrollFools / TrollStore 注入的 dylib 在 App 进程启动时由 dyld 加载，
///   此时 main() 可能还没执行。用 __attribute__((constructor)) 尽早跑，
///   这样 App 启动阶段的崩溃也能被 KSCrash 抓到。
///
/// 两件事分开做：
///   1. KSCrash 安装 —— 必须尽早，constructor 里就做
///   2. 悬浮球 —— 必须等宿主 window 就绪，晚一点做
///
/// 安全性：注入到别人的 App 里，**任何一步失败都不能影响宿主**。
/// 所以全程 @try/@catch，失败只写日志。
static void KTInstallCrashReporter(void) {
    @try {
        [[KTLog shared] log:@"===== KSCrashTweak 载入 ====="];
        [[KTLog shared] log:@"宿主: %@ %@ (%@)",
         [NSBundle mainBundle].infoDictionary[@"CFBundleName"] ?: @"?",
         [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"?",
         [NSBundle mainBundle].bundleIdentifier ?: @"?"];
        [[KTLog shared] log:@"系统: %@ %@",
         UIDevice.currentDevice.systemName,
         UIDevice.currentDevice.systemVersion];
        [[KTLog shared] log:@"报告目录: %@", [KTLog storageDir]];

        [[KTReporter shared] installIfNeeded];

        if ([KTReporter shared].crashedLastLaunch) {
            [[KTLog shared] warn:@"上次运行崩溃了，现有 %lu 份报告",
             (unsigned long)[[KTReporter shared] reportPaths].count];
        }

        // ⚠️ 顺序很重要：**先保存崩溃前快照，再启动心跳**
        //
        // 反过来（先 start 再 preserve）会有两个问题：
        //   1. timer 是 DISPATCH_TIME_NOW，可能立刻写进一条新采样，
        //      于是快照里混进本次运行的数据
        //   2. preserveForCurrentRun 会把 memory.csv 清空重新开始，
        //      如果心跳已经写了，清掉的就是刚写的东西
        //
        // 上次是内存相关终止 → 把崩溃前那次运行的曲线留一份
        NSString *term = [[KTReporter shared] previousTerminationText];
        if ([term containsString:@"内存"]) {
            [[KTMemory shared] preserveForCurrentRun];
            [[KTLog shared] warn:@"上次是「%@」，已保存崩溃前内存曲线", term];
        }

        // 现在才起心跳（此刻 memory.csv 是干净的空文件）
        [[KTMemory shared] start];

        if (![term isEqualToString:@"正常退出"] && ![term hasPrefix:@"未知"]) {
            [[KTLog shared] warn:@"上次终止原因: %@", term];
        }

        // 前后台切换：后台不记（被回收跟内存曲线无关，记了是噪音）
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *n) {
            [[KTMemory shared] start];
        }];

        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationWillResignActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *n) {
            [[KTMemory shared] stop];
        }];
    } @catch (NSException *e) {
        // 连日志都可能失败时不能再抛
        NSLog(@"[KSCrashTweak] 安装异常: %@", e.reason);
    }
}

/// 装悬浮球
///
/// 触发时机有三个，任何一个先到就装，装过就跳过：
///   1. UIApplicationDidBecomeActiveNotification（最可靠）
///   2. swizzle -[UIWindow makeKeyAndVisible]
///   3. constructor 里延迟 1 秒兜底
///
/// 为什么要三个：
///   有的 App 启动路径特殊，单靠通知可能拿不到 window。
static void KTTryInstallFloatingButton(void) {
    @try {
        if ([KTFloatingButton shared].installed) return;

        UIWindow *key = nil;

        // iOS 13+ 多 scene
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) { key = w; break; }
            }
            if (key) break;
        }

        // 老路子兜底
        if (!key) key = UIApplication.sharedApplication.keyWindow;
        if (!key || key.bounds.size.width < 1) return;

        [[KTFloatingButton shared] installOnWindow:key];
    } @catch (NSException *e) {
        NSLog(@"[KSCrashTweak] 悬浮球安装异常: %@", e.reason);
    }
}

/// swizzle -[UIWindow makeKeyAndVisible]
///
/// 有些 App 的 window 在通知之后才真正可见，
/// 这一步保证「window 一显示就装」，不依赖通知时序。
static void KTSwizzleMakeKeyAndVisible(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;

    Class cls = UIWindow.class;
    SEL orig = @selector(makeKeyAndVisible);
    SEL swiz = @selector(kt_makeKeyAndVisible);

    Method m1 = class_getInstanceMethod(cls, orig);
    Method m2 = class_getInstanceMethod(cls, swiz);
    if (m1 && m2) method_exchangeImplementations(m1, m2);
}

@implementation UIWindow (KSCrashTweak)
- (void)kt_makeKeyAndVisible {
    // swizzle 后这里调到的是原始实现
    [self kt_makeKeyAndVisible];

    // 延一拍：此时 bounds 可能还没最终确定
    dispatch_async(dispatch_get_main_queue(), ^{
        KTTryInstallFloatingButton();
    });
}
@end

__attribute__((constructor))
static void KSCrashTweakInit(void) {
    // 1. 崩溃捕获：越早越好
    KTInstallCrashReporter();

    // 2. 悬浮球：等 window
    @try {
        KTSwizzleMakeKeyAndVisible();

        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *n) {
            KTTryInstallFloatingButton();
        }];

        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIWindowDidBecomeVisibleNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *n) {
            KTTryInstallFloatingButton();
        }];

        // 3. 兜底：1 秒后再试一次
        //    有些 App 不做 makeKeyAndVisible，直接 addSubview，
        //    前两条都抓不到。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            KTTryInstallFloatingButton();
        });
    } @catch (NSException *e) {
        NSLog(@"[KSCrashTweak] 入口异常: %@", e.reason);
    }
}

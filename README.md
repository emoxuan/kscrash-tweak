# KSCrashTweak

给**任意 App** 注入的崩溃日志插件。用 TrollFools / TrollStore 注入，不改原 App、不改 IPA。

## 解决什么问题

系统的崩溃日志（`.ips`）只在「设置 › 隐私与安全性 › 分析与改进」里，
手机上看不了完整内容；而且崩溃前你点了什么，系统日志不记。

这个插件给目标 App 装上：

- **KSCrash** 采集完整崩溃报告（线程栈、寄存器、故障地址）
- **悬浮球入口**，点一下就能看报告
- **一键导出**，发给别人分析

## 功能

| 功能 | 说明 |
|---|---|
| 崩溃捕获 | KSCrash 2.6，信号 / Mach 异常 / C++ / ObjC 异常 |
| 完整报告 | 所有线程栈、寄存器、`si_addr` 故障地址、内存区域 |
| 悬浮球 | 独立 window 承载，不遮挡宿主 UI，可拖动 |
| 报告列表 | 按时间倒序，显示大小和时间 |
| 详情查看 | 单个 UITextView，支持的文本选中和横向滚动 |
| 导出 | 单份 / 全部打包成一个 `.txt` |
| 插件日志 | `tweak.log` 记录插件自身运行线索 |

## 注入

1. 下载 `KSCrashTweak-<sha>.dylib`
2. 打开 TrollFools（或 TrollStore 的注入功能）
3. 选这个 dylib → 勾选目标 App → 注入
4. 重启目标 App

注入后目标 App 右下角会出现一个**瓢虫图标**的悬浮球。

## 报告位置

```
/var/mobile/Documents/KSCrashTweak/
├── tweak.log                 插件自身日志
└── reports/                  崩溃报告（.ips）
    └── <UUID>.ips
```

**为什么集中在一处**：所有注入目标写同一个目录，一个入口能看全部。

**注意**：`/var/mobile/Documents` 需要 `no-sandbox` 权限。

| 宿主 App 来源 | 能写共享目录吗 | 实际位置 |
|---|---|---|
| TrollStore 装的（有 `no-sandbox`） | ✅ | `/var/mobile/Documents/KSCrashTweak/` |
| App Store 装的 | ❌ | 该 App 自己的 `Documents/KSCrashTweak/` |

插件启动时会探测，自动选能写的位置，日志第一行会显示实际路径。

## 技术要点

### 为什么用 KSCrash 而不是自己写

自己写信号处理器要凑齐这些东西才算能用：

```
sigaltstack + SA_ONSTACK     栈溢出时主栈已不可用
SA_SIGINFO                   拿 siginfo_t 的故障地址、ucontext_t 的寄存器
保存/恢复原 handler           不覆盖别人的处理器
尊重 SIG_IGN                 不把该忽略的信号当致命崩溃
完整栈回溯                    compact unwind → DWARF CFI → frame pointer
信号安全的数字格式化           snprintf 会拿 locale 锁，不能用
信号安全的锁                  os_unfair_lock 不安全
```

缺任何一项，崩溃时就会二次崩溃，什么也留不下。
KSCrash 全做了，还是 MIT 协议。

### 为什么用独立 UIWindow 承载悬浮球

加到宿主 window 上会有两个问题：

1. 宿主可能重排自己的 subview，把球挤走
2. 不能保证在最上层

用独立的 `UIWindow`（`windowLevel = UIWindowLevelAlert + 1`）
+ 重写 `pointInside` 只让球本身接收触摸，其余区域透传宿主：

```objc
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    // 球挂在 rootViewController.view 上，不是 window 的直接 subview，
    // 直接遍历 subviews 会漏掉 —— 表现为球点不动
    UIView *hit = [self hitTestSubview:self.rootViewController.view point:...];
    return hit != nil && hit != self.rootViewController.view;
}
```

### 注入安全性

注入到别人的 App 里，**任何一步失败都不能影响宿主**。所以：

- 全程 `@try/@catch`，失败只写日志不抛
- 写日志失败也吞掉，不能影响宿主
- 悬浮球三个触发时机（通知 / swizzle `makeKeyAndVisible` / 1 秒兜底），任一成功即可

### 已知限制

| 限制 | 原因 |
|---|---|
| 不能捕获 App 启动**之前**的崩溃 | dylib 在进程启动时才加载 |
| 不能捕获系统直接 kill（SIGKILL） | 信号处理器拦不住 SIGKILL |
| 无 `no-sandbox` 时报告分散 | 只能写宿主自己沙盒 |

## 构建

GitHub Actions 自动编译，产物发到 Release。

```bash
xcodegen generate
xcodebuild -project KSCrashTweak.xcodeproj -scheme KSCrashTweak \
           -configuration Release -sdk iphoneos -arch arm64 build
```

验证产物：

```bash
file KSCrashTweak.dylib        # Mach-O 64-bit dynamically linked
lipo -info KSCrashTweak.dylib  # arm64
xxd -l 16 KSCrashTweak.dylib   # FEEDFACF ... 文件类型字段为 6（MH_DYLIB）
```

## 目录结构

```
project.yml                     XcodeGen 配置
src/
  KTEntry.m                     入口（constructor）
  KTReporter.h/m                KSCrash 封装
  KTLog.h/m                     插件日志
  KTFloatingButton.h/m          悬浮球
  KTCrashListVC.h/m             报告列表
  KTCrashDetailVC.h/m           报告详情
.github/workflows/build.yml     CI
```

## 许可

KSCrash 是 MIT。本插件代码同样 MIT。

#import "KTCrashDetailVC.h"
#import "KTMemory.h"

@implementation KTCrashDetailVC {
    NSString *_body;
    NSString *_filename;
    UITextView *_tv;
}

- (instancetype)initWithTitle:(NSString *)title
                         text:(NSString *)text
                     filename:(NSString *)filename {
    if ((self = [super init])) {
        self.title = title;
        _body = [text copy] ?: @"";
        _filename = [filename copy] ?: @"report.txt";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    // 如果是 termination 报告，正文后面追加内存曲线 ——
    // 报告本身只有「内存超限被杀」一句话，看不出涨到多少。
    //
    // ⚠️ 必须用 linesBeforeLastCrash:，不是 recentLines:
    //    recentLines 读的是**本次启动**的采样（刚启动的空进程 3~16 MB），
    //    而这里要看的是上次死之前那个涨到 2 GB 的进程。
    //    踩过一回：报告里的曲线全是 3 MB、16 MB，看着像没跑到 4K 图那步。
    NSString *full = _body;
    if ([_body containsString:@"\"termination\""] ||
        [_body containsString:@"\"memory_termination\""]) {
        full = [NSString stringWithFormat:
                @"%@\n\n"
                @"===== 崩溃前内存曲线（插件记录）=====\n"
                @"时间用相对秒，footprint 是 phys_footprint（jetsam 按这个判）\n\n"
                @"%@\n",
                _body, [[KTMemory shared] linesBeforeLastCrash:80]];
    }

    // 单个 UITextView 承载全文，不用 UITableView 每行一个 cell。
    // 报告动辄几千行，每行一个 cell 在 iPad 上会一次性布局太多行，
    // 内存爆掉 —— 这是 CrashBox 那边踩过的坑。
    _tv = [[UITextView alloc] initWithFrame:self.view.bounds];
    _tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _tv.editable = NO;
    _tv.selectable = YES;
    _tv.alwaysBounceVertical = YES;
    _tv.alwaysBounceHorizontal = YES;
    _tv.textContainerInset = UIEdgeInsetsMake(10, 8, 24, 8);
    _tv.backgroundColor = UIColor.systemBackgroundColor;

    UIFont *mono = [UIFont fontWithName:@"Menlo" size:11];
    _tv.font = mono ?: [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];

    // 关掉自动换行让长行横向滚动（崩溃日志缩进多，换行反而看不清层次）
    _tv.textContainer.widthTracksTextView = NO;
    // 宽度给一个够大但**有限**的值。
    // 不能用 CGFLOAT_MAX / greatestFiniteMagnitude ——
    // TextKit 会拿去做布局乘法，溢出成 inf 后崩在系统内部。
    _tv.textContainer.size = CGSizeMake(200000, 0);

    _tv.text = full;
    [self.view addSubview:_tv];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                                                      target:self
                                                      action:@selector(share)];
}

- (void)share {
    // 导出当前显示的完整文本（含追加的内存曲线），
    // 不是原始 _body —— 否则用户导出去还是看不到崩溃前内存涨到多少
    NSString *text = _tv.text ?: _body;

    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:_filename];
    [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];

    UIActivityViewController *ac =
        [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]]
                                          applicationActivities:nil];

    if (ac.popoverPresentationController) {
        ac.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    }
    [self presentViewController:ac animated:YES completion:nil];
}

@end

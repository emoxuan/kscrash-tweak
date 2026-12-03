#import "KTCrashDetailVC.h"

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

    _tv.text = _body;
    [self.view addSubview:_tv];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                                                      target:self
                                                      action:@selector(share)];
}

- (void)share {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:_filename];
    [_body writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];

    UIActivityViewController *ac =
        [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]]
                                          applicationActivities:nil];

    if (ac.popoverPresentationController) {
        ac.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    }
    [self presentViewController:ac animated:YES completion:nil];
}

@end

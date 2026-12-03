#import "KTCrashListVC.h"
#import "KTLog.h"
#import "KTReporter.h"
#import "KTCrashDetailVC.h"

@implementation KTCrashListVC {
    NSArray<NSString *> *_reports;
    UILabel *_header;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"崩溃报告";

    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(close)];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                                                      target:self
                                                      action:@selector(shareAll)];

    self.tableView.rowHeight = 64;
    [self reload];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:^{
        if (self.onClose) self.onClose();
    }];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // 下滑关闭（interactive dismiss）不走 close:，这里兜住
    if (self.isBeingDismissed && self.onClose) self.onClose();
}

- (void)reload {
    _reports = [[KTReporter shared] reportPaths];
    [self.tableView reloadData];
}

#pragma mark - 数据

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv {
    // 0 = 报告，1 = 插件日志
    return 2;
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
    return s == 0 ? MAX((NSInteger)_reports.count, 1) : 1;
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s {
    return s == 0 ? @"崩溃报告（KSCrash）" : @"插件日志";
}

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    if (s == 0) {
        return [NSString stringWithFormat:
                @"共 %lu 份 · 上次终止：%@\n目录：%@",
                (unsigned long)_reports.count,
                [[KTReporter shared] previousTerminationText],
                [[KTReporter shared] reportDir]];
    }
    return @"插件自己的运行线索。注入失败、上报异常时看这里。";
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    static NSString *cid = @"c";
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:cid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:cid];
    }

    if (ip.section == 0) {
        if (_reports.count == 0) {
            cell.textLabel.text = @"还没有崩溃报告";
            cell.textLabel.textColor = UIColor.secondaryLabelColor;
            cell.detailTextLabel.text = @"这个 App 还没崩过，或者已经清理掉了";
            cell.accessoryType = UITableViewCellAccessoryNone;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }

        NSString *p = _reports[ip.row];
        NSString *name = p.lastPathComponent;

        KTReportInfo *ri = [[KTReporter shared] infoForReportAtPath:p];

        NSDateFormatter *f = [NSDateFormatter new];
        f.dateFormat = @"MM-dd HH:mm:ss";

        cell.textLabel.text = name;
        cell.textLabel.font = [UIFont fontWithName:@"Menlo" size:11] ?: [UIFont systemFontOfSize:11];
        cell.textLabel.textColor = UIColor.labelColor;

        NSString *when = ri.date ? [f stringFromDate:ri.date] : @"?";
        NSString *sizeStr = [NSByteCountFormatter stringFromByteCount:(long long)ri.size
                                                           countStyle:NSByteCountFormatterCountStyleFile];

        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@ · %@",
                                     when, sizeStr, ri.summaryText ?: @"?"];

        // 系统终止类报告用橙色标出来，并说明「没有栈」
        //
        // 这类报告是下次启动时补写的合成报告 —— 进程被 SIGKILL 时
        // 自己来不及写东西。用户看到「没有线程栈」不该以为是坏了。
        if (ri.isTermination) {
            cell.detailTextLabel.textColor = UIColor.systemOrangeColor;
        } else {
            cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        }

        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    } else {
        cell.textLabel.text = @"查看插件日志";
        cell.textLabel.font = [UIFont systemFontOfSize:16];
        cell.textLabel.textColor = UIColor.labelColor;
        cell.detailTextLabel.text = @"注入过程、KSCrash 安装情况";
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    }
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];

    if (ip.section == 1) {
        KTCrashDetailVC *vc = [[KTCrashDetailVC alloc] initWithTitle:@"插件日志"
                                                                text:[[KTLog shared] allText]
                                                           filename:@"tweak.log"];
        [self.navigationController pushViewController:vc animated:YES];
        return;
    }

    if (_reports.count == 0) return;

    NSString *p = _reports[ip.row];
    KTCrashDetailVC *vc = [[KTCrashDetailVC alloc] initWithTitle:p.lastPathComponent
                                                            text:[[KTReporter shared] textForReportAtPath:p]
                                                       filename:p.lastPathComponent];
    [self.navigationController pushViewController:vc animated:YES];
}

#pragma mark - 导出

- (void)shareAll {
    // 把所有报告 + 插件日志打成一个文本文件分享出去
    //
    // 为什么打包成一个而不是多选：
    //   分享面板多选文件在部分接收方（微信）会失败，
    //   单个 .txt 兼容性最好。
    NSMutableString *all = [NSMutableString string];
    [all appendString:@"===== 插件信息 =====\n"];
    [all appendString:[NSString stringWithFormat:@"宿主: %@ %@ (%@)\n",
                       [NSBundle mainBundle].infoDictionary[@"CFBundleName"] ?: @"?",
                       [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"?",
                       [NSBundle mainBundle].bundleIdentifier ?: @"?"]];
    [all appendString:[NSString stringWithFormat:@"系统: %@ %@\n",
                       UIDevice.currentDevice.systemName,
                       UIDevice.currentDevice.systemVersion]];
    [all appendString:[NSString stringWithFormat:@"上次终止: %@\n",
                       [[KTReporter shared] previousTerminationText]]];
    [all appendString:[NSString stringWithFormat:@"KSCrash: %@\n\n",
                       [KTReporter shared].installed ? @"已安装" : @"未安装"]];

    [all appendString:[NSString stringWithFormat:@"===== 插件日志 =====\n%@\n\n",
                       [[KTLog shared] allText]]];

    for (NSString *p in _reports) {
        [all appendString:[NSString stringWithFormat:@"===== %@ =====\n", p.lastPathComponent]];
        [all appendString:[[KTReporter shared] textForReportAtPath:p]];
        [all appendString:@"\n\n"];
    }

    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *name = [NSString stringWithFormat:@"崩溃报告-%@.txt", [f stringFromDate:[NSDate date]]];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
    [all writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];

    UIActivityViewController *ac =
        [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]]
                                          applicationActivities:nil];

    // iPad 必须给 popover 锚点，否则一 present 就抛
    if (ac.popoverPresentationController) {
        ac.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    }
    [self presentViewController:ac animated:YES completion:nil];
}

@end

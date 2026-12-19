//
//  WQSA.m
//  SA roaming tool integrated into WQ Files (GPL-3.0-or-later, like WQ Files).
//
//  One-tap carrier-bundle symlink swap using WQ Files' access layer:
//  backup Carrier1/2Bundle.bundle -> .bak, link it to
//  NonPublicNetwork.bundle (or CMCC 46000 / a custom target), optionally
//  lock BundleLinks against writes, and restore just as easily.
//  Includes editable data (custom target path, original-target records,
//  APN record, backup suffix, directory permission) and direct links
//  into system Settings. Supports iOS 27.0.1 and later.
//

#import "WQSA.h"
#import "WQAccess.h"
#import "WQUI.h"
#import <errno.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

#pragma mark - Constants & preferences

static NSString *const kSADir = @"/var/mobile/Library/Carrier Bundles/BundleLinks";
static NSString *const kSANonPublic = @"/System/Library/Carrier Bundles/iPhone/NonPublicNetwork.bundle";
static NSString *const kSACMCC = @"/System/Library/Carrier Bundles/iPhone/46000";
static NSString *const kSATargetPrefix = @"/System/Library/Carrier Bundles/iPhone/";

static NSString *const kPrefSlot = @"WQSA.slot";          // 0 card1, 1 card2, 2 both
static NSString *const kPrefModem = @"WQSA.modem";        // 0 Qualcomm, 1 Apple
static NSString *const kPrefTarget = @"WQSA.target";      // 0 NonPublic, 1 CMCC, 2 custom
static NSString *const kPrefCustom = @"WQSA.customTarget";
static NSString *const kPrefLock = @"WQSA.lockDir";
static NSString *const kPrefScheme = @"WQSA.scheme";      // prefs / App-Prefs
static NSString *const kPrefOrig1 = @"WQSA.orig1";
static NSString *const kPrefOrig2 = @"WQSA.orig2";
static NSString *const kPrefAPN = @"WQSA.apn";
static NSString *const kPrefSuffix = @"WQSA.backupSuffix";

static NSUserDefaults *sa_defaults(void) { return NSUserDefaults.standardUserDefaults; }
static NSInteger sa_pref_int(NSString *key) { return [sa_defaults() integerForKey:key]; }
static NSString *sa_pref_str(NSString *key, NSString *fallback)
{
    NSString *v = [sa_defaults() stringForKey:key];
    return v.length ? v : fallback;
}

static NSArray<NSString *> *sa_files_for_slot(NSInteger slot)
{
    if (slot == 1) return @[@"Carrier2Bundle.bundle"];
    if (slot == 2) return @[@"Carrier1Bundle.bundle", @"Carrier2Bundle.bundle"];
    return @[@"Carrier1Bundle.bundle"];
}

static NSString *sa_target_path(void)
{
    NSInteger t = sa_pref_int(kPrefTarget);
    if (t == 1) return kSACMCC;
    if (t == 2) return sa_pref_str(kPrefCustom, kSANonPublic);
    return kSANonPublic;
}

static NSString *sa_backup_suffix(void)
{
    NSString *s = sa_pref_str(kPrefSuffix, @".bak");
    if (![s hasPrefix:@"."] || [s containsString:@"/"] || s.length < 2) return @".bak";
    return s;
}

static BOOL sa_is_sa_target(NSString *target)
{
    if (!target) return NO;
    if ([target isEqualToString:kSANonPublic] || [target isEqualToString:kSACMCC]) return YES;
    NSString *custom = [sa_defaults() stringForKey:kPrefCustom];
    return custom.length && [target isEqualToString:custom];
}

#pragma mark - Filesystem helpers (run on wq_io())

static NSString *_Nullable sa_readlink(NSString *path)
{
    char buf[1024];
    ssize_t n = readlink(path.fileSystemRepresentation, buf, sizeof(buf) - 1);
    if (n < 0) return nil;
    buf[n] = '\0';
    return [NSString stringWithUTF8String:buf];
}

static BOOL sa_lstat(NSString *path, struct stat *st)
{
    if (lstat(path.fileSystemRepresentation, st) == 0) return YES;
    if (wq_grant(path) && lstat(path.fileSystemRepresentation, st) == 0) return YES;
    return wq_stat(path, st);
}

static BOOL sa_set_locked(BOOL locked, NSString *_Nullable *_Nullable errorText)
{
    struct stat st;
    if (!sa_lstat(kSADir, &st)) {
        if (errorText) *errorText = @"找不到 BundleLinks 目录";
        return NO;
    }
    mode_t mode = st.st_mode & 0777;
    mode_t wanted = locked ? (mode & ~(mode_t)0222) : (mode | 0200);
    if (wanted == mode) return YES;
    return wq_chmod_expecting(kSADir, wanted, nil, errorText);
}

// Applies the swap for the selected files. Appends a human-readable log.
static BOOL sa_apply(NSArray<NSString *> *files, NSString *target, BOOL lockDir,
                     NSMutableString *log, NSString *_Nullable *_Nullable errorText)
{
    if (![target hasPrefix:kSATargetPrefix] || [target containsString:@".."]) {
        if (errorText) *errorText = @"目标路径必须位于 /System/Library/Carrier Bundles/iPhone/ 下";
        return NO;
    }
    if (!wq_grant(kSADir)) {
        if (errorText) *errorText = @"无法取得 BundleLinks 的访问权限（检查签名 App Group / 访问路线）";
        return NO;
    }
    NSString *err = nil;
    if (!sa_set_locked(NO, &err)) {  // unlock first so we can rename/create
        if (errorText) *errorText = [NSString stringWithFormat:@"解锁 BundleLinks 失败：%@", err ?: @"未知错误"];
        return NO;
    }

    NSString *suffix = sa_backup_suffix();
    for (NSString *name in files) {
        NSString *path = [kSADir stringByAppendingPathComponent:name];
        NSString *bakName = [name stringByAppendingString:suffix];
        NSString *bakPath = [kSADir stringByAppendingPathComponent:bakName];
        struct stat st;
        BOOL exists = sa_lstat(path, &st);
        NSString *current = exists ? sa_readlink(path) : nil;

        if (exists && [current isEqualToString:target]) {
            [log appendFormat:@"%@ 已指向目标，跳过。\n", name];
            continue;
        }
        if (exists && !S_ISLNK(st.st_mode)) {
            if (errorText) *errorText = [NSString stringWithFormat:@"%@ 不是符号链接，为安全起见不修改", name];
            return NO;
        }

        struct stat bakSt;
        BOOL bakExists = sa_lstat(bakPath, &bakSt);
        BOOL renamed = NO;
        if (exists && bakExists && !sa_is_sa_target(current)) {
            if (errorText) *errorText = [NSString stringWithFormat:
                @"%@ 的备份 %@ 已存在。先还原，或在数据修改里换一个备份后缀。", name, bakName];
            return NO;
        }
        if (exists && bakExists) {
            // Switching between SA targets: drop the current link, keep the backup.
            if (!wq_delete(path, &err)) {
                if (errorText) *errorText = [NSString stringWithFormat:@"删除旧链接 %@ 失败：%@", name, err ?: @"未知错误"];
                return NO;
            }
            exists = NO;
        }
        if (exists) {
            if (!wq_rename(path, bakName, &err)) {
                if (errorText) *errorText = [NSString stringWithFormat:@"备份 %@ 失败：%@", name, err ?: @"未知错误"];
                return NO;
            }
            renamed = YES;
            [log appendFormat:@"%@ 原指向 %@，已备份为 %@。\n", name, current ?: @"(未知)", bakName];
        }
        if (symlink(target.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
            int e = errno;
            if (renamed) wq_rename(bakPath, name, NULL);  // roll back
            if (errorText) *errorText = [NSString stringWithFormat:@"创建链接 %@ 失败：%s", name, strerror(e)];
            return NO;
        }
        NSString *verify = sa_readlink(path);
        if (![verify isEqualToString:target]) {
            if (errorText) *errorText = [NSString stringWithFormat:@"%@ 指向校验失败（读到 %@）", name, verify ?: @"空"];
            return NO;
        }
        [log appendFormat:@"%@ → %@ ✓\n", name, target];
    }

    if (lockDir) {
        if (!sa_set_locked(YES, &err)) {
            [log appendFormat:@"链接已替换，但锁定 BundleLinks 失败：%@\n", err ?: @"未知错误"];
        } else {
            [log appendString:@"BundleLinks 已锁定写入（防系统自动还原）。\n"];
        }
    }
    wq_log(@"SA roaming apply: %@", log);
    return YES;
}

static BOOL sa_restore(NSArray<NSString *> *files, NSMutableString *log,
                       NSString *_Nullable *_Nullable errorText)
{
    if (!wq_grant(kSADir)) {
        if (errorText) *errorText = @"无法取得 BundleLinks 的访问权限";
        return NO;
    }
    NSString *err = nil;
    if (!sa_set_locked(NO, &err)) {
        if (errorText) *errorText = [NSString stringWithFormat:@"解锁 BundleLinks 失败：%@", err ?: @"未知错误"];
        return NO;
    }
    NSString *suffix = sa_backup_suffix();
    BOOL any = NO;
    for (NSString *name in files) {
        NSString *path = [kSADir stringByAppendingPathComponent:name];
        NSString *bakName = [name stringByAppendingString:suffix];
        NSString *bakPath = [kSADir stringByAppendingPathComponent:bakName];
        struct stat st;
        if (!sa_lstat(bakPath, &st)) {
            [log appendFormat:@"%@ 没有备份 %@，跳过。\n", name, bakName];
            continue;
        }
        if (sa_lstat(path, &st)) {
            NSString *current = sa_readlink(path);
            if (!S_ISLNK(st.st_mode) || !sa_is_sa_target(current)) {
                if (errorText) *errorText = [NSString stringWithFormat:
                    @"%@ 当前指向 %@，不是 SA 链接，为安全起见不覆盖", name, current ?: @"(非链接)"];
                return NO;
            }
            if (!wq_delete(path, &err)) {
                if (errorText) *errorText = [NSString stringWithFormat:@"删除 SA 链接 %@ 失败：%@", name, err ?: @"未知错误"];
                return NO;
            }
        }
        if (!wq_rename(bakPath, name, &err)) {
            if (errorText) *errorText = [NSString stringWithFormat:@"还原 %@ 失败：%@", name, err ?: @"未知错误"];
            return NO;
        }
        any = YES;
        [log appendFormat:@"%@ 已还原，指向 %@。\n", name, sa_readlink(path) ?: @"(未知)"];
    }
    if (!any && errorText) *errorText = @"没有找到可还原的备份";
    wq_log(@"SA roaming restore: %@", log);
    return any;
}

#pragma mark - Screen

@interface WQSATableController : UITableViewController
@property (nonatomic, copy) NSString *status1;
@property (nonatomic, copy) NSString *status2;
@property (nonatomic, copy) NSString *dirMode;
@end

@implementation WQSATableController

- (instancetype)init
{
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        self.title = @"SA漫游";
        self.status1 = @"读取中…";
        self.status2 = @"读取中…";
        self.dirMode = @"读取中…";
        [sa_defaults() registerDefaults:@{
            kPrefLock: @YES, kPrefScheme: @"prefs", kPrefAPN: @"cmhk", kPrefSuffix: @".bak"
        }];
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                      target:self action:@selector(refreshStatus)];
    [self refreshStatus];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self refreshStatus];
}

- (void)refreshStatus
{
    dispatch_async(wq_io(), ^{
        wq_grant(kSADir);
        NSString *p1 = [kSADir stringByAppendingPathComponent:@"Carrier1Bundle.bundle"];
        NSString *p2 = [kSADir stringByAppendingPathComponent:@"Carrier2Bundle.bundle"];
        NSString *t1 = sa_readlink(p1) ?: @"(不存在或读不到)";
        NSString *t2 = sa_readlink(p2) ?: @"(不存在或读不到)";
        struct stat st;
        NSString *mode = @"(读不到)";
        if (sa_lstat(kSADir, &st)) {
            mode = [NSString stringWithFormat:@"%03o%@", (unsigned)(st.st_mode & 0777),
                    (st.st_mode & 0200) ? @"" : @"（已锁定写入）"];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.status1 = t1;
            self.status2 = t2;
            self.dirMode = mode;
            [self.tableView reloadData];
        });
    });
}

#pragma mark Table data

enum {
    SASectionStatus = 0, SASectionOptions, SASectionData,
    SASectionActions, SASectionSettings, SASectionAbout, SASectionCount
};

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { (void)tableView; return SASectionCount; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    (void)tableView;
    switch (section) {
        case SASectionStatus: return 4;
        case SASectionOptions: return 5;
        case SASectionData: return 9;
        case SASectionActions: return 3;
        case SASectionSettings: return 8;
        default: return 6;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    (void)tableView;
    switch (section) {
        case SASectionStatus: return @"当前状态";
        case SASectionOptions: return @"选项";
        case SASectionData: return @"数据修改";
        case SASectionActions: return @"操作";
        case SASectionSettings: return @"直达设置";
        default: return @"关于与开源";
    }
}

- (NSString *)slotLabel
{
    NSInteger s = sa_pref_int(kPrefSlot);
    return s == 1 ? @"卡 2" : (s == 2 ? @"双卡" : @"卡 1");
}

- (NSString *)targetLabel
{
    NSInteger t = sa_pref_int(kPrefTarget);
    if (t == 1) return @"CMCC 46000";
    if (t == 2) return @"自定义";
    return @"NonPublicNetwork（推荐）";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    static NSString *const reuse = @"WQSACell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuse];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuse];
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.numberOfLines = 0;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;

    NSInteger row = indexPath.row;
    switch (indexPath.section) {
        case SASectionStatus: {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            if (row == 0) { cell.textLabel.text = @"卡 1 当前指向"; cell.detailTextLabel.text = self.status1; }
            if (row == 1) { cell.textLabel.text = @"卡 2 当前指向"; cell.detailTextLabel.text = self.status2; }
            if (row == 2) { cell.textLabel.text = @"BundleLinks 权限"; cell.detailTextLabel.text = self.dirMode; }
            if (row == 3) {
                cell.textLabel.text = @"系统版本";
                cell.detailTextLabel.text = [NSString stringWithFormat:@"iOS %@（支持 27.0.1+）",
                                             UIDevice.currentDevice.systemVersion];
            }
            break;
        }
        case SASectionOptions: {
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            if (row == 0) { cell.textLabel.text = @"卡槽"; cell.detailTextLabel.text = [self slotLabel]; }
            if (row == 1) {
                cell.textLabel.text = @"基带";
                cell.detailTextLabel.text = sa_pref_int(kPrefModem) == 1 ? @"苹果基带" : @"高通基带（必须 NonPublic）";
            }
            if (row == 2) { cell.textLabel.text = @"替换目标"; cell.detailTextLabel.text = [self targetLabel]; }
            if (row == 3) {
                cell.textLabel.text = @"替换后锁定 BundleLinks";
                cell.detailTextLabel.text = @"关掉写入权限，防系统自动还原";
                UISwitch *sw = [[UISwitch alloc] init];
                sw.on = [sa_defaults() boolForKey:kPrefLock];
                [sw addTarget:self action:@selector(lockSwitchChanged:) forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = sw;
                cell.accessoryType = UITableViewCellAccessoryNone;
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            }
            if (row == 4) {
                cell.textLabel.text = @"直达设置跳转方式";
                cell.detailTextLabel.text = [sa_pref_str(kPrefScheme, @"prefs") stringByAppendingString:@":"];
            }
            break;
        }
        case SASectionData: {
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            if (row == 0) { cell.textLabel.text = @"自定义目标路径"; cell.detailTextLabel.text = sa_pref_str(kPrefCustom, @"(未设置)"); }
            if (row == 1) { cell.textLabel.text = @"卡 1 原指向记录"; cell.detailTextLabel.text = sa_pref_str(kPrefOrig1, @"(未记录，如 45412)"); }
            if (row == 2) { cell.textLabel.text = @"卡 2 原指向记录"; cell.detailTextLabel.text = sa_pref_str(kPrefOrig2, @"(未记录)"); }
            if (row == 3) { cell.textLabel.text = @"APN 记录"; cell.detailTextLabel.text = sa_pref_str(kPrefAPN, @"cmhk"); }
            if (row == 4) { cell.textLabel.text = @"备份后缀"; cell.detailTextLabel.text = sa_backup_suffix(); }
            if (row == 5) { cell.textLabel.text = @"手动改链接指向"; cell.detailTextLabel.text = @"把所选卡槽直接改到当前目标（保留备份）"; }
            if (row == 6) { cell.textLabel.text = @"锁定 / 解锁 BundleLinks"; cell.detailTextLabel.text = self.dirMode; }
            if (row == 7) { cell.textLabel.text = @"复制 BundleLinks 路径"; cell.detailTextLabel.text = kSADir; }
            if (row == 8) {
                cell.textLabel.text = @"复制 carrier.plist 路径";
                cell.detailTextLabel.text = [sa_target_path() stringByAppendingPathComponent:@"carrier.plist"];
            }
            break;
        }
        case SASectionActions: {
            if (row == 0) { cell.textLabel.text = @"一键开启 SA 漫游"; cell.detailTextLabel.text = @"备份原链接 → 替换指向 → 锁定目录"; }
            if (row == 1) { cell.textLabel.text = @"一键还原"; cell.detailTextLabel.text = @"删除 SA 链接，备份改回原名"; }
            if (row == 2) { cell.textLabel.text = @"刷新状态"; cell.detailTextLabel.text = nil; }
            break;
        }
        case SASectionSettings: {
            NSArray *titles = @[@"蜂窝网络", @"蜂窝数据选项", @"双卡移动数据", @"个人热点",
                                @"飞行模式", @"关于本机", @"通用", @"传输或还原"];
            cell.textLabel.text = titles[(NSUInteger)row];
            cell.detailTextLabel.text = nil;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        }
        default: {
            if (row == 0) {
                cell.textLabel.text = @"作者 GitHub";
                cell.detailTextLabel.text = @"Telecom-Ltd（github.com/Telecom-Ltd）";
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            } else if (row == 1) {
                cell.textLabel.text = @"项目仓库";
                cell.detailTextLabel.text = @"github.com/Telecom-Ltd/wq-sa-roaming";
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            } else if (row == 2) {
                cell.textLabel.text = @"发行版下载";
                cell.detailTextLabel.text = @"github.com/Telecom-Ltd/wq-sa-roaming/releases";
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            } else if (row == 3) {
                cell.textLabel.text = @"上游项目";
                cell.detailTextLabel.text = @"WQ Files by kolbicz（github.com/kolbicz/WQFiles）";
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            } else if (row == 4) {
                cell.textLabel.text = @"开源许可";
                cell.detailTextLabel.text = @"GPL-3.0-or-later；worse_query by forcequit，hotd0g by lost";
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            } else {
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
                cell.textLabel.text = @"先把要开启 SA 的卡设为上网卡。一键开启会先把原链接备份为 .bak，绝不删除；"
                    @"重启后到蜂窝设置确认 5G / 独立 5G，APN 应仍为记录值。系统更新、换卡后可能被还原，重做一遍即可。"
                    @"只在自己的手机上操作。";
                cell.detailTextLabel.text = nil;
            }
            break;
        }
    }
    return cell;
}

#pragma mark Actions

- (void)lockSwitchChanged:(UISwitch *)sw
{
    [sa_defaults() setBool:sw.on forKey:kPrefLock];
}

- (void)chooseTitle:(NSString *)title options:(NSArray<NSString *> *)options
            current:(NSInteger)current handler:(void (^)(NSInteger))handler
{
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [options enumerateObjectsUsingBlock:^(NSString *opt, NSUInteger idx, BOOL *stop) {
        (void)stop;
        NSString *label = ((NSInteger)idx == current) ? [@"✓ " stringByAppendingString:opt] : opt;
        [sheet addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *a) { (void)a; handler((NSInteger)idx); }]];
    }];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds),
                                                                CGRectGetMidY(self.view.bounds), 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)editTitle:(NSString *)title key:(NSString *)key placeholder:(NSString *)placeholder
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = [sa_defaults() stringForKey:key];
        tf.placeholder = placeholder;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a;
        NSString *v = [alert.textFields.firstObject.text
                       stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (v.length) [sa_defaults() setObject:v forKey:key];
        else [sa_defaults() removeObjectForKey:key];
        [weakSelf.tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmTitle:(NSString *)title message:(NSString *)message handler:(void (^)(void))handler
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *a) { (void)a; handler(); }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (BOOL)validateBeforeApply
{
    if (sa_pref_int(kPrefModem) == 0 && ![sa_target_path() isEqualToString:kSANonPublic]) {
        wq_alert(self, @"高通基带必须用 NonPublicNetwork", @"请把替换目标改回 NonPublicNetwork 再操作。");
        return NO;
    }
    return YES;
}

- (void)runApply
{
    if (![self validateBeforeApply]) return;
    NSArray<NSString *> *files = sa_files_for_slot(sa_pref_int(kPrefSlot));
    NSString *target = sa_target_path();
    BOOL lock = [sa_defaults() boolForKey:kPrefLock];
    NSString *msg = [NSString stringWithFormat:@"将 %@ 的 %@ 指向\n%@\n原链接会先备份为 %@。完成后请重启手机。",
                     [self slotLabel], [files componentsJoinedByString:@"、"], target, sa_backup_suffix()];
    __weak typeof(self) weakSelf = self;
    [self confirmTitle:@"开启 SA 漫游？" message:msg handler:^{
        dispatch_async(wq_io(), ^{
            NSMutableString *log = [NSMutableString string];
            NSString *err = nil;
            BOOL ok = sa_apply(files, target, lock, log, &err);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (ok) wq_alert(weakSelf, @"已替换，重启后生效", log);
                else wq_alert(weakSelf, @"替换失败", err ?: log);
                [weakSelf refreshStatus];
            });
        });
    }];
}

- (void)runRestore
{
    NSArray<NSString *> *files = sa_files_for_slot(sa_pref_int(kPrefSlot));
    __weak typeof(self) weakSelf = self;
    [self confirmTitle:@"还原？" message:@"删除 SA 链接，把备份改回原名。完成后请重启手机。" handler:^{
        dispatch_async(wq_io(), ^{
            NSMutableString *log = [NSMutableString string];
            NSString *err = nil;
            BOOL ok = sa_restore(files, log, &err);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (ok) wq_alert(weakSelf, @"已还原，重启后生效", log);
                else wq_alert(weakSelf, @"还原失败", err ?: log);
                [weakSelf refreshStatus];
            });
        });
    }];
}

- (void)openSettingsRow:(NSInteger)row
{
    NSArray<NSArray<NSString *> *> *links = @[
        @[@"MOBILE_DATA_SETTINGS_ID", @""], @[@"MOBILE_DATA_SETTINGS_ID", @"CELLULAR_DATA_OPTIONS"],
        @[@"MOBILE_DATA_SETTINGS_ID", @"MOBILE_DATA_SETTINGS"], @[@"INTERNET_TETHERING", @""],
        @[@"AIRPLANE_MODE", @""], @[@"General", @"About"], @[@"General", @""], @[@"General", @"Reset"]
    ];
    NSArray<NSString *> *link = links[(NSUInteger)row];
    NSString *scheme = sa_pref_str(kPrefScheme, @"prefs");
    NSString *other = [scheme isEqualToString:@"prefs"] ? @"App-Prefs" : @"prefs";
    for (NSString *s in @[scheme, other]) {
        NSMutableString *u = [NSMutableString stringWithFormat:@"%@:root=%@", s, link[0]];
        if (link[1].length) [u appendFormat:@"&path=%@", link[1]];
        NSURL *url = [NSURL URLWithString:u];
        if (url && [UIApplication.sharedApplication canOpenURL:url]) {
            [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
            return;
        }
    }
    wq_alert(self, @"跳转失败", @"这个入口在当前 iOS 上无响应，请手动进系统设置，或在选项里切换跳转方式。");
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger row = indexPath.row;
    __weak typeof(self) weakSelf = self;
    switch (indexPath.section) {
        case SASectionOptions: {
            if (row == 0) {
                [self chooseTitle:@"卡槽" options:@[@"卡 1", @"卡 2", @"双卡"]
                          current:sa_pref_int(kPrefSlot) handler:^(NSInteger i) {
                    [sa_defaults() setInteger:i forKey:kPrefSlot];
                    [weakSelf.tableView reloadData];
                }];
            } else if (row == 1) {
                [self chooseTitle:@"基带" options:@[@"高通基带", @"苹果基带"]
                          current:sa_pref_int(kPrefModem) handler:^(NSInteger i) {
                    [sa_defaults() setInteger:i forKey:kPrefModem];
                    if (i == 0) [sa_defaults() setInteger:0 forKey:kPrefTarget];
                    [weakSelf.tableView reloadData];
                }];
            } else if (row == 2) {
                [self chooseTitle:@"替换目标"
                          options:@[@"NonPublicNetwork（推荐）", @"CMCC 46000", @"自定义路径"]
                          current:sa_pref_int(kPrefTarget) handler:^(NSInteger i) {
                    if (sa_pref_int(kPrefModem) == 0 && i != 0) {
                        wq_alert(weakSelf, @"高通基带必须用 NonPublicNetwork", nil);
                        return;
                    }
                    [sa_defaults() setInteger:i forKey:kPrefTarget];
                    [weakSelf.tableView reloadData];
                }];
            } else if (row == 4) {
                NSInteger cur = [sa_pref_str(kPrefScheme, @"prefs") isEqualToString:@"prefs"] ? 0 : 1;
                [self chooseTitle:@"跳转方式" options:@[@"prefs:", @"App-Prefs:"] current:cur
                          handler:^(NSInteger i) {
                    [sa_defaults() setObject:(i == 0 ? @"prefs" : @"App-Prefs") forKey:kPrefScheme];
                    [weakSelf.tableView reloadData];
                }];
            }
            break;
        }
        case SASectionData: {
            if (row == 0) [self editTitle:@"自定义目标路径" key:kPrefCustom
                              placeholder:@"/System/Library/Carrier Bundles/iPhone/…"];
            else if (row == 1) [self editTitle:@"卡 1 原指向记录" key:kPrefOrig1 placeholder:@"如 45412"];
            else if (row == 2) [self editTitle:@"卡 2 原指向记录" key:kPrefOrig2 placeholder:@"如 45502"];
            else if (row == 3) [self editTitle:@"APN 记录" key:kPrefAPN placeholder:@"cmhk"];
            else if (row == 4) [self editTitle:@"备份后缀" key:kPrefSuffix placeholder:@".bak"];
            else if (row == 5) [self runApply];
            else if (row == 6) {
                [self chooseTitle:@"BundleLinks 权限" options:@[@"锁定写入", @"解锁写入"] current:-1
                          handler:^(NSInteger i) {
                    dispatch_async(wq_io(), ^{
                        NSString *err = nil;
                        BOOL ok = sa_set_locked(i == 0, &err);
                        dispatch_async(dispatch_get_main_queue(), ^{
                            wq_alert(weakSelf, ok ? (i == 0 ? @"已锁定" : @"已解锁") : @"修改权限失败", err);
                            [weakSelf refreshStatus];
                        });
                    });
                }];
            } else if (row == 7) {
                UIPasteboard.generalPasteboard.string = kSADir;
                wq_alert(self, @"已复制", kSADir);
            } else if (row == 8) {
                NSString *p = [sa_target_path() stringByAppendingPathComponent:@"carrier.plist"];
                UIPasteboard.generalPasteboard.string = p;
                wq_alert(self, @"已复制", [p stringByAppendingString:
                    @"\n系统分区只读，carrier.plist 只能查看；APN 在系统设置里核对，不要改。"]);
            }
            break;
        }
        case SASectionActions: {
            if (row == 0) [self runApply];
            else if (row == 1) [self runRestore];
            else [self refreshStatus];
            break;
        }
        case SASectionSettings: {
            [self openSettingsRow:row];
            break;
        }
        case SASectionAbout: {
            NSArray<NSString *> *urls = @[
                @"https://github.com/Telecom-Ltd",
                @"https://github.com/Telecom-Ltd/wq-sa-roaming",
                @"https://github.com/Telecom-Ltd/wq-sa-roaming/releases",
                @"https://github.com/kolbicz/WQFiles",
                @"https://github.com/Telecom-Ltd/wq-sa-roaming/blob/main/NOTICE.md",
            ];
            if (row >= 0 && row < (NSInteger)urls.count) {
                NSURL *url = [NSURL URLWithString:urls[(NSUInteger)row]];
                if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
            }
            break;
        }
        default: break;
    }
}

@end

UIViewController *wq_sa_controller(void)
{
    return [[WQSATableController alloc] init];
}

#pragma mark - Self-registration (tab, or a floating entry as fallback)

@interface WQSAInstaller : NSObject
@end

@implementation WQSAInstaller

+ (void)load
{
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(appLaunched:)
                                                 name:UIApplicationDidFinishLaunchingNotification
                                               object:nil];
}

+ (UIWindow *_Nullable)keyWindow
{
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) return w;
        }
    }
    return nil;
}

+ (void)appLaunched:(NSNotification *)note
{
    (void)note;
    for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                      (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self install]; });
    }
}

+ (void)install
{
    UIWindow *window = [self keyWindow];
    UIViewController *root = window.rootViewController;
    if (!root) return;
    if ([root isKindOfClass:UITabBarController.class]) {
        UITabBarController *tabs = (UITabBarController *)root;
        for (UIViewController *vc in tabs.viewControllers) {
            if ([vc.title isEqualToString:@"SA漫游"] ||
                [vc.tabBarItem.title isEqualToString:@"SA漫游"]) return;
        }
        UINavigationController *nav =
            [[UINavigationController alloc] initWithRootViewController:wq_sa_controller()];
        nav.title = @"SA漫游";
        nav.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"SA漫游"
                                                       image:[UIImage systemImageNamed:@"antenna.radiowaves.left.and.right"]
                                                         tag:0x5341];
        tabs.viewControllers = [tabs.viewControllers arrayByAddingObject:nav];
        return;
    }
    if ([window viewWithTag:0x5341]) return;
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.tag = 0x5341;
    [button setTitle:@"SA漫游" forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    button.backgroundColor = UIColor.systemBlueColor;
    [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    button.layer.cornerRadius = 18;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button addTarget:self action:@selector(openFloating) forControlEvents:UIControlEventTouchUpInside];
    [window addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [button.trailingAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.trailingAnchor constant:-16],
        [button.bottomAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.bottomAnchor constant:-84],
        [button.widthAnchor constraintEqualToConstant:84],
        [button.heightAnchor constraintEqualToConstant:36],
    ]];
}

+ (void)openFloating
{
    UIViewController *root = [self keyWindow].rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    UINavigationController *nav =
        [[UINavigationController alloc] initWithRootViewController:wq_sa_controller()];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    nav.topViewController.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                      target:self action:@selector(closeFloating)];
    [root presentViewController:nav animated:YES completion:nil];
}

+ (void)closeFloating
{
    UIViewController *root = [self keyWindow].rootViewController;
    [root.presentedViewController dismissViewControllerAnimated:YES completion:nil];
}

@end

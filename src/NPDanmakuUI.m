//
//  NPDanmakuUI.m
//  Toast / 三击菜单 / 设置页 / 搜索页
//

#import "NPDanmaku.h"
#import <objc/runtime.h>

#pragma mark - 窗口与顶层控制器

static UIWindow * _Nullable NPKeyWindow(void) {
    NSArray<UIScene *> *scenes = [UIApplication sharedApplication].connectedScenes.allObjects;
    for (UIScene *scene in scenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) return w;
        }
    }
    if ([UIApplication sharedApplication].keyWindow) return [UIApplication sharedApplication].keyWindow;
    for (UIScene *scene in scenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        if (((UIWindowScene *)scene).windows.firstObject) return ((UIWindowScene *)scene).windows.firstObject;
    }
    return nil;
}

static UIViewController * _Nullable NPVisibleVC(UIViewController * _Nullable vc) {
    if (!vc) return nil;
    for (int i = 0; i < 8; i++) {
        UIViewController *next = nil;
        if (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) {
            next = vc.presentedViewController;
        } else if ([vc isKindOfClass:[UINavigationController class]]) {
            next = ((UINavigationController *)vc).topViewController;
        } else if ([vc isKindOfClass:[UITabBarController class]]) {
            next = ((UITabBarController *)vc).selectedViewController;
        }
        if (!next || next == vc) break;
        vc = next;
    }
    return vc;
}

UIViewController * _Nullable NPDanmakuTopViewController(void) {
    UIWindow *win = NPKeyWindow();
    return NPVisibleVC(win.rootViewController);
}

/// 延迟一点再弹出，避开 actionSheet / alert 正在消失的时机
static void NPDanmakuPresentViewController(UIViewController *vc) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *top = NPDanmakuTopViewController();
        if (!top) return;
        if (top.presentedViewController && !top.presentedViewController.isBeingDismissed) return;
        [top presentViewController:vc animated:YES completion:nil];
    });
}

#pragma mark - Toast

void NPDanmakuShowToast(NSString *text) {
    if (!text.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        static UILabel *sToast = nil;
        if (sToast && sToast.superview) [sToast removeFromSuperview];
        sToast = nil;

        UIWindow *win = NPKeyWindow();
        if (!win) return;

        UILabel *label = [[UILabel alloc] init];
        label.text = text;
        label.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        label.textColor = [UIColor whiteColor];
        label.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.78];
        label.textAlignment = NSTextAlignmentCenter;
        label.numberOfLines = 0;
        label.layer.cornerRadius = 9.0;
        label.layer.masksToBounds = YES;

        CGFloat maxW = win.bounds.size.width - 60.0;
        CGRect rect = [text boundingRectWithSize:CGSizeMake(maxW, 200.0)
                                         options:NSStringDrawingUsesLineFragmentOrigin
                                      attributes:@{NSFontAttributeName: label.font}
                                         context:nil];
        CGFloat w = MIN(maxW, ceil(rect.size.width) + 28.0);
        CGFloat h = ceil(rect.size.height) + 18.0;
        CGFloat safeBottom = win.safeAreaInsets.bottom;
        label.frame = CGRectMake((win.bounds.size.width - w) * 0.5,
                                 win.bounds.size.height - safeBottom - h - 110.0,
                                 w, h);
        label.alpha = 0.0;
        [win addSubview:label];
        sToast = label;

        [UIView animateWithDuration:0.18 animations:^{
            label.alpha = 1.0;
        }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (sToast != label) return;
            [UIView animateWithDuration:0.3 animations:^{
                label.alpha = 0.0;
            } completion:^(BOOL finished) {
                [label removeFromSuperview];
                if (sToast == label) sToast = nil;
            }];
        });
    });
}

#pragma mark - 设置页

@interface NPDanmakuSettingsViewController : UIViewController
@end

@implementation NPDanmakuSettingsViewController {
    UIScrollView *_scrollView;
    UIStackView *_stack;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"弹幕设置";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                          target:self
                                                                                          action:@selector(onDone)];

    _scrollView = [[UIScrollView alloc] init];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:_scrollView];

    _stack = [[UIStackView alloc] init];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = 16.0;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    [_scrollView addSubview:_stack];

    [NSLayoutConstraint activateConstraints:@[
        [_scrollView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [_scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [_stack.topAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.topAnchor constant:16.0],
        [_stack.bottomAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.bottomAnchor constant:-28.0],
        [_stack.leadingAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.leadingAnchor constant:18.0],
        [_stack.trailingAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.trailingAnchor constant:-18.0],
    ]];

    [self buildRows];
}

- (void)onDone {
    [self.view endEditing:YES];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (UILabel *)titleLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
    l.textColor = [UIColor labelColor];
    return l;
}

- (UILabel *)valueLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightRegular];
    l.textColor = [UIColor secondaryLabelColor];
    l.textAlignment = NSTextAlignmentRight;
    return l;
}

- (UIView *)switchBoxWithTitle:(NSString *)title on:(BOOL)on action:(SEL)action {
    UIView *box = [[UIView alloc] init];
    box.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    box.layer.cornerRadius = 10.0;
    UILabel *label = [self titleLabel:title];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.numberOfLines = 0;
    UISwitch *sw = [[UISwitch alloc] init];
    sw.translatesAutoresizingMaskIntoConstraints = NO;
    sw.on = on;
    [sw addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [box addSubview:label];
    [box addSubview:sw];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16.0],
        [label.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
        [label.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-8.0],
        [sw.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16.0],
        [sw.topAnchor constraintEqualToAnchor:box.topAnchor constant:8.0],
        [sw.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-8.0],
    ]];
    return box;
}

- (UIView *)sliderRowTitle:(NSString *)title min:(float)min max:(float)max step:(float)step value:(float)value
                continuous:(BOOL)continuous format:(NSString *(^)(float v))format onChange:(void (^)(float v))onChange {
    UIView *container = [[UIView alloc] init];
    UILabel *titleL = [self titleLabel:title];
    UILabel *valueL = [self valueLabel:format(value)];
    titleL.translatesAutoresizingMaskIntoConstraints = NO;
    valueL.translatesAutoresizingMaskIntoConstraints = NO;
    UISlider *slider = [[UISlider alloc] init];
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    slider.minimumValue = min;
    slider.maximumValue = max;
    slider.value = value;
    slider.continuous = YES; // 拖动时数字实时跟随；重排类参数用下面的防抖延迟应用

    __weak UILabel *weakValue = valueL;
    __weak UISlider *weakSlider = slider;
    void (^apply)(void) = ^{
        UISlider *ss = weakSlider;
        if (!ss) return;
        float v = ss.value;
        if (step > 0.0001f) {
            v = roundf(v / step) * step;
            if (fabs(v - ss.value) > 0.001f) ss.value = v;
        }
        weakValue.text = format(v); // 数字先跟着滑块走
        if (continuous) {
            onChange(v);
            return;
        }
        NSInteger gen = [objc_getAssociatedObject(ss, "np_slider_gen") integerValue] + 1;
        objc_setAssociatedObject(ss, "np_slider_gen", @(gen), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak UISlider *ws = ss;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UISlider *s2 = ws;
            if (!s2) return;
            if ([objc_getAssociatedObject(s2, "np_slider_gen") integerValue] != gen) return;
            onChange(v);
        });
    };

    [container addSubview:titleL];
    [container addSubview:valueL];
    [container addSubview:slider];
    [NSLayoutConstraint activateConstraints:@[
        [titleL.topAnchor constraintEqualToAnchor:container.topAnchor constant:8.0],
        [titleL.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:16.0],
        [valueL.centerYAnchor constraintEqualToAnchor:titleL.centerYAnchor],
        [valueL.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-16.0],
        [valueL.leadingAnchor constraintGreaterThanOrEqualToAnchor:titleL.trailingAnchor constant:8.0],
        [slider.topAnchor constraintEqualToAnchor:titleL.bottomAnchor constant:6.0],
        [slider.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:12.0],
        [slider.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-12.0],
        [slider.bottomAnchor constraintEqualToAnchor:container.bottomAnchor constant:-6.0],
    ]];

    if (@available(iOS 14.0, *)) {
        UIAction *action = [UIAction actionWithHandler:^(__kindof UIAction *a) {
            apply();
        }];
        [slider addAction:action forControlEvents:UIControlEventValueChanged];
    } else {
        [slider addTarget:self action:@selector(onLegacySlider:) forControlEvents:UIControlEventValueChanged];
        objc_setAssociatedObject(slider, "np_apply", apply, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    (void)apply;

    container.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    container.layer.cornerRadius = 10.0;
    return container;
}

- (void)onLegacySlider:(UISlider *)slider {
    void (^apply)(void) = objc_getAssociatedObject(slider, "np_apply");
    if (apply) apply();
}

- (void)buildRows {
    NPDanmakuSettings *st = [NPDanmakuSettings shared];

    // 启用开关
    UIView *enableBox = [[UIView alloc] init];
    enableBox.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    enableBox.layer.cornerRadius = 10.0;
    UILabel *enableLabel = [self titleLabel:@"启用弹幕"];
    enableLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UISwitch *enableSwitch = [[UISwitch alloc] init];
    enableSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    enableSwitch.on = st.enabled;
    [enableSwitch addTarget:self action:@selector(onEnableSwitch:) forControlEvents:UIControlEventValueChanged];
    [enableBox addSubview:enableLabel];
    [enableBox addSubview:enableSwitch];
    [NSLayoutConstraint activateConstraints:@[
        [enableLabel.leadingAnchor constraintEqualToAnchor:enableBox.leadingAnchor constant:16.0],
        [enableLabel.centerYAnchor constraintEqualToAnchor:enableBox.centerYAnchor],
        [enableSwitch.trailingAnchor constraintEqualToAnchor:enableBox.trailingAnchor constant:-16.0],
        [enableSwitch.topAnchor constraintEqualToAnchor:enableBox.topAnchor constant:8.0],
        [enableSwitch.bottomAnchor constraintEqualToAnchor:enableBox.bottomAnchor constant:-8.0],
    ]];
    [_stack addArrangedSubview:enableBox];

    // 不透明度
    [_stack addArrangedSubview:[self sliderRowTitle:@"不透明度" min:0.2f max:1.0f step:0.01f value:(float)st.opacity
        continuous:YES format:^NSString *(float v) { return [NSString stringWithFormat:@"%d%%", (int)roundf(v * 100.0f)]; }
        onChange:^(float v) { [NPDanmakuSettings shared].opacity = v; }]];

    // 字号
    [_stack addArrangedSubview:[self sliderRowTitle:@"字号" min:0.6f max:1.8f step:0.05f value:(float)st.fontScale
        continuous:NO format:^NSString *(float v) { return [NSString stringWithFormat:@"%.2fx", v]; }
        onChange:^(float v) { [NPDanmakuSettings shared].fontScale = v; }]];

    // 速度
    [_stack addArrangedSubview:[self sliderRowTitle:@"弹幕速度" min:0.5f max:2.0f step:0.05f value:(float)st.speed
        continuous:NO format:^NSString *(float v) { return [NSString stringWithFormat:@"%.2fx", v]; }
        onChange:^(float v) { [NPDanmakuSettings shared].speed = v; }]];

    // 显示区域
    [_stack addArrangedSubview:[self sliderRowTitle:@"显示区域（占画面高度）" min:0.25f max:1.0f step:0.25f value:(float)st.areaRatio
        continuous:NO format:^NSString *(float v) { return [NSString stringWithFormat:@"%d%%", (int)roundf(v * 100.0f)]; }
        onChange:^(float v) { [NPDanmakuSettings shared].areaRatio = v; }]];

    // 时间偏移
    [_stack addArrangedSubview:[self sliderRowTitle:@"时间偏移" min:-5.0f max:5.0f step:0.5f value:(float)st.timeOffset
        continuous:YES format:^NSString *(float v) { return [NSString stringWithFormat:@"%+.1fs", v]; }
        onChange:^(float v) { [NPDanmakuSettings shared].timeOffset = v; }]];

    // 弹幕防遮挡
    [_stack addArrangedSubview:[self switchBoxWithTitle:@"弹幕防遮挡（避开底部字幕/控制区 + 中央人脸区域）"
                                                    on:st.antiOcclusion
                                                action:@selector(onAntiOcclusionSwitch:)]];

    // 公开弹幕源独立开关
    UILabel *sourceSection = [self titleLabel:@"公开弹幕源（无需注册 / 审核）"];
    sourceSection.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    sourceSection.textColor = [UIColor secondaryLabelColor];
    [_stack addArrangedSubview:sourceSection];
    [_stack addArrangedSubview:[self switchBoxWithTitle:@"启用 B站弹幕源" on:st.bilibiliEnabled action:@selector(onBiliSwitch:)]];
    [_stack addArrangedSubview:[self switchBoxWithTitle:@"启用腾讯视频弹幕源" on:st.tencentEnabled action:@selector(onTencentSwitch:)]];

    // 弹弹play 凭证
    UILabel *section = [self titleLabel:@"弹弹play 开放平台（可选，填写后优先使用）"];
    section.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    section.textColor = [UIColor secondaryLabelColor];
    [_stack addArrangedSubview:section];

    UIView *credBox = [[UIView alloc] init];
    credBox.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    credBox.layer.cornerRadius = 10.0;
    UITextField *appIdField = [self credentialFieldWithPlaceholder:@"AppId" text:st.appId];
    UITextField *secretField = [self credentialFieldWithPlaceholder:@"AppSecret" text:st.appSecret];
    appIdField.translatesAutoresizingMaskIntoConstraints = NO;
    secretField.translatesAutoresizingMaskIntoConstraints = NO;
    [credBox addSubview:appIdField];
    [credBox addSubview:secretField];
    [NSLayoutConstraint activateConstraints:@[
        [appIdField.topAnchor constraintEqualToAnchor:credBox.topAnchor constant:10.0],
        [appIdField.leadingAnchor constraintEqualToAnchor:credBox.leadingAnchor constant:16.0],
        [appIdField.trailingAnchor constraintEqualToAnchor:credBox.trailingAnchor constant:-16.0],
        [appIdField.heightAnchor constraintEqualToConstant:32.0],
        [secretField.topAnchor constraintEqualToAnchor:appIdField.bottomAnchor constant:10.0],
        [secretField.leadingAnchor constraintEqualToAnchor:credBox.leadingAnchor constant:16.0],
        [secretField.trailingAnchor constraintEqualToAnchor:credBox.trailingAnchor constant:-16.0],
        [secretField.heightAnchor constraintEqualToConstant:32.0],
        [secretField.bottomAnchor constraintEqualToAnchor:credBox.bottomAnchor constant:-10.0],
    ]];
    [_stack addArrangedSubview:credBox];

    // 自动匹配开关
    UIView *autoBox = [[UIView alloc] init];
    autoBox.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    autoBox.layer.cornerRadius = 10.0;
    UILabel *autoLabel = [self titleLabel:@"打开视频时自动匹配弹幕"];
    autoLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UISwitch *autoSwitch = [[UISwitch alloc] init];
    autoSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    autoSwitch.on = st.autoMatch;
    [autoSwitch addTarget:self action:@selector(onAutoSwitch:) forControlEvents:UIControlEventValueChanged];
    [autoBox addSubview:autoLabel];
    [autoBox addSubview:autoSwitch];
    [NSLayoutConstraint activateConstraints:@[
        [autoLabel.leadingAnchor constraintEqualToAnchor:autoBox.leadingAnchor constant:16.0],
        [autoLabel.centerYAnchor constraintEqualToAnchor:autoBox.centerYAnchor],
        [autoSwitch.trailingAnchor constraintEqualToAnchor:autoBox.trailingAnchor constant:-16.0],
        [autoSwitch.topAnchor constraintEqualToAnchor:autoBox.topAnchor constant:8.0],
        [autoSwitch.bottomAnchor constraintEqualToAnchor:autoBox.bottomAnchor constant:-8.0],
    ]];
    [_stack addArrangedSubview:autoBox];

    // 说明
    UILabel *note = [[UILabel alloc] init];
    note.numberOfLines = 0;
    note.font = [UIFont systemFontOfSize:12.0];
    note.textColor = [UIColor secondaryLabelColor];
    note.text = @"· 本地弹幕：把与视频同名的 .xml 或 .json 弹幕文件放到「文件」App 中 nPlayer/Documents/Danmaku/ 目录（或视频所在目录），打开视频会自动加载。\n"
                @"· 在线弹幕：B站 / 腾讯视频公开弹幕源可分别开关（默认都开，B站没有时回退腾讯视频，无需注册）；填写弹弹play AppId / AppSecret 后优先使用弹弹play。\n"
                @"· 弹幕防遮挡：开启后底部约 22% 留空避开字幕/控制条，弹幕经过画面中央人脸区域时会自动隐藏。\n"
                @"· 在播放界面三击屏幕可随时打开弹幕菜单。";
    [_stack addArrangedSubview:note];

    // 恢复默认
    UIButton *resetBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [resetBtn setTitle:@"恢复默认设置" forState:UIControlStateNormal];
    resetBtn.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
    resetBtn.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    resetBtn.layer.cornerRadius = 10.0;
    resetBtn.contentEdgeInsets = UIEdgeInsetsMake(12, 0, 12, 0);
    [resetBtn addTarget:self action:@selector(onReset) forControlEvents:UIControlEventTouchUpInside];
    [_stack addArrangedSubview:resetBtn];
}

- (UITextField *)credentialFieldWithPlaceholder:(NSString *)placeholder text:(NSString *)text {
    UITextField *tf = [[UITextField alloc] init];
    tf.placeholder = placeholder;
    tf.text = text;
    tf.font = [UIFont systemFontOfSize:14.0];
    tf.textColor = [UIColor labelColor];
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.borderStyle = UITextBorderStyleRoundedRect;
    [tf addTarget:self action:@selector(onCredentialChanged:) forControlEvents:UIControlEventEditingChanged];
    return tf;
}

- (void)onCredentialChanged:(UITextField *)tf {
    NPDanmakuSettings *st = [NPDanmakuSettings shared];
    if ([tf.placeholder isEqualToString:@"AppId"]) st.appId = tf.text ?: @"";
    else st.appSecret = tf.text ?: @"";
}

- (void)onEnableSwitch:(UISwitch *)sw {
    [NPDanmakuSettings shared].enabled = sw.on;
}

- (void)onAutoSwitch:(UISwitch *)sw {
    [NPDanmakuSettings shared].autoMatch = sw.on;
}

- (void)onAntiOcclusionSwitch:(UISwitch *)sw {
    [NPDanmakuSettings shared].antiOcclusion = sw.on;
}

- (void)onBiliSwitch:(UISwitch *)sw {
    [NPDanmakuSettings shared].bilibiliEnabled = sw.on;
}

- (void)onTencentSwitch:(UISwitch *)sw {
    [NPDanmakuSettings shared].tencentEnabled = sw.on;
}

- (void)onReset {
    [[NPDanmakuSettings shared] resetToDefaults];
    [self dismissViewControllerAnimated:YES completion:nil];
    NPDanmakuShowToast(@"已恢复默认设置");
}

@end

static void NPDanmakuPresentSettings(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NPDanmakuSettingsViewController *vc = [[NPDanmakuSettingsViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationFormSheet;
        NPDanmakuPresentViewController(nav);
    });
}

#pragma mark - 搜索页

@interface NPDanmakuSearchViewController : UITableViewController
@end

@implementation NPDanmakuSearchViewController {
    NSArray<NSDictionary *> *_results;
    void (^_selection)(NSDictionary *result);
}

- (instancetype)initWithResults:(NSArray<NSDictionary *> *)results selection:(void (^)(NSDictionary *result))selection {
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _results = [results copy];
        _selection = [selection copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [NSString stringWithFormat:@"选择弹幕（%lu）", (unsigned long)_results.count];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                                                          target:self
                                                                                          action:@selector(onCancel)];
    self.tableView.rowHeight = 62.0;
    self.tableView.tableFooterView = [[UIView alloc] init];
}

- (void)onCancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_results.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellId = @"np_danmaku_result_cell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellId];
    }
    NSDictionary *r = _results[(NSUInteger)indexPath.row];
    cell.textLabel.text = r[@"animeTitle"] ?: @"";
    cell.textLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
    cell.detailTextLabel.text = r[@"episodeTitle"] ?: @"";
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *r = _results[(NSUInteger)indexPath.row];
    void (^sel)(NSDictionary *) = _selection;
    [self dismissViewControllerAnimated:YES completion:^{
        if (sel) sel(r);
    }];
}

@end

#pragma mark - 三击菜单

static void NPDanmakuPromptSearch(NPDanmakuOverlayView *overlay) {
    NSString *defaultKeyword = [overlay.videoName stringByDeletingPathExtension];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"搜索弹幕"
                                                                   message:@"输入番剧 / 剧集名称（未配置弹弹play时使用B站 / 腾讯视频公开源）"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = defaultKeyword;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    [alert addAction:[UIAlertAction actionWithTitle:@"搜索" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *kw = alert.textFields.firstObject.text ?: @"";
        NPDanmakuShowToast(@"正在搜索…");
        [[NPDanmakuLoader shared] searchEpisodes:kw completion:^(NSArray<NSDictionary *> *results, NSString *err) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (err) { NPDanmakuShowToast([NSString stringWithFormat:@"搜索失败：%@", err]); return; }
                if (!results.count) { NPDanmakuShowToast(@"没有找到相关番剧"); return; }
                NPDanmakuSearchViewController *vc = [[NPDanmakuSearchViewController alloc] initWithResults:results selection:^(NSDictionary *r) {
                    [[NPDanmakuLoader shared] loadSearchResult:r overlay:weakOverlay];
                }];
                UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
                NPDanmakuPresentViewController(nav);
            });
        }];
    }]];
    NPDanmakuPresentViewController(alert);
}

void NPDanmakuShowMenu(NPDanmakuOverlayView *overlay) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = NPDanmakuTopViewController();
        if (!top) return;
        NPDanmakuSettings *st = [NPDanmakuSettings shared];

        UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"弹幕"
                                                                       message:nil
                                                                preferredStyle:UIAlertControllerStyleActionSheet];
        __weak NPDanmakuOverlayView *weakOverlay = overlay;

        [sheet addAction:[UIAlertAction actionWithTitle:(st.enabled ? @"关闭弹幕" : @"开启弹幕")
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *a) {
            NPDanmakuSettings *s = [NPDanmakuSettings shared];
            s.enabled = !s.enabled;
            NPDanmakuShowToast(s.enabled ? @"弹幕已开启" : @"弹幕已关闭");
            [weakOverlay reloadSettings];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"搜索弹幕…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            NPDanmakuPromptSearch(weakOverlay);
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"重新匹配当前视频" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            NPDanmakuOverlayView *ov = weakOverlay;
            if (ov) [[NPDanmakuLoader shared] loadForOverlay:ov forceOnline:YES];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"弹幕设置…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            NPDanmakuPresentSettings();
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];

        UIPopoverPresentationController *pop = sheet.popoverPresentationController;
        if (pop) {
            pop.sourceView = overlay;
            pop.sourceRect = CGRectMake(overlay.bounds.size.width * 0.5, overlay.bounds.size.height * 0.5, 1.0, 1.0);
            pop.permittedArrowDirections = 0;
        }
        [top presentViewController:sheet animated:YES completion:nil];
    });
}
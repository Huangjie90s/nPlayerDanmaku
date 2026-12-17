//
//  NPDanmakuOverlay.m
//  弹幕渲染层：按播放时间计算位置，支持暂停/拖动/倍速自动同步
//

#import "NPDanmaku.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>


@interface NSObject (NPDanmakuPlayer)
- (double)currentPlaybackTime;
- (double)duration;
- (NSInteger)playbackState;
- (id)playerItem;
@end

@interface NPDanmakuOverlayView ()
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, UILabel *> *visibleLabels;
@property (nonatomic, strong) NSMutableArray<UILabel *> *reusableLabels;
@property (nonatomic, strong) UIFont *dFont;
@property (nonatomic, assign) CGFloat laneHeight;
@property (nonatomic, assign) NSInteger laneCount;
@property (nonatomic, assign) CGFloat layoutW;
@property (nonatomic, assign) CGFloat layoutH;
@property (nonatomic, assign) CGFloat layoutFontScale;
@property (nonatomic, assign) CGFloat layoutSpeed;
@property (nonatomic, assign) CGFloat layoutArea;
@property (nonatomic, assign) double maxDuration;
@property (nonatomic, assign) BOOL needsRelayout;
@property (nonatomic, assign) BOOL layoutAntiOcclusion;
@property (nonatomic, assign) CGFloat measuredFontScale;
@property (nonatomic, copy) NSString *sourceKind;
@property (nonatomic, assign) BOOL lastAnyPublicEnabled;
@end

@implementation NPDanmakuOverlayView

- (instancetype)initWithMediaPlayer:(id)mediaPlayer playerView:(UIView *)playerView {
    if ((self = [super initWithFrame:CGRectZero])) {
        _mediaPlayer = mediaPlayer;
        _playerView = playerView;
        _items = @[];
        _visibleLabels = [NSMutableDictionary dictionary];
        _reusableLabels = [NSMutableArray array];
        _needsRelayout = YES;
        NPDanmakuSettings *initialSettings = [NPDanmakuSettings shared];
        _lastAnyPublicEnabled = initialSettings.bilibiliEnabled || initialSettings.tencentEnabled;
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        self.clipsToBounds = YES;
        self.opaque = NO;
        self.contentMode = UIViewContentModeRedraw;
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(onSettingsChanged:)
                                                     name:NPDanmakuSettingsDidChangeNotification
                                                   object:nil];
        NPDanmakuSettings *s = [NPDanmakuSettings shared];
        self.alpha = s.opacity;
        self.hidden = !s.enabled;
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_displayLink invalidate];
    _displayLink = nil;
}

#pragma mark - 公开方法

- (void)applyItems:(NSArray<NPDanmakuItem *> *)items source:(NSString *)source {
    self.sourceKind = source ?: @"";
    self.items = items ?: @[];
    [self clearVisibleLabels];
    self.needsRelayout = YES;
    [self setNeedsLayout];
    [self reloadSettings];
}

- (void)applyItems:(NSArray<NPDanmakuItem *> *)items {
    [self applyItems:items source:self.sourceKind ?: @""];
}

- (BOOL)isSourceAllowedForSettings:(NPDanmakuSettings *)s {
    if ([self.sourceKind isEqualToString:@"bilibili"]) return s.bilibiliEnabled;
    if ([self.sourceKind isEqualToString:@"tencent"]) return s.tencentEnabled;
    if ([self.sourceKind isEqualToString:@"public"]) return s.bilibiliEnabled || s.tencentEnabled;
    return YES;
}

- (void)reloadSettings {
    NPDanmakuSettings *s = [NPDanmakuSettings shared];
    BOOL sourceAllowed = [self isSourceAllowedForSettings:s];
    BOOL anyPublicEnabled = s.bilibiliEnabled || s.tencentEnabled;
    if (anyPublicEnabled && !self.lastAnyPublicEnabled &&
        (self.videoURL || self.videoName.length) &&
        (self.items.count == 0 || !sourceAllowed)) {
        // 播放中重新打开公开源：没有弹幕就立刻自动加载
        [[NPDanmakuLoader shared] reloadForSourceEnabled:self];
    }
    self.lastAnyPublicEnabled = anyPublicEnabled;
    self.alpha = s.opacity;
    self.hidden = !s.enabled || !sourceAllowed;
    if (self.layoutFontScale != s.fontScale ||
        self.layoutSpeed != s.speed ||
        self.layoutArea != s.areaRatio ||
        self.layoutAntiOcclusion != s.antiOcclusion ||
        self.layoutW != self.bounds.size.width ||
        self.layoutH != self.bounds.size.height) {
        self.needsRelayout = YES;
        [self clearVisibleLabels];
    }
    if (s.enabled && sourceAllowed && self.items.count > 0 && self.window) {
        [self startDisplayLink];
    } else if (!s.enabled || !sourceAllowed) {
        [self stopDisplayLink];
        [self clearVisibleLabels];
    }
    if (self.needsRelayout) [self setNeedsLayout];
}

- (void)showMenu {
    NPDanmakuShowMenu(self);
}

#pragma mark - 生命周期

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window && self.items.count > 0) {
        [self startDisplayLink];
    } else {
        [self stopDisplayLink];
        [self clearVisibleLabels];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    if (size.width < 10.0 || size.height < 10.0) return;

    NPDanmakuSettings *s = [NPDanmakuSettings shared];
    if (self.needsRelayout ||
        fabs(size.width - self.layoutW) > 0.5 ||
        fabs(size.height - self.layoutH) > 0.5 ||
        fabs(s.fontScale - self.layoutFontScale) > 0.001 ||
        fabs(s.speed - self.layoutSpeed) > 0.001 ||
        fabs(s.areaRatio - self.layoutArea) > 0.001 ||
        s.antiOcclusion != self.layoutAntiOcclusion) {
        [self clearVisibleLabels];
        [self performLayoutWithSize:size];
    }
}

- (void)onSettingsChanged:(NSNotification *)note {
    [self reloadSettings];
}

#pragma mark - 显示链接

- (void)startDisplayLink {
    if (self.displayLink) return;
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(onTick)];
    link.preferredFramesPerSecond = 60;
    [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    self.displayLink = link;
}

- (void)stopDisplayLink {
    [self.displayLink invalidate];
    self.displayLink = nil;
}

#pragma mark - 布局

- (void)performLayoutWithSize:(CGSize)size {
    NPDanmakuSettings *s = [NPDanmakuSettings shared];
    CGFloat W = size.width, H = size.height;
    self.layoutW = W;
    self.layoutH = H;
    self.layoutFontScale = s.fontScale;
    self.layoutSpeed = s.speed;
    self.layoutArea = s.areaRatio;
    self.layoutAntiOcclusion = s.antiOcclusion;
    self.needsRelayout = NO;

    CGFloat fontSize = 16.0 * s.fontScale;
    if (W > 600.0) fontSize *= 1.15; // iPad 略大
    UIFont *font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightBold];
    self.dFont = font;

    CGFloat lineH = ceil(font.lineHeight) + 4.0;
    CGFloat usableH = s.antiOcclusion ? H * 0.78 : H; // 防遮挡：底部约 22% 留给字幕/控制区
    NSInteger lanes = (NSInteger)floor((usableH * s.areaRatio) / lineH);
    if (lanes < 1) lanes = 1;
    if (lanes > 48) lanes = 48;
    self.laneHeight = lineH;
    self.laneCount = lanes;

    double *scrollFree  = (double *)calloc((size_t)lanes, sizeof(double));
    double *scrollEnd   = (double *)calloc((size_t)lanes, sizeof(double));
    double *staticEnd   = (double *)calloc((size_t)lanes, sizeof(double));
    for (NSInteger i = 0; i < lanes; i++) {
        scrollFree[i] = -1e9;
        scrollEnd[i]  = -1e9;
        staticEnd[i]  = -1e9;
    }

    NSDictionary *attrs = @{NSFontAttributeName: font};
    BOOL remeasure = fabs(s.fontScale - self.measuredFontScale) > 0.001;
    self.measuredFontScale = s.fontScale;
    double gap = 10.0;
    CGFloat baseSpeed = W / 6.0;     // 1.0x：约 6 秒穿过整屏
    if (baseSpeed < 30.0) baseSpeed = 30.0;
    double maxDur = 0.0;
    double staticDur = 4.0 / MAX((double)s.speed, 0.1);

    for (NPDanmakuItem *it in self.items) {
        it.lane = -1;
        it.width = 0;
        it.duration = 0;
        it.speed = 0;
        if (it.text.length == 0) continue;

        // 字号没变时复用上次测量宽度，拖动速度/显示区域滑块时几乎零开销
        CGFloat w = it.width;
        if (remeasure || w <= 0.0) {
            w = ceil([it.text sizeWithAttributes:attrs].width) + 6.0;
            it.width = w;
        }
        double t = it.time;
        int mode = it.mode;

        if (mode == 4) {
            // 底部固定
            for (NSInteger k = 0; k < lanes; k++) {
                NSInteger L = lanes - 1 - k;
                if (t >= scrollEnd[L] && t >= staticEnd[L]) {
                    it.lane = L;
                    it.duration = staticDur;
                    staticEnd[L] = t + staticDur;
                    if (staticDur > maxDur) maxDur = staticDur;
                    break;
                }
            }
        } else if (mode == 5) {
            // 顶部固定
            for (NSInteger L = 0; L < lanes; L++) {
                if (t >= scrollEnd[L] && t >= staticEnd[L]) {
                    it.lane = L;
                    it.duration = staticDur;
                    staticEnd[L] = t + staticDur;
                    if (staticDur > maxDur) maxDur = staticDur;
                    break;
                }
            }
        } else if (mode == 1 || mode == 2 || mode == 3 || mode == 6) {
            // 滚动（6 为逆向滚动，按普通滚动处理）
            double v = (double)baseSpeed * s.speed;
            double dur = (W + w) / v;
            for (NSInteger L = 0; L < lanes; L++) {
                if (t >= scrollFree[L] && t >= staticEnd[L]) {
                    it.lane = L;
                    it.speed = v;
                    it.duration = dur;
                    scrollFree[L] = t + (w + gap) / v;
                    scrollEnd[L] = t + dur;
                    if (dur > maxDur) maxDur = dur;
                    break;
                }
            }
        }
    }

    free(scrollFree);
    free(scrollEnd);
    free(staticEnd);
    self.maxDuration = maxDur;
}

#pragma mark - 每帧渲染

- (void)onTick {
    NPDanmakuSettings *s = [NPDanmakuSettings shared];
    if (!s.enabled || self.hidden || self.items.count == 0 || ![self isSourceAllowedForSettings:s]) {
        [self clearVisibleLabels];
        return;
    }
    CGSize size = self.bounds.size;
    if (size.width < 10.0 || size.height < 10.0) return;
    if (self.superview && self.superview.subviews.lastObject != self) {
        [self.superview bringSubviewToFront:self];
    }

    if (self.needsRelayout ||
        fabs(size.width - self.layoutW) > 0.5 ||
        fabs(size.height - self.layoutH) > 0.5 ||
        s.antiOcclusion != self.layoutAntiOcclusion) {
        [self clearVisibleLabels];
        [self performLayoutWithSize:size];
    }

    double t = 0.0;
    id mp = self.mediaPlayer;
    if (!mp) {
        [self clearVisibleLabels];
        return;
    }
    t = [mp currentPlaybackTime];
    t += s.timeOffset;
    if (!isfinite(t)) return;

    NSArray<NPDanmakuItem *> *items = self.items;
    NSUInteger count = items.count;
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    CGFloat laneH = self.laneHeight;
    NSInteger lanes = self.laneCount;

    // 二分查找第一个可能仍在屏幕上的弹幕
    double lowerTime = t - self.maxDuration - 0.5;
    NSUInteger lo = 0, hi = count;
    while (lo < hi) {
        NSUInteger mid = (lo + hi) >> 1;
        if (items[mid].time < lowerTime) lo = mid + 1;
        else hi = mid;
    }

    // 防遮挡：中央人脸安全区（底部字幕区已通过 usableH 留空）
    CGRect faceZone = CGRectMake(W * 0.28, H * 0.18, W * 0.44, H * 0.47);
    BOOL avoidFace = s.antiOcclusion;

    NSMutableSet<NSNumber *> *active = [NSMutableSet set];
    for (NSUInteger i = lo; i < count; i++) {
        NPDanmakuItem *it = items[i];
        if (it.time > t) break;
        if (it.lane < 0) continue;
        double elapsed = t - it.time;
        if (elapsed < 0 || elapsed >= it.duration) continue;

        CGRect frame;
        CGFloat lh = ceil(self.dFont.lineHeight);
        if (it.mode == 4 || it.mode == 5) {
            CGFloat x = (W - it.width) * 0.5;
            CGFloat y;
            CGFloat usableH = s.antiOcclusion ? H * 0.78 : H;
            if (it.mode == 5) {
                y = it.lane * laneH + (laneH - lh) * 0.5;
            } else {
                NSInteger k = lanes - 1 - it.lane;
                y = usableH - (k + 1) * laneH + (laneH - lh) * 0.5;
            }
            frame = CGRectMake(x, y, it.width, lh);
        } else {
            CGFloat x = W - (CGFloat)elapsed * it.speed;
            if (x + it.width < 0) continue;
            CGFloat y = it.lane * laneH + (laneH - lh) * 0.5;
            frame = CGRectMake(x, y, it.width, lh);
        }

        NSNumber *key = @(i);
        [active addObject:key];
        UILabel *label = self.visibleLabels[key];
        if (!label) {
            label = [self dequeueLabel];
            [self configureLabel:label item:it];
            self.visibleLabels[key] = label;
        }
        label.frame = frame;
        label.hidden = avoidFace && CGRectIntersectsRect(frame, faceZone);
    }

    // 回收离屏弹幕
    if (self.visibleLabels.count > active.count) {
        NSArray<NSNumber *> *keys = [self.visibleLabels.allKeys copy];
        for (NSNumber *key in keys) {
            if (![active containsObject:key]) {
                UILabel *label = self.visibleLabels[key];
                [self recycleLabel:label];
                [self.visibleLabels removeObjectForKey:key];
            }
        }
    }
}

#pragma mark - Label 复用

- (UILabel *)dequeueLabel {
    UILabel *label = [self.reusableLabels lastObject];
    if (label) {
        [self.reusableLabels removeLastObject];
        if (label.superview != self) [self addSubview:label];
        label.hidden = NO;
        return label;
    }
    label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.userInteractionEnabled = NO;
    label.backgroundColor = [UIColor clearColor];
    label.numberOfLines = 1;
    label.lineBreakMode = NSLineBreakByClipping;
    label.opaque = NO;
    [self addSubview:label];
    return label;
}

- (void)recycleLabel:(UILabel *)label {
    label.hidden = YES;
    if (self.reusableLabels.count < 80) {
        [self.reusableLabels addObject:label];
    } else {
        [label removeFromSuperview];
    }
}

- (void)clearVisibleLabels {
    for (UILabel *label in self.visibleLabels.allValues) {
        [self recycleLabel:label];
    }
    [self.visibleLabels removeAllObjects];
}

- (void)configureLabel:(UILabel *)label item:(NPDanmakuItem *)item {
    label.font = self.dFont;
    label.text = item.text;
    int c = item.color;
    if (c <= 0) c = 0xFFFFFF;
    CGFloat r = ((c >> 16) & 0xFF) / 255.0;
    CGFloat g = ((c >> 8) & 0xFF) / 255.0;
    CGFloat b = (c & 0xFF) / 255.0;
    // 太暗的颜色近黑看不清，改成白色
    if (0.299 * r + 0.587 * g + 0.114 * b < 0.12) {
        r = g = b = 1.0;
    }
    label.textColor = [UIColor colorWithRed:r green:g blue:b alpha:1.0];
    label.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.9];
    label.shadowOffset = CGSizeMake(1.0, 1.0);
    [label sizeToFit];
}

#pragma mark - 手势

- (void)handleTripleTap:(UITapGestureRecognizer *)recognizer {
    if (recognizer.state == UIGestureRecognizerStateEnded) {
        [self showMenu];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

@end
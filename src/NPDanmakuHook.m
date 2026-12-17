//
//  NPDanmakuHook.m
//  纯 Runtime Swizzle：不引用任何 nPlayer 类符号（主程序已 strip，直接引用会在加载时崩），
//  统一用 objc_getClass + method_setImplementation 挂载，不依赖 CydiaSubstrate / Logos。
//
//  nPlayer 3.13 实际调用链（已从二进制核对）：
//    MediaPlayerController.onInit            -> [[MediaPlayerView alloc] init]（并不是 initWithMediaPlayer:）
//    MediaPlayerController.initPlayerWithURL:config: -> [self.view setMediaPlayer:self._mediaPlayer]
//    MediaPlayerViewControllerV2._setPlayerItem:     -> [self.mediaPlayer setPlayerItem:item]
//  所以真正要挂的是 MediaPlayerView -setMediaPlayer:（以及 layoutSubviews 兜底）与
//  MediaPlayerController -setPlayerItem:。
//

#import "NPDanmaku.h"
#import <objc/runtime.h>
#import <objc/message.h>

static const void *kNPDanmakuOverlayAssoc = &kNPDanmakuOverlayAssoc;
static const void *kNPDanmakuTapAssoc = &kNPDanmakuTapAssoc;
static const void *kNPDanmakuItemIdentityAssoc = &kNPDanmakuItemIdentityAssoc;

// 仅用于编译期类型信息（不产生任何链接符号）
@interface NSObject (NPDanmakuPlayerProps)
- (id)playerItem;
- (NSURL *)URL;
- (NSString *)fileName;
- (NSString *)title;
- (id)mediaPlayer;
- (id)view;
- (UIView *)contentView;
@end

typedef id (*NPInitIMP)(id, SEL, id);
typedef void (*NPLayoutIMP)(id, SEL);
typedef void (*NPSetItemIMP)(id, SEL, id);
typedef void (*NPSetMediaPlayerIMP)(id, SEL, id);

static NPInitIMP gOrigInit = NULL;
static NPLayoutIMP gOrigLayout = NULL;
static NPSetItemIMP gOrigSetItem = NULL;
static NPSetMediaPlayerIMP gOrigSetMediaPlayer = NULL;

#pragma mark - 业务处理

static UIView *NPDanmakuHostViewForPlayerView(id pv) {
    if (![pv isKindOfClass:[UIView class]]) return nil;
    // 直接挂在 MediaPlayerView 上：nPlayer 的 _videoContainerView / _videoView 与
    // _contentView 是同级子视图，且视频层在 _contentView 之上；挂到 pv 自身并
    // bringSubviewToFront 才能保证弹幕层盖在视频画面上面。
    return (UIView *)pv;
}

static id NPDanmakuPlayerViewFromController(id controller) {
    if (!controller) return nil;
    Ivar iv = class_getInstanceVariable([controller class], "_view");
    if (iv) {
        @try {
            id v = object_getIvar(controller, iv);
            if ([v isKindOfClass:[UIView class]]) return v;
        } @catch (__unused NSException *e) {
        }
    }
    if ([controller respondsToSelector:@selector(view)]) {
        @try {
            id v = [controller view];
            if ([v isKindOfClass:[UIView class]]) return v;
        } @catch (__unused NSException *e) {
        }
    }
    return nil;
}

static void NPDanmakuEnsureInstalledInHost(NPDanmakuOverlayView *overlay, id pv) {
    if (!overlay || !pv) return;
    UIView *host = NPDanmakuHostViewForPlayerView(pv);
    if (!host) return;
    if (overlay.superview != host) {
        if (overlay.superview) [overlay removeFromSuperview];
        overlay.frame = host.bounds;
        overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [host addSubview:overlay];
    } else if (!CGRectEqualToRect(overlay.frame, host.bounds)) {
        overlay.frame = host.bounds;
    }
    if (host.subviews.lastObject != overlay) {
        [host bringSubviewToFront:overlay];
    }
}

static void NPDanmakuHandleItemForOverlay(NPDanmakuOverlayView *overlay, id item) {
    if (!overlay) return;
    if (!item) {
        NSString *last = objc_getAssociatedObject(overlay, kNPDanmakuItemIdentityAssoc);
        if (last) {
            objc_setAssociatedObject(overlay, kNPDanmakuItemIdentityAssoc, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
            [overlay applyItems:@[]];
        }
        return;
    }

    NSURL *url = nil;
    NSString *name = nil;
    long long size = 0;

    if ([item respondsToSelector:@selector(URL)]) {
        id u = [item URL];
        if ([u isKindOfClass:[NSURL class]]) url = u;
    }
    if ([item respondsToSelector:@selector(fileName)]) {
        id n = [item fileName];
        if ([n isKindOfClass:[NSString class]]) name = n;
    }
    if (!name.length && [item respondsToSelector:@selector(title)]) {
        id t = [item title];
        if ([t isKindOfClass:[NSString class]]) name = t;
    }
    if (!name.length) name = url.lastPathComponent ?: @"";
    if (url.isFileURL && url.path.length) {
        NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:nil];
        size = [attrs[NSFileSize] longLongValue];
    }

    NSString *ident = [NSString stringWithFormat:@"%@|%@|%lld", url.absoluteString ?: @"", name ?: @"", size];
    NSString *last = objc_getAssociatedObject(overlay, kNPDanmakuItemIdentityAssoc);
    if (last && [last isEqualToString:ident]) return;
    objc_setAssociatedObject(overlay, kNPDanmakuItemIdentityAssoc, ident, OBJC_ASSOCIATION_COPY_NONATOMIC);

    overlay.videoURL = url;
    overlay.videoName = name;
    overlay.videoFileSize = size;
    [overlay applyItems:@[]];
    [[NPDanmakuLoader shared] loadForOverlay:overlay forceOnline:NO];
}

static void NPDanmakuAttachToPlayerView(id pv, id playback) {
    if (![pv isKindOfClass:[UIView class]]) return;

    Class ctlClass = objc_getClass("MediaPlayerController");
    NPDanmakuOverlayView *overlay = objc_getAssociatedObject(pv, kNPDanmakuOverlayAssoc);
    if (overlay) {
        if (playback) {
            BOOL hasCtl = ctlClass && [overlay.mediaPlayer isKindOfClass:ctlClass];
            BOOL isCtl = ctlClass && [playback isKindOfClass:ctlClass];
            if (!hasCtl || isCtl) overlay.mediaPlayer = playback;
            @try {
                objc_setAssociatedObject(playback, kNPDanmakuOverlayAssoc, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            } @catch (__unused NSException *e) {
            }
        }
        NPDanmakuEnsureInstalledInHost(overlay, pv);
        return;
    }

    if (!playback && [pv respondsToSelector:@selector(mediaPlayer)]) {
        @try {
            playback = [pv mediaPlayer];
        } @catch (__unused NSException *e) {
            playback = nil;
        }
    }
    if (!playback) return;

    UIView *host = NPDanmakuHostViewForPlayerView(pv);
    if (!host) return;

    overlay = [[NPDanmakuOverlayView alloc] initWithMediaPlayer:playback playerView:(UIView *)pv];
    objc_setAssociatedObject(pv, kNPDanmakuOverlayAssoc, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        objc_setAssociatedObject(playback, kNPDanmakuOverlayAssoc, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } @catch (__unused NSException *e) {
    }
    NPDanmakuEnsureInstalledInHost(overlay, pv);

    if (!objc_getAssociatedObject(pv, kNPDanmakuTapAssoc)) {
        objc_setAssociatedObject(pv, kNPDanmakuTapAssoc, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UILongPressGestureRecognizer *twoFingerLongPress =
            [[UILongPressGestureRecognizer alloc] initWithTarget:overlay
                                                          action:NSSelectorFromString(@"handleTwoFingerLongPress:")];
        twoFingerLongPress.numberOfTouchesRequired = 2;
        twoFingerLongPress.minimumPressDuration = 0.5;
        twoFingerLongPress.allowableMovement = 20.0;
        twoFingerLongPress.cancelsTouchesInView = NO;
        twoFingerLongPress.delegate = overlay;
        [(UIView *)pv addGestureRecognizer:twoFingerLongPress];
    }

    static BOOL sHintShown = NO;
    if (!sHintShown) {
        sHintShown = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NPDanmakuShowToast(@"弹幕插件已加载 · 双指长按屏幕打开弹幕菜单");
        });
    }
}

#pragma mark - IMP 钩子

// -[MediaPlayerView initWithMediaPlayer:] （init 家族，返回 +1 所有权；3.13 实际未调用，保留兼容）
static id NPDanmakuInitWithMediaPlayer(id self, SEL _cmd, id mediaPlayer) __attribute__((ns_returns_retained));
static id NPDanmakuInitWithMediaPlayer(id self, SEL _cmd, id mediaPlayer) {
    if (!gOrigInit) return self;
    __unsafe_unretained id result = gOrigInit(self, _cmd, mediaPlayer);
    if (!result) return nil;
    @try {
        NPDanmakuAttachToPlayerView(result, mediaPlayer);
        NPDanmakuOverlayView *overlay = objc_getAssociatedObject(result, kNPDanmakuOverlayAssoc);
        if (overlay && [mediaPlayer respondsToSelector:@selector(playerItem)]) {
            id item = [mediaPlayer playerItem];
            if (item) NPDanmakuHandleItemForOverlay(overlay, item);
        }
    } @catch (NSException *e) {
        NSLog(@"[NPlayerDanmaku] initWithMediaPlayer hook error: %@", e);
    }
    return (id)result;
}

// -[MediaPlayerView setMediaPlayer:]  （3.13 真正设置播放引擎的入口）
static void NPDanmakuSetMediaPlayer(id self, SEL _cmd, id mediaPlayer) {
    if (gOrigSetMediaPlayer) gOrigSetMediaPlayer(self, _cmd, mediaPlayer);
    @try {
        if (!mediaPlayer) return;
        NPDanmakuAttachToPlayerView(self, mediaPlayer);
    } @catch (NSException *e) {
        NSLog(@"[NPlayerDanmaku] setMediaPlayer hook error: %@", e);
    }
}

// -[MediaPlayerView layoutSubviews]  （兜底：确保弹幕层存在、尺寸正确、始终在最上层）
static void NPDanmakuLayoutSubviews(id self, SEL _cmd) {
    if (gOrigLayout) gOrigLayout(self, _cmd);
    @try {
        NPDanmakuOverlayView *overlay = objc_getAssociatedObject(self, kNPDanmakuOverlayAssoc);
        if (!overlay) {
            id mp = nil;
            if ([self respondsToSelector:@selector(mediaPlayer)]) {
                @try { mp = [self mediaPlayer]; } @catch (__unused NSException *e) { mp = nil; }
            }
            if (mp) {
                NPDanmakuAttachToPlayerView(self, mp);
                overlay = objc_getAssociatedObject(self, kNPDanmakuOverlayAssoc);
                if (overlay && [mp respondsToSelector:@selector(playerItem)]) {
                    id item = [mp playerItem];
                    if (item) NPDanmakuHandleItemForOverlay(overlay, item);
                }
            }
        }
        if (!overlay) return;
        NPDanmakuEnsureInstalledInHost(overlay, self);
    } @catch (NSException *e) {
    }
}

// -[MediaPlayerController setPlayerItem:]
static void NPDanmakuSetPlayerItem(id self, SEL _cmd, id item) {
    if (gOrigSetItem) gOrigSetItem(self, _cmd, item);
    @try {
        id pv = NPDanmakuPlayerViewFromController(self);
        NPDanmakuOverlayView *overlay = objc_getAssociatedObject(self, kNPDanmakuOverlayAssoc);
        if (!overlay && pv) overlay = objc_getAssociatedObject(pv, kNPDanmakuOverlayAssoc);
        if (!overlay && pv) {
            NPDanmakuAttachToPlayerView(pv, self);
            overlay = objc_getAssociatedObject(pv, kNPDanmakuOverlayAssoc);
        }
        if (!overlay) return;
        objc_setAssociatedObject(self, kNPDanmakuOverlayAssoc, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (overlay.mediaPlayer != self) overlay.mediaPlayer = self;
        NPDanmakuHandleItemForOverlay(overlay, item);
    } @catch (NSException *e) {
        NSLog(@"[NPlayerDanmaku] setPlayerItem hook error: %@", e);
    }
}

#pragma mark - 安装钩子

static BOOL gHooksInstalled = NO;

static void NPDanmakuTryInstallHooks(void) {
    if (gHooksInstalled) return;

    Class pvClass = objc_getClass("MediaPlayerView");
    Class ctlClass = objc_getClass("MediaPlayerController");
    if (!pvClass || !ctlClass) return;

    BOOL ok = YES;
    Method m = class_getInstanceMethod(pvClass, sel_registerName("initWithMediaPlayer:"));
    if (m && !gOrigInit) {
        gOrigInit = (NPInitIMP)method_setImplementation(m, (IMP)NPDanmakuInitWithMediaPlayer);
        if (!gOrigInit) ok = NO;
    }
    Method smp = class_getInstanceMethod(pvClass, sel_registerName("setMediaPlayer:"));
    if (smp && !gOrigSetMediaPlayer) {
        gOrigSetMediaPlayer = (NPSetMediaPlayerIMP)method_setImplementation(smp, (IMP)NPDanmakuSetMediaPlayer);
        if (!gOrigSetMediaPlayer) ok = NO;
    } else if (!smp) {
        NSLog(@"[NPlayerDanmaku] MediaPlayerView setMediaPlayer: not found");
    }
    Method l = class_getInstanceMethod(pvClass, sel_registerName("layoutSubviews"));
    if (l && !gOrigLayout) {
        gOrigLayout = (NPLayoutIMP)method_setImplementation(l, (IMP)NPDanmakuLayoutSubviews);
        if (!gOrigLayout) ok = NO;
    }
    Method s = class_getInstanceMethod(ctlClass, sel_registerName("setPlayerItem:"));
    if (s && !gOrigSetItem) {
        gOrigSetItem = (NPSetItemIMP)method_setImplementation(s, (IMP)NPDanmakuSetPlayerItem);
        if (!gOrigSetItem) ok = NO;
    }
    gHooksInstalled = ok;
    if (ok) NSLog(@"[NPlayerDanmaku] hooks installed");
}

static void NPDanmakuScheduleRetry(NSInteger attempt) {
    if (gHooksInstalled || attempt > 20) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            NPDanmakuTryInstallHooks();
        } @catch (NSException *e) {
            NSLog(@"[NPlayerDanmaku] retry hook error: %@", e);
        }
        if (!gHooksInstalled) NPDanmakuScheduleRetry(attempt + 1);
    });
}

__attribute__((constructor)) static void NPDanmakuInit(void) {
    @try {
        NPDanmakuTryInstallHooks();
        if (!gHooksInstalled) {
            // 极少数注入器加载时机早于主程序类注册，稍后重试
            NPDanmakuScheduleRetry(0);
        }
    } @catch (NSException *e) {
        NSLog(@"[NPlayerDanmaku] init error: %@", e);
    }
}
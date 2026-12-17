//
//  NPDanmaku.h
//  nPlayer 弹幕插件 (NPlayerDanmaku)
//
//  纯 Objective-C + Runtime，不依赖 CydiaSubstrate / Logos。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface NPDanmakuItem : NSObject
@property (nonatomic, assign) double time;        // 出现时间（秒）
@property (nonatomic, assign) int mode;           // 1-3 滚动, 4 底部, 5 顶部
@property (nonatomic, assign) int color;          // 0xRRGGBB
@property (nonatomic, copy) NSString *text;

// 以下由弹幕层布局时填充
@property (nonatomic, assign) CGFloat baseWidth;  // 16pt 基准文字宽度（避免重复测量）
@property (nonatomic, assign) CGFloat width;
@property (nonatomic, assign) CGFloat duration;
@property (nonatomic, assign) CGFloat speed;      // pt/s，仅滚动弹幕
@property (nonatomic, assign) NSInteger lane;     // -1 表示当前屏幕放不下，被丢弃
@end

@interface NPDanmakuSettings : NSObject
+ (instancetype)shared;

@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) CGFloat opacity;     // 0.2 ~ 1.0
@property (nonatomic, assign) CGFloat fontScale;   // 0.6 ~ 1.8
@property (nonatomic, assign) CGFloat speed;       // 0.5 ~ 2.0
@property (nonatomic, assign) CGFloat areaRatio;   // 0.25 ~ 1.0
@property (nonatomic, assign) double timeOffset;   // 秒，-5 ~ +5
@property (nonatomic, assign) BOOL autoMatch;      // 打开视频时自动匹配在线弹幕
@property (nonatomic, assign) BOOL antiOcclusion;  // 弹幕防遮挡：底部留空，避开字幕/控制区
@property (nonatomic, assign) BOOL bilibiliEnabled;// 启用 B站公开弹幕源
@property (nonatomic, assign) BOOL tencentEnabled; // 启用腾讯视频公开弹幕源
@property (nonatomic, copy) NSString *appId;       // 弹弹play AppId
@property (nonatomic, copy) NSString *appSecret;   // 弹弹play AppSecret

- (void)resetToDefaults;
@end

extern NSString * const NPDanmakuSettingsDidChangeNotification;

@class NPDanmakuOverlayView;

@interface NPDanmakuOverlayView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, weak, nullable) id mediaPlayer;      // MediaPlayerController
@property (nonatomic, weak, nullable) UIView *playerView;  // MediaPlayerView
@property (nonatomic, strong) NSArray<NPDanmakuItem *> *items;
@property (nonatomic, strong, nullable) NSURL *videoURL;
@property (nonatomic, copy, nullable) NSString *videoName; // 文件名/标题
@property (nonatomic, assign) long long videoFileSize;
@property (nonatomic, assign) NSInteger loadGeneration;    // 防止旧请求覆盖新视频

- (instancetype)initWithMediaPlayer:(id)mediaPlayer playerView:(UIView *)playerView NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(CGRect)frame NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

- (void)applyItems:(NSArray<NPDanmakuItem *> *)items;
- (void)applyItems:(NSArray<NPDanmakuItem *> *)items source:(NSString *)source;
- (void)reloadSettings;
- (void)showMenu;
@end

@interface NPDanmakuLoader : NSObject
+ (instancetype)shared;

/// 自动加载：本地同名片 -> 缓存 -> 弹弹play 自动匹配
- (void)loadForOverlay:(NPDanmakuOverlayView *)overlay forceOnline:(BOOL)forceOnline;
/// 播放中重新打开公开弹幕源时自动加载（优先本地/缓存，其次在线匹配）
- (void)reloadForSourceEnabled:(NPDanmakuOverlayView *)overlay;

/// 手动搜索番剧/剧集（已配置弹弹play时优先弹弹play，否则使用B站公开源）
- (void)searchEpisodes:(NSString *)keyword
            completion:(void (^)(NSArray<NSDictionary *> * _Nullable results, NSString * _Nullable errorMessage))completion;

/// 手动加载搜索结果中的某一集（兼容弹弹play / B站结果）
- (void)loadSearchResult:(NSDictionary *)result overlay:(NPDanmakuOverlayView *)overlay;

/// 手动加载某个 episodeId 的弹幕（并缓存到当前视频）
- (void)loadEpisode:(long long)episodeId
              title:(NSString *)title
            overlay:(NPDanmakuOverlayView *)overlay;

/// 解析 B站 XML / 弹弹play JSON 弹幕数据
+ (NSArray<NPDanmakuItem *> *)parseData:(NSData *)data fileName:(nullable NSString *)fileName;
@end

void NPDanmakuShowMenu(NPDanmakuOverlayView *overlay);
void NPDanmakuShowToast(NSString *text);
UIViewController * _Nullable NPDanmakuTopViewController(void);

NS_ASSUME_NONNULL_END
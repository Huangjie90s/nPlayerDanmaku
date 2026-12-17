//
//  NPDanmakuSettings.m
//

#import "NPDanmaku.h"

NSString * const NPDanmakuSettingsDidChangeNotification = @"NPDanmakuSettingsDidChangeNotification";

static NSString * const kNPEnabled    = @"npdanmaku.enabled";
static NSString * const kNPOpacity    = @"npdanmaku.opacity";
static NSString * const kNPFontScale  = @"npdanmaku.fontScale";
static NSString * const kNPSpeed      = @"npdanmaku.speed";
static NSString * const kNPAreaRatio  = @"npdanmaku.areaRatio";
static NSString * const kNPTimeOffset = @"npdanmaku.timeOffset";
static NSString * const kNPAutoMatch  = @"npdanmaku.autoMatch";
static NSString * const kNPAntiOcclusion = @"npdanmaku.antiOcclusion";
static NSString * const kNPBiliEnabled  = @"npdanmaku.bilibiliEnabled";
static NSString * const kNPTencentEnabled = @"npdanmaku.tencentEnabled";
static NSString * const kNPAppId      = @"npdanmaku.appId";
static NSString * const kNPAppSecret  = @"npdanmaku.appSecret";

@implementation NPDanmakuSettings

+ (instancetype)shared {
    static NPDanmakuSettings *s;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        s = [[NPDanmakuSettings alloc] init];
    });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        [[NSUserDefaults standardUserDefaults] registerDefaults:@{
            kNPEnabled:    @YES,
            kNPOpacity:    @0.92,
            kNPFontScale:  @1.0,
            kNPSpeed:      @1.0,
            kNPAreaRatio:  @0.5,
            kNPTimeOffset: @0.0,
            kNPAutoMatch:  @YES,
            kNPAntiOcclusion: @YES,
            kNPBiliEnabled: @YES,
            kNPTencentEnabled: @YES,
            kNPAppId:      @"",
            kNPAppSecret:  @"",
        }];
    }
    return self;
}

- (void)postChange {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:NPDanmakuSettingsDidChangeNotification object:nil];
    });
}

- (BOOL)enabled { return [[NSUserDefaults standardUserDefaults] boolForKey:kNPEnabled]; }
- (void)setEnabled:(BOOL)v { [[NSUserDefaults standardUserDefaults] setBool:v forKey:kNPEnabled]; [self postChange]; }

- (CGFloat)opacity { return [[NSUserDefaults standardUserDefaults] doubleForKey:kNPOpacity]; }
- (void)setOpacity:(CGFloat)v {
    v = MAX(0.2, MIN(1.0, v));
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:kNPOpacity]; [self postChange];
}

- (CGFloat)fontScale { return [[NSUserDefaults standardUserDefaults] doubleForKey:kNPFontScale]; }
- (void)setFontScale:(CGFloat)v {
    v = MAX(0.6, MIN(1.8, v));
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:kNPFontScale]; [self postChange];
}

- (CGFloat)speed { return [[NSUserDefaults standardUserDefaults] doubleForKey:kNPSpeed]; }
- (void)setSpeed:(CGFloat)v {
    v = MAX(0.5, MIN(2.0, v));
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:kNPSpeed]; [self postChange];
}

- (CGFloat)areaRatio { return [[NSUserDefaults standardUserDefaults] doubleForKey:kNPAreaRatio]; }
- (void)setAreaRatio:(CGFloat)v {
    v = MAX(0.25, MIN(1.0, v));
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:kNPAreaRatio]; [self postChange];
}

- (double)timeOffset { return [[NSUserDefaults standardUserDefaults] doubleForKey:kNPTimeOffset]; }
- (void)setTimeOffset:(double)v {
    v = MAX(-5.0, MIN(5.0, v));
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:kNPTimeOffset]; [self postChange];
}

- (BOOL)autoMatch { return [[NSUserDefaults standardUserDefaults] boolForKey:kNPAutoMatch]; }
- (void)setAutoMatch:(BOOL)v { [[NSUserDefaults standardUserDefaults] setBool:v forKey:kNPAutoMatch]; [self postChange]; }

- (BOOL)antiOcclusion { return [[NSUserDefaults standardUserDefaults] boolForKey:kNPAntiOcclusion]; }
- (void)setAntiOcclusion:(BOOL)v { [[NSUserDefaults standardUserDefaults] setBool:v forKey:kNPAntiOcclusion]; [self postChange]; }

- (BOOL)bilibiliEnabled { return [[NSUserDefaults standardUserDefaults] boolForKey:kNPBiliEnabled]; }
- (void)setBilibiliEnabled:(BOOL)v { [[NSUserDefaults standardUserDefaults] setBool:v forKey:kNPBiliEnabled]; [self postChange]; }

- (BOOL)tencentEnabled { return [[NSUserDefaults standardUserDefaults] boolForKey:kNPTencentEnabled]; }
- (void)setTencentEnabled:(BOOL)v { [[NSUserDefaults standardUserDefaults] setBool:v forKey:kNPTencentEnabled]; [self postChange]; }

- (NSString *)appId { return [[NSUserDefaults standardUserDefaults] stringForKey:kNPAppId] ?: @""; }
- (void)setAppId:(NSString *)v {
    [[NSUserDefaults standardUserDefaults] setObject:(v ?: @"") forKey:kNPAppId]; [self postChange];
}

- (NSString *)appSecret { return [[NSUserDefaults standardUserDefaults] stringForKey:kNPAppSecret] ?: @""; }
- (void)setAppSecret:(NSString *)v {
    [[NSUserDefaults standardUserDefaults] setObject:(v ?: @"") forKey:kNPAppSecret]; [self postChange];
}

- (void)resetToDefaults {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:YES forKey:kNPEnabled];
    [d setDouble:0.92 forKey:kNPOpacity];
    [d setDouble:1.0 forKey:kNPFontScale];
    [d setDouble:1.0 forKey:kNPSpeed];
    [d setDouble:0.5 forKey:kNPAreaRatio];
    [d setDouble:0.0 forKey:kNPTimeOffset];
    [d setBool:YES forKey:kNPAutoMatch];
    [d setBool:YES forKey:kNPAntiOcclusion];
    [d setBool:YES forKey:kNPBiliEnabled];
    [d setBool:YES forKey:kNPTencentEnabled];
    [self postChange];
}

@end
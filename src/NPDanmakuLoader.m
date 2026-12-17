//
//  NPDanmakuLoader.m
//  弹幕加载：本地同名文件 / 缓存 / 弹弹play 自动匹配 / 手动搜索
//

#import "NPDanmaku.h"
#import <CommonCrypto/CommonDigest.h>


static NSString * const kNPAPIBase = @"https://api.dandanplay.net";

#pragma mark - 工具函数

static NSString *NPDocumentsDir(void) {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject] ?: NSTemporaryDirectory();
}

static NSString *NPMD5Hex(NSData *data) {
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
    CC_MD5(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *s = [NSMutableString stringWithCapacity:CC_MD5_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) [s appendFormat:@"%02x", digest[i]];
    return s;
}

/// 弹弹play 文件识别 hash：文件前 16MB 的 MD5
static NSString *NPMD5OfFirst16MB(NSString *path) {
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) return nil;
    NSData *data = nil;
    @try {
        data = [fh readDataOfLength:16 * 1024 * 1024];
    } @catch (__unused NSException *e) {
        data = nil;
    }
    [fh closeFile];
    if (!data.length) return nil;
    return NPMD5Hex(data);
}

static NSString *NPXMLUnescape(NSString *s) {
    if (!s.length || [s rangeOfString:@"&"].location == NSNotFound) return s;
    NSMutableString *r = [s mutableCopy];
    NSDictionary<NSString *, NSString *> *map = @{
        @"&lt;": @"<", @"&gt;": @">", @"&quot;": @"\"", @"&apos;": @"'", @"&#39;": @"'", @"&amp;": @"&",
    };
    for (int pass = 0; pass < 2; pass++) { // &amp; 放最后，避免二次解码
        for (NSString *k in map) {
            if (pass == 0 && [k isEqualToString:@"&amp;"]) continue;
            if (pass == 1 && ![k isEqualToString:@"&amp;"]) continue;
            [r replaceOccurrencesOfString:k withString:map[k] options:NSCaseInsensitiveSearch range:NSMakeRange(0, r.length)];
        }
    }
    if ([r rangeOfString:@"&#"].location != NSNotFound) {
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"&#(x?)([0-9a-fA-F]+);" options:0 error:nil];
        NSArray<NSTextCheckingResult *> *ms = [re matchesInString:r options:0 range:NSMakeRange(0, r.length)];
        for (NSInteger i = (NSInteger)ms.count - 1; i >= 0; i--) {
            NSTextCheckingResult *m = ms[(NSUInteger)i];
            NSString *hex = [r substringWithRange:[m rangeAtIndex:1]];
            NSString *num = [r substringWithRange:[m rangeAtIndex:2]];
            unsigned long long v = hex.length ? strtoull(num.UTF8String, NULL, 16) : strtoull(num.UTF8String, NULL, 10);
            if (v > 0 && v <= 0x10FFFF) {
                NSString *ch = nil;
                if (v <= 0xFFFF) {
                    unichar u[1] = {(unichar)v};
                    ch = [NSString stringWithCharacters:u length:1];
                } else {
                    uint32_t c = (uint32_t)(v - 0x10000);
                    unichar u[2] = {(unichar)(0xD800 + (c >> 10)), (unichar)(0xDC00 + (c & 0x3FF))};
                    ch = [NSString stringWithCharacters:u length:2];
                }
                [r replaceCharactersInRange:m.range withString:ch ?: @""];
            }
        }
    }
    return r;
}

static NSString *NPSanitizeText(NSString *text) {
    if (!text.length) return @"";
    NSMutableString *s = [text mutableCopy];
    [s replaceOccurrencesOfString:@"\r" withString:@"" options:0 range:NSMakeRange(0, s.length)];
    [s replaceOccurrencesOfString:@"\n" withString:@" " options:0 range:NSMakeRange(0, s.length)];
    [s replaceOccurrencesOfString:@"\t" withString:@" " options:0 range:NSMakeRange(0, s.length)];
    while (s.length > 80) [s deleteCharactersInRange:NSMakeRange(s.length - 1, 1)];
    return s;
}

static NSString *NPURLDecode(NSString *s) {
    if (!s.length) return s;
    return [s stringByRemovingPercentEncoding] ?: s;
}

#pragma mark - 弹弹play API

static NSMutableURLRequest *NPAPIRequest(NSString *path, NSString *query, NSString *method, NSData *body) {
    NPDanmakuSettings *st = [NPDanmakuSettings shared];
    NSString *appId = [st.appId stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *secret = [st.appSecret stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!appId.length || !secret.length) return nil;

    long long ts = (long long)[[NSDate date] timeIntervalSince1970];
    NSString *raw = [NSString stringWithFormat:@"%@%lld%@%@", appId, ts, path, secret];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(raw.UTF8String, (CC_LONG)strlen(raw.UTF8String), digest);
    NSData *sha = [NSData dataWithBytes:digest length:CC_SHA256_DIGEST_LENGTH];
    NSString *sign = [sha base64EncodedStringWithOptions:0];

    NSString *urlStr = [kNPAPIBase stringByAppendingString:path];
    if (query.length) urlStr = [urlStr stringByAppendingFormat:@"?%@", query];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return nil;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 15.0;
    req.HTTPMethod = method;
    [req setValue:appId forHTTPHeaderField:@"X-AppId"];
    [req setValue:[NSString stringWithFormat:@"%lld", ts] forHTTPHeaderField:@"X-Timestamp"];
    [req setValue:sign forHTTPHeaderField:@"X-Signature"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    if (body) {
        req.HTTPBody = body;
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }
    return req;
}

static void NPAPIPerform(NSMutableURLRequest *req, void (^completion)(id _Nullable json, NSString * _Nullable errorMessage)) {
    if (!req) {
        completion(nil, @"未配置弹弹play凭证");
        return;
    }
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (error) {
                completion(nil, error.localizedDescription ?: @"网络错误");
                return;
            }
            NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
            id json = nil;
            if (data.length) json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSDictionary *dict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
            if (status == 200 && dict) {
                NSInteger code = [dict[@"errorCode"] integerValue];
                if (code != 0) {
                    completion(nil, dict[@"errorMessage"] ?: [NSString stringWithFormat:@"接口错误 %ld", (long)code]);
                    return;
                }
                completion(dict, nil);
                return;
            }
            NSString *msg = dict[@"errorMessage"];
            if (status == 403 || status == 401) {
                msg = @"鉴权失败，请检查弹弹play AppId / AppSecret";
            } else if (!msg.length) {
                msg = [NSString stringWithFormat:@"服务器返回 %ld", (long)status];
            }
            completion(nil, msg);
        }];
    [task resume];
}

#pragma mark - Loader

@interface NPDanmakuLoader ()
@property (nonatomic, copy) NSString *danmakuDir;
@property (nonatomic, copy) NSString *cacheDir;
@end

@implementation NPDanmakuItem
@end

@implementation NPDanmakuLoader

+ (instancetype)shared {
    static NPDanmakuLoader *s;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        s = [[NPDanmakuLoader alloc] init];
    });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _danmakuDir = [NPDocumentsDir() stringByAppendingPathComponent:@"Danmaku"];
        _cacheDir = [_danmakuDir stringByAppendingPathComponent:@"cache"];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:_danmakuDir withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:_cacheDir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    return self;
}

- (NSString *)cachePathForURL:(NSURL *)url name:(NSString *)name {
    NSString *key = url.absoluteString.length ? url.absoluteString : (name ?: @"");
    if (!key.length) return nil;
    NSString *file = [NPMD5Hex([key dataUsingEncoding:NSUTF8StringEncoding]) stringByAppendingString:@".json"];
    return [self.cacheDir stringByAppendingPathComponent:file];
}

- (NSString *)findLocalDanmakuForURL:(NSURL *)url name:(NSString *)name {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSString *base = name ?: @"";
    NSString *noExt = [base stringByDeletingPathExtension];
    if (!noExt.length) noExt = base;
    NSArray<NSString *> *names = noExt.length && ![noExt isEqualToString:base] ? @[noExt, base] : (base.length ? @[base] : @[]);
    NSArray<NSString *> *exts = @[@".xml", @".json"];

    // 1) Documents/Danmaku/<文件名>.xml|json（通过「文件」App 可直接放进来）
    for (NSString *n in names) {
        for (NSString *ext in exts) {
            [candidates addObject:[[self.danmakuDir stringByAppendingPathComponent:n] stringByAppendingString:ext]];
        }
    }
    // 2) 视频同目录同名文件
    if (url.isFileURL && url.path.length) {
        NSString *dir = [url.path stringByDeletingLastPathComponent];
        for (NSString *n in names) {
            for (NSString *ext in exts) {
                [candidates addObject:[[dir stringByAppendingPathComponent:n] stringByAppendingString:ext]];
                NSString *dn = [n stringByAppendingString:@".danmaku"];
                [candidates addObject:[[dir stringByAppendingPathComponent:dn] stringByAppendingString:ext]];
            }
        }
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in candidates) {
        if ([fm fileExistsAtPath:p]) return p;
    }
    return nil;
}

#pragma mark 自动加载

- (void)loadForOverlay:(NPDanmakuOverlayView *)overlay forceOnline:(BOOL)forceOnline {
    overlay.loadGeneration += 1;
    NSInteger gen = overlay.loadGeneration;
    NSURL *url = overlay.videoURL;
    NSString *name = overlay.videoName ?: @"";
    long long fileSize = overlay.videoFileSize;
    __weak NPDanmakuOverlayView *weakOverlay = overlay;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NPDanmakuOverlayView *strongOverlay = weakOverlay;
        if (!strongOverlay || strongOverlay.loadGeneration != gen) return;

        if (!forceOnline) {
            // 1. 本地弹幕文件
            NSString *localPath = [self findLocalDanmakuForURL:url name:name];
            if (localPath) {
                NSData *data = [NSData dataWithContentsOfFile:localPath];
                NSArray<NPDanmakuItem *> *items = [NPDanmakuLoader parseData:data fileName:localPath.lastPathComponent];
                if (items.count > 0) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (strongOverlay.loadGeneration != gen) return;
                        [strongOverlay applyItems:items];
                        NPDanmakuShowToast([NSString stringWithFormat:@"已加载本地弹幕 · %@（%lu 条）", localPath.lastPathComponent, (unsigned long)items.count]);
                    });
                    return;
                }
            }
            // 2. 缓存
            NSString *cachePath = [self cachePathForURL:url name:name];
            if (cachePath.length) {
                NSData *data = [NSData dataWithContentsOfFile:cachePath];
                if (data.length) {
                    NSArray<NPDanmakuItem *> *items = [NPDanmakuLoader parseData:data fileName:name];
                    if (items.count > 0) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            if (strongOverlay.loadGeneration != gen) return;
                            [strongOverlay applyItems:items];
                            NPDanmakuShowToast([NSString stringWithFormat:@"已加载缓存弹幕（%lu 条）", (unsigned long)items.count]);
                        });
                        return;
                    }
                }
            }
        }

        NPDanmakuSettings *st = [NPDanmakuSettings shared];
        if (!st.autoMatch && !forceOnline) return;
        if (!st.appId.length || !st.appSecret.length) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (strongOverlay.loadGeneration == gen)
                    NPDanmakuShowToast(@"未配置弹弹play凭证（三击屏幕 → 弹幕设置）");
            });
            return;
        }

        // 3. 弹弹play 文件识别
        NSString *hash = @"";
        long long size = fileSize;
        if (url.isFileURL && url.path.length) {
            hash = NPMD5OfFirst16MB(url.path) ?: @"";
            if (size <= 0) {
                NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:nil];
                size = [attrs[NSFileSize] longLongValue];
            }
        }
        NSDictionary *body = @{
            @"fileName": name.length ? name : @"",
            @"fileHash": hash,
            @"fileSize": @(size),
        };
        NSData *bodyData = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
        NSMutableURLRequest *req = NPAPIRequest(@"/api/v2/match", nil, @"POST", bodyData);

        dispatch_async(dispatch_get_main_queue(), ^{
            if (strongOverlay.loadGeneration == gen)
                NPDanmakuShowToast(@"正在匹配弹幕…");
        });

        NPAPIPerform(req, ^(id json, NSString *err) {
            if (strongOverlay.loadGeneration != gen) return;
            if (err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (strongOverlay.loadGeneration == gen)
                        NPDanmakuShowToast([NSString stringWithFormat:@"弹幕匹配失败：%@", err]);
                });
                return;
            }
            NSDictionary *match = nil;
            NSArray *matches = json[@"matches"];
            if ([matches isKindOfClass:[NSArray class]]) {
                for (NSDictionary *m in matches) {
                    if (![m isKindOfClass:[NSDictionary class]]) continue;
                    if ([m[@"episodeId"] longLongValue] > 0) { match = m; break; }
                }
            }
            if (!match) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (strongOverlay.loadGeneration == gen)
                        NPDanmakuShowToast(@"未匹配到弹幕（三击屏幕可手动搜索）");
                });
                return;
            }
            long long epId = [match[@"episodeId"] longLongValue];
            NSString *animeTitle = match[@"animeTitle"] ?: @"";
            NSString *epTitle = match[@"episodeTitle"] ?: @"";
            NSString *title = epTitle.length ? [NSString stringWithFormat:@"%@ %@", animeTitle, epTitle] : animeTitle;
            [self fetchCommentsForEpisode:epId title:title overlay:strongOverlay generation:gen saveCache:YES];
        });
    });
}

#pragma mark 获取弹幕

- (void)fetchCommentsForEpisode:(long long)episodeId
                          title:(NSString *)title
                        overlay:(NPDanmakuOverlayView *)overlay
                     generation:(NSInteger)gen
                      saveCache:(BOOL)saveCache {
    NSString *path = [NSString stringWithFormat:@"/api/v2/comment/%lld", episodeId];
    NSMutableURLRequest *req = NPAPIRequest(path, @"withRelated=true&chConvert=1", @"GET", nil);
    __weak NPDanmakuOverlayView *weakOverlay = overlay;

    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration == gen)
            NPDanmakuShowToast(@"正在获取弹幕…");
    });

    NPAPIPerform(req, ^(id json, NSString *err) {
        NPDanmakuOverlayView *strongOverlay = weakOverlay;
        if (!strongOverlay || strongOverlay.loadGeneration != gen) return;
        if (err) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (strongOverlay.loadGeneration == gen)
                    NPDanmakuShowToast([NSString stringWithFormat:@"弹幕获取失败：%@", err]);
            });
            return;
        }
        NSData *raw = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
        NSArray<NPDanmakuItem *> *items = [NPDanmakuLoader parseData:raw fileName:strongOverlay.videoName];
        if (saveCache && raw.length) {
            NSString *cachePath = [self cachePathForURL:strongOverlay.videoURL name:strongOverlay.videoName];
            if (cachePath.length) [raw writeToFile:cachePath atomically:YES];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (strongOverlay.loadGeneration != gen) return;
            [strongOverlay applyItems:items];
            NPDanmakuShowToast([NSString stringWithFormat:@"弹幕已加载 · %@（%lu 条）", title.length ? title : @"当前视频", (unsigned long)items.count]);
        });
    });
}

- (void)loadEpisode:(long long)episodeId title:(NSString *)title overlay:(NPDanmakuOverlayView *)overlay {
    overlay.loadGeneration += 1;
    NSInteger gen = overlay.loadGeneration;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self fetchCommentsForEpisode:episodeId title:title overlay:overlay generation:gen saveCache:YES];
    });
}

#pragma mark 搜索

- (void)searchEpisodes:(NSString *)keyword completion:(void (^)(NSArray<NSDictionary *> *, NSString *))completion {
    NSString *kw = [keyword stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!kw.length) {
        if (completion) completion(nil, @"请输入关键词");
        return;
    }
    NSMutableCharacterSet *allowed = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
    [allowed removeCharactersInString:@"&+=?#"];
    NSString *encoded = [kw stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
    NSString *query = [NSString stringWithFormat:@"anime=%@&episode=", encoded];
    NSMutableURLRequest *req = NPAPIRequest(@"/api/v2/search/episodes", query, @"GET", nil);
    if (!req) {
        if (completion) completion(nil, @"请先在「弹幕设置」中填写弹弹play AppId 和 AppSecret");
        return;
    }
    NPAPIPerform(req, ^(id json, NSString *err) {
        if (err) {
            if (completion) completion(nil, err);
            return;
        }
        NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
        NSArray *animes = json[@"animes"];
        if ([animes isKindOfClass:[NSArray class]]) {
            for (NSDictionary *anime in animes) {
                if (![anime isKindOfClass:[NSDictionary class]]) continue;
                NSString *animeTitle = anime[@"animeTitle"] ?: @"";
                NSArray *episodes = anime[@"episodes"];
                if (![episodes isKindOfClass:[NSArray class]]) continue;
                for (NSDictionary *ep in episodes) {
                    if (![ep isKindOfClass:[NSDictionary class]]) continue;
                    long long eid = [ep[@"episodeId"] longLongValue];
                    if (eid <= 0) continue;
                    NSString *epTitle = ep[@"episodeTitle"] ?: @"";
                    NSString *full = epTitle.length ? [NSString stringWithFormat:@"%@ - %@", animeTitle, epTitle] : animeTitle;
                    [results addObject:@{
                        @"episodeId": @(eid),
                        @"animeTitle": animeTitle,
                        @"episodeTitle": epTitle,
                        @"title": full,
                    }];
                }
            }
        } else if ([json[@"episodes"] isKindOfClass:[NSArray class]]) {
            for (NSDictionary *ep in json[@"episodes"]) {
                if (![ep isKindOfClass:[NSDictionary class]]) continue;
                long long eid = [ep[@"episodeId"] longLongValue];
                if (eid <= 0) continue;
                NSString *animeTitle = ep[@"animeTitle"] ?: @"";
                NSString *epTitle = ep[@"episodeTitle"] ?: @"";
                NSString *full = epTitle.length ? [NSString stringWithFormat:@"%@ - %@", animeTitle, epTitle] : animeTitle;
                [results addObject:@{
                    @"episodeId": @(eid),
                    @"animeTitle": animeTitle,
                    @"episodeTitle": epTitle,
                    @"title": full,
                }];
            }
        }
        if (completion) completion(results, nil);
    });
}

#pragma mark 解析

+ (nullable NPDanmakuItem *)itemWithTime:(double)time mode:(int)mode color:(int)color text:(NSString *)text {
    NSString *t = NPSanitizeText(text);
    if (!t.length || time < 0 || !isfinite(time)) return nil;
    // 过滤非文本弹幕（7 高级、8 代码）
    if (mode == 7 || mode == 8) return nil;
    NPDanmakuItem *it = [[NPDanmakuItem alloc] init];
    it.time = time;
    it.mode = mode;
    it.color = color;
    it.text = t;
    it.lane = -1;
    return it;
}

+ (NSArray<NPDanmakuItem *> *)parseData:(NSData *)data fileName:(NSString *)fileName {
    if (!data.length) return @[];
    NSMutableArray<NPDanmakuItem *> *items = [NSMutableArray array];

    // 1) JSON（弹弹play / B站播放器 JSON）
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([json isKindOfClass:[NSDictionary class]]) {
        NSDictionary *root = json;
        NSArray *comments = root[@"comments"];
        if ([comments isKindOfClass:[NSArray class]]) {
            for (NSDictionary *c in comments) {
                if (![c isKindOfClass:[NSDictionary class]]) continue;
                NSString *p = c[@"p"];
                NSString *m = c[@"m"] ?: c[@"text"];
                if (![p isKindOfClass:[NSString class]] || ![m isKindOfClass:[NSString class]]) continue;
                NSArray<NSString *> *parts = [p componentsSeparatedByString:@","];
                if (parts.count < 3) continue;
                double time = [parts[0] doubleValue];
                int mode = [parts[1] intValue];
                int color = (int)strtoll(parts[2].UTF8String, NULL, 10);
                NPDanmakuItem *it = [self itemWithTime:time mode:mode color:color text:m];
                if (it) [items addObject:it];
            }
        }
        // B站 JSON：{"data":{"elems":[{"progress":ms,"mode":1,"color":...,"content":"..."}]}}
        NSDictionary *dataDict = root[@"data"];
        NSArray *elems = [dataDict isKindOfClass:[NSDictionary class]] ? dataDict[@"elems"] : nil;
        if ([elems isKindOfClass:[NSArray class]]) {
            for (NSDictionary *e in elems) {
                if (![e isKindOfClass:[NSDictionary class]]) continue;
                double time = [e[@"progress"] doubleValue] / 1000.0;
                int mode = [e[@"mode"] intValue];
                int color = [e[@"color"] intValue];
                NSString *content = e[@"content"];
                if (![content isKindOfClass:[NSString class]]) continue;
                NPDanmakuItem *it = [self itemWithTime:time mode:mode color:color text:content];
                if (it) [items addObject:it];
            }
        }
    }

    // 2) XML（B站 / 弹弹play XML）
    if (items.count == 0) {
        NSString *xml = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!xml.length) xml = [[NSString alloc] initWithData:data encoding:NSUnicodeStringEncoding];
        if (xml.length) {
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<d\\s+[^>]*p=\"([^\"]*)\"[^>]*>(.*?)</d>"
                                                                               options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators
                                                                                 error:nil];
            [re enumerateMatchesInString:xml options:0 range:NSMakeRange(0, xml.length) usingBlock:
             ^(NSTextCheckingResult * _Nullable result, NSMatchingFlags flags, BOOL *stop) {
                if (!result) return;
                NSString *p = [xml substringWithRange:[result rangeAtIndex:1]];
                NSString *text = [xml substringWithRange:[result rangeAtIndex:2]];
                NSArray<NSString *> *parts = [p componentsSeparatedByString:@","];
                if (parts.count < 4) return;
                double time = [parts[0] doubleValue];
                int mode = [parts[1] intValue];
                int color = (int)strtoll(parts[3].UTF8String, NULL, 10);
                NPDanmakuItem *it = [self itemWithTime:time mode:mode color:color text:NPXMLUnescape(text)];
                if (it) [items addObject:it];
            }];
        }
    }

    if (items.count > 1) {
        [items sortUsingComparator:^NSComparisonResult(NPDanmakuItem *a, NPDanmakuItem *b) {
            if (a.time < b.time) return NSOrderedAscending;
            if (a.time > b.time) return NSOrderedDescending;
            return NSOrderedSame;
        }];
    }
    return [items copy];
}

@end
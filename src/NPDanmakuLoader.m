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


#pragma mark - B站公开弹幕源（无需注册/审核）

static NSString * const kNPBiliUA = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36";
static NSString *gNPBiliCookie = nil;

static NSData *NPBiliSyncData(NSURLRequest *req, NSInteger *statusOut, NSString **errOut) {
    __block NSData *out = nil;
    __block NSInteger status = 0;
    __block NSString *err = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (error) {
                err = error.localizedDescription ?: @"网络错误";
            } else {
                status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
                out = data;
            }
            dispatch_semaphore_signal(sem);
        }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_SEC)));
    if (!out && !err) err = @"请求超时";
    if (statusOut) *statusOut = status;
    if (errOut) *errOut = err;
    return out;
}

static NSString *NPBiliCookie(BOOL refresh) {
    if (gNPBiliCookie.length && !refresh) return gNPBiliCookie;
    NSURL *url = [NSURL URLWithString:@"https://api.bilibili.com/x/frontend/finger/spi"];
    if (!url) return gNPBiliCookie ?: @"";
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 15.0;
    [req setValue:kNPBiliUA forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"https://www.bilibili.com/" forHTTPHeaderField:@"Referer"];
    NSInteger st = 0; NSString *err = nil;
    NSData *data = NPBiliSyncData(req, &st, &err);
    if (data.length) {
        id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSDictionary *d = [json isKindOfClass:[NSDictionary class]] && [json[@"data"] isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
        NSString *b3 = [d[@"b_3"] isKindOfClass:[NSString class]] ? d[@"b_3"] : nil;
        NSString *b4 = [d[@"b_4"] isKindOfClass:[NSString class]] ? d[@"b_4"] : @"";
        if (b3.length) gNPBiliCookie = [NSString stringWithFormat:@"buvid3=%@; buvid4=%@", b3, b4 ?: @""];
    }
    return gNPBiliCookie ?: @"";
}

static id NPBiliGETJSON(NSString *urlString, NSString *referer, NSString **errOut) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) { if (errOut) *errOut = @"无效地址"; return nil; }
    NSString *lastErr = nil;
    for (int attempt = 0; attempt < 2; attempt++) {
        NSString *cookie = NPBiliCookie(attempt > 0);
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
        req.timeoutInterval = 15.0;
        [req setValue:kNPBiliUA forHTTPHeaderField:@"User-Agent"];
        [req setValue:referer ?: @"https://www.bilibili.com/" forHTTPHeaderField:@"Referer"];
        [req setValue:@"https://search.bilibili.com/" forHTTPHeaderField:@"Origin"];
        [req setValue:@"application/json, text/plain, */*" forHTTPHeaderField:@"Accept"];
        if (cookie.length) [req setValue:cookie forHTTPHeaderField:@"Cookie"];
        NSInteger st = 0; NSString *err = nil;
        NSData *data = NPBiliSyncData(req, &st, &err);
        if (err) { lastErr = err; continue; }
        if (st == 412 && attempt == 0) { lastErr = @"B站风控校验失败"; continue; }
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:[NSDictionary class]]) {
            lastErr = [NSString stringWithFormat:@"B站返回异常（HTTP %ld）", (long)st];
            continue;
        }
        NSDictionary *dict = json;
        NSInteger code = [dict[@"code"] integerValue];
        if (code != 0) {
            lastErr = [dict[@"message"] isKindOfClass:[NSString class]] ? dict[@"message"] : [NSString stringWithFormat:@"B站接口错误 %ld", (long)code];
            continue;
        }
        if (errOut) *errOut = nil;
        if ([dict[@"data"] isKindOfClass:[NSDictionary class]]) return dict[@"data"];
        if ([dict[@"result"] isKindOfClass:[NSDictionary class]]) return dict[@"result"];
        return @{};
    }
    if (errOut) *errOut = lastErr ?: @"B站请求失败";
    return nil;
}

static NSData *NPBiliGETData(NSString *urlString, NSString *referer, NSString **errOut) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) { if (errOut) *errOut = @"无效地址"; return nil; }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 20.0;
    [req setValue:kNPBiliUA forHTTPHeaderField:@"User-Agent"];
    [req setValue:referer ?: @"https://www.bilibili.com/" forHTTPHeaderField:@"Referer"];
    NSInteger st = 0; NSString *err = nil;
    NSData *data = NPBiliSyncData(req, &st, &err);
    if (err) { if (errOut) *errOut = err; return nil; }
    if (st != 200 || !data.length) {
        if (errOut) *errOut = [NSString stringWithFormat:@"B站弹幕接口返回 %ld", (long)st];
        return nil;
    }
    if (errOut) *errOut = nil;
    return data;
}

static NSString *NPBiliStripHTML(NSString *s) {
    if (!s.length) return @"";
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<[^>]+>" options:0 error:nil];
    NSString *r = [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@""];
    return NPXMLUnescape(r ?: @"");
}

static NSString *NPBiliNormalize(NSString *s) {
    if (!s.length) return @"";
    NSString *lower = s.lowercaseString;
    NSMutableString *out = [NSMutableString stringWithCapacity:lower.length];
    NSCharacterSet *alnum = [NSCharacterSet alphanumericCharacterSet];
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ([alnum characterIsMember:c] || (c >= 0x4E00 && c <= 0x9FFF)) [out appendFormat:@"%C", c];
    }
    return out;
}

static NSInteger NPBiliLCSLength(NSString *a, NSString *b) {
    if (!a.length || !b.length) return 0;
    NSUInteger n = MIN(a.length, (NSUInteger)80), m = MIN(b.length, (NSUInteger)80);
    int *prev = calloc(m + 1, sizeof(int));
    int *cur = calloc(m + 1, sizeof(int));
    NSInteger best = 0;
    for (NSUInteger i = 1; i <= n; i++) {
        unichar ca = [a characterAtIndex:i - 1];
        for (NSUInteger j = 1; j <= m; j++) {
            unichar cb = [b characterAtIndex:j - 1];
            if (ca == cb) {
                cur[j] = prev[j - 1] + 1;
                if (cur[j] > best) best = cur[j];
            } else {
                cur[j] = 0;
            }
        }
        int *tmp = prev; prev = cur; cur = tmp;
        memset(cur, 0, (m + 1) * sizeof(int));
    }
    free(prev); free(cur);
    return best;
}

static NSString *NPRegexFirstGroup(NSString *s, NSString *pattern, NSInteger group) {
    if (!s.length || !pattern.length) return nil;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
    if (!m || group >= (NSInteger)m.numberOfRanges) return nil;
    NSRange r = [m rangeAtIndex:(NSUInteger)group];
    if (r.location == NSNotFound) return nil;
    return [s substringWithRange:r];
}

static NSInteger NPChineseNumber(NSString *s) {
    if (!s.length) return 0;
    if ([s rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location == NSNotFound) {
        return [s integerValue];
    }
    NSDictionary<NSString *, NSNumber *> *digits = @{
        @"零": @0, @"一": @1, @"二": @2, @"两": @2, @"三": @3, @"四": @4,
        @"五": @5, @"六": @6, @"七": @7, @"八": @8, @"九": @9,
    };
    NSInteger total = 0, current = 0;
    for (NSUInteger i = 0; i < s.length; i++) {
        NSString *ch = [s substringWithRange:NSMakeRange(i, 1)];
        NSNumber *d = digits[ch];
        if (d) { current = d.integerValue; continue; }
        if ([ch isEqualToString:@"十"]) { total += (current > 0 ? current : 1) * 10; current = 0; continue; }
        if ([ch isEqualToString:@"百"]) { total += (current > 0 ? current : 1) * 100; current = 0; continue; }
        NSNumber *n = digits[ch];
        if (n) { current = n.integerValue; }
    }
    return total + current;
}

static NSInteger NPBiliNumberValue(NSString *s) {
    if (!s.length) return 0;
    NSInteger n = [s integerValue];
    return n > 0 ? n : NPChineseNumber(s);
}

static void NPBiliParseSeasonEpisode(NSString *name, NSInteger *seasonOut, NSInteger *epOut) {
    NSString *s = [name stringByDeletingPathExtension] ?: (name ?: @"");
    NSInteger season = 0, ep = 0;
    NSString *v = NPRegexFirstGroup(s, @"[Ss](\\d{1,2})[ ._-]*[Ee](\\d{1,3})", 1);
    if (!v) v = NPRegexFirstGroup(s, @"第\\s*(\\d{1,2}|[一二三四五六七八九十两]{1,2})\\s*季", 1);
    if (!v) v = NPRegexFirstGroup(s, @"[Ss][Ee][Aa][Ss][Oo][Nn][ ._-]*(\\d{1,2})", 1);
    if (v) season = NPBiliNumberValue(v);
    v = NPRegexFirstGroup(s, @"[Ss](\\d{1,2})[ ._-]*[Ee](\\d{1,3})", 2);
    if (!v) v = NPRegexFirstGroup(s, @"第\\s*(\\d{1,3}|[一二三四五六七八九十百零两]{1,3})\\s*[集话話期]", 1);
    if (!v) v = NPRegexFirstGroup(s, @"[Ee][Pp]?[ ._-]*(\\d{1,3})", 1);
    if (!v) v = NPRegexFirstGroup(s, @"[\\[【(（]\\s*(\\d{1,3})\\s*[\\]】)）]", 1);
    if (!v) v = NPRegexFirstGroup(s, @"[-_ ](\\d{1,3})(?:v\\d)?$", 1);
    if (v) ep = NPBiliNumberValue(v);
    if (season > 50) season = 0;
    if (ep > 999) ep = 0;
    if (seasonOut) *seasonOut = season;
    if (epOut) *epOut = ep;
}

static NSString *NPBiliSearchKeyword(NSString *name, NSInteger *seasonOut, NSInteger *epOut) {
    NSInteger season = 0, ep = 0;
    NPBiliParseSeasonEpisode(name, &season, &ep);
    if (seasonOut) *seasonOut = season;
    if (epOut) *epOut = ep;
    NSString *s = name ?: @"";
    NSString *ext = s.pathExtension;
    if (ext.length > 0 && ext.length <= 5) s = [s stringByDeletingPathExtension];
    // 去掉括号中的字幕组/分辨率信息
    NSRegularExpression *br = [NSRegularExpression regularExpressionWithPattern:@"[\\[【(（][^\\]】)）]*[\\]】)）]" options:0 error:nil];
    s = [br stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@" "];
    NSArray<NSString *> *patterns = @[
        @"[Ss]\\d{1,2}[ ._-]*[Ee]\\d{1,3}[话話集期]?",
        @"第\\s*(?:\\d{1,3}|[一二三四五六七八九十百零两]{1,3})\\s*[集话話期]",
        @"第\\s*(?:\\d{1,2}|[一二三四五六七八九十两]{1,2})\\s*季",
        @"[Ss][Ee][Aa][Ss][Oo][Nn][ ._-]*\\d{1,2}",
        @"[Ee][Pp]?[ ._-]*\\d{1,3}",
    ];
    for (NSString *pat in patterns) {
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pat options:NSRegularExpressionCaseInsensitive error:nil];
        s = [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@" "];
    }
    NSArray<NSString *> *tokens = @[@"1080p", @"720p", @"2160p", @"4k", @"60fps", @"x264", @"x265", @"h264", @"h265", @"hevc", @"10bit", @"hdr", @"web-dl", @"webdl", @"webrip", @"bluray", @"bdrip", @"remux", @"aac", @"dts", @"简体", @"繁体", @"中字", @"中文字幕", @"字幕", @"无修", @"无删减", @"end", @"fin"];
    for (NSString *t in tokens) {
        s = [s stringByReplacingOccurrencesOfString:t withString:@" " options:NSCaseInsensitiveSearch range:NSMakeRange(0, s.length)];
    }
    s = [s stringByReplacingOccurrencesOfString:@"." withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"-" withString:@" "];
    NSRegularExpression *trail = [NSRegularExpression regularExpressionWithPattern:@"\\s+\\d{1,3}$" options:0 error:nil];
    s = [trail stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@""];
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSRegularExpression *spaces = [NSRegularExpression regularExpressionWithPattern:@"\\s+" options:0 error:nil];
    s = [spaces stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@" "];
    return s;
}

static double NPBiliTitleScore(NSString *keyword, NSString *candidate, NSInteger season) {
    NSString *k = NPBiliNormalize(keyword);
    NSString *c = NPBiliNormalize(candidate);
    if (!k.length || !c.length) return -1.0;
    double score = 0.0;
    if ([c isEqualToString:k]) score = 100.0;
    else if ([c containsString:k]) score = 72.0 + 20.0 * (double)k.length / (double)c.length;
    else if ([k containsString:c]) score = 60.0 + 15.0 * (double)c.length / (double)k.length;
    else {
        NSInteger lcs = NPBiliLCSLength(k, c);
        score = 45.0 * (double)lcs / (double)k.length;
    }
    if (season > 0) {
        NSString *cn = @"零一二三四五六七八九十";
        NSString *cnNum = season >= 1 && season <= 10 ? [NSString stringWithFormat:@"%C", [cn characterAtIndex:(NSUInteger)season]] : [NSString stringWithFormat:@"%ld", (long)season];
        NSArray<NSString *> *marks = @[
            [NSString stringWithFormat:@"第%ld季", (long)season],
            [NSString stringWithFormat:@"第%@季", cnNum],
            [NSString stringWithFormat:@"season%ld", (long)season],
            [NSString stringWithFormat:@"s%ld", (long)season],
        ];
        for (NSString *m in marks) {
            if ([c containsString:m]) { score += 20.0; break; }
        }
    }
    return score;
}

static NSArray<NSDictionary *> *NPBiliSearchCandidates(NSString *keyword, NSString **errOut) {
    NSMutableArray<NSDictionary *> *cands = [NSMutableArray array];
    NSMutableCharacterSet *allowed = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
    [allowed removeCharactersInString:@"&+=?#"];
    NSString *enc = [keyword stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
    NSString *lastErr = nil;
    for (NSString *typ in @[@"media_bangumi", @"media_ft"]) {
        NSString *url = [NSString stringWithFormat:@"https://api.bilibili.com/x/web-interface/search/type?search_type=%@&keyword=%@&page=1", typ, enc];
        NSString *err = nil;
        id data = NPBiliGETJSON(url, @"https://search.bilibili.com/", &err);
        if (![data isKindOfClass:[NSDictionary class]]) { if (err.length) lastErr = err; continue; }
        NSArray *res = [data[@"result"] isKindOfClass:[NSArray class]] ? data[@"result"] : @[];
        for (NSDictionary *item in res) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *title = NPBiliStripHTML([item[@"title"] isKindOfClass:[NSString class]] ? item[@"title"] : @"");
            long long sid = [item[@"season_id"] longLongValue];
            if (sid <= 0) sid = [item[@"media_id"] longLongValue];
            NSArray *eps = [item[@"eps"] isKindOfClass:[NSArray class]] ? item[@"eps"] : @[];
            if (title.length && sid > 0) {
                [cands addObject:@{@"title": title, @"seasonId": @(sid), @"eps": eps}];
            }
        }
    }
    if (!cands.count && errOut) *errOut = lastErr.length ? lastErr : @"B站搜索无结果";
    else if (errOut) *errOut = nil;
    return cands;
}

static NSArray<NSDictionary *> *NPBiliAllEpisodes(NSDictionary *result) {
    NSMutableArray<NSDictionary *> *all = [NSMutableArray array];
    if (![result isKindOfClass:[NSDictionary class]]) return all;
    NSArray *eps = [result[@"episodes"] isKindOfClass:[NSArray class]] ? result[@"episodes"] : nil;
    for (NSDictionary *e in eps) if ([e isKindOfClass:[NSDictionary class]]) [all addObject:e];
    NSArray *sections = [result[@"section"] isKindOfClass:[NSArray class]] ? result[@"section"] : nil;
    for (NSDictionary *sec in sections) {
        if (![sec isKindOfClass:[NSDictionary class]]) continue;
        NSArray *seps = [sec[@"episodes"] isKindOfClass:[NSArray class]] ? sec[@"episodes"] : nil;
        for (NSDictionary *e in seps) if ([e isKindOfClass:[NSDictionary class]]) [all addObject:e];
    }
    return all;
}

static NSDictionary *NPBiliSeasonDetails(long long seasonId, long long epId, NSString **errOut) {
    NSString *url = nil;
    if (epId > 0) url = [NSString stringWithFormat:@"https://api.bilibili.com/pgc/view/web/season?ep_id=%lld", epId];
    else if (seasonId > 0) url = [NSString stringWithFormat:@"https://api.bilibili.com/pgc/view/web/season?season_id=%lld", seasonId];
    if (!url) { if (errOut) *errOut = @"无效的B站番剧编号"; return nil; }
    id data = NPBiliGETJSON(url, @"https://www.bilibili.com/", errOut);
    return [data isKindOfClass:[NSDictionary class]] ? data : nil;
}

static NSDictionary *NPBiliPickEpisode(NSDictionary *details, long long targetEpId, NSInteger expectedEp) {
    NSArray<NSDictionary *> *eps = NPBiliAllEpisodes(details);
    if (targetEpId > 0) {
        for (NSDictionary *e in eps) {
            if ([e[@"id"] longLongValue] == targetEpId || [e[@"ep_id"] longLongValue] == targetEpId) return e;
        }
    }
    if (!eps.count) return nil;
    if (expectedEp > 0) {
        for (NSDictionary *e in eps) {
            NSInteger idx = [e[@"title"] integerValue];
            if (idx <= 0) idx = [e[@"index_title"] integerValue];
            if (idx == expectedEp) return e;
        }
        if ((NSUInteger)expectedEp <= eps.count) return eps[(NSUInteger)expectedEp - 1];
    }
    return eps.firstObject;
}

static NSData *NPBiliFetchXMLForEpisode(NSDictionary *ep, NSString **errOut) {
    if (![ep isKindOfClass:[NSDictionary class]]) { if (errOut) *errOut = @"找不到对应剧集"; return nil; }
    long long cid = [ep[@"cid"] longLongValue];
    if (cid <= 0) {
        NSString *bvid = [ep[@"bvid"] isKindOfClass:[NSString class]] ? ep[@"bvid"] : nil;
        if (bvid.length) {
            NSString *e = nil;
            id v = NPBiliGETJSON([NSString stringWithFormat:@"https://api.bilibili.com/x/web-interface/view?bvid=%@", bvid], @"https://www.bilibili.com/", &e);
            if ([v isKindOfClass:[NSDictionary class]]) cid = [v[@"cid"] longLongValue];
        }
    }
    if (cid <= 0) { if (errOut) *errOut = @"找不到B站弹幕编号"; return nil; }
    return NPBiliGETData([NSString stringWithFormat:@"https://comment.bilibili.com/%lld.xml", cid], @"https://www.bilibili.com/", errOut);
}


#pragma mark - 腾讯视频公开弹幕源（无需注册/审核）

static NSString *NPXMLEscape(NSString *s) {
    if (!s.length) return @"";
    NSMutableString *r = [s mutableCopy];
    [r replaceOccurrencesOfString:@"&" withString:@"&amp;" options:0 range:NSMakeRange(0, r.length)];
    [r replaceOccurrencesOfString:@"<" withString:@"&lt;" options:0 range:NSMakeRange(0, r.length)];
    [r replaceOccurrencesOfString:@">" withString:@"&gt;" options:0 range:NSMakeRange(0, r.length)];
    [r replaceOccurrencesOfString:@"\"" withString:@"&quot;" options:0 range:NSMakeRange(0, r.length)];
    [r replaceOccurrencesOfString:@"'" withString:@"&apos;" options:0 range:NSMakeRange(0, r.length)];
    return r;
}

static id NPTencentRequestJSON(NSString *urlString, NSString *method, NSDictionary *body, NSString *referer, NSString **errOut) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) { if (errOut) *errOut = @"无效地址"; return nil; }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 25.0;
    req.HTTPMethod = method ?: @"GET";
    [req setValue:kNPBiliUA forHTTPHeaderField:@"User-Agent"];
    [req setValue:referer ?: @"https://v.qq.com/" forHTTPHeaderField:@"Referer"];
    [req setValue:@"https://v.qq.com" forHTTPHeaderField:@"Origin"];
    [req setValue:@".qq.com" forHTTPHeaderField:@"origin"];
    [req setValue:@"application/json, text/plain, */*" forHTTPHeaderField:@"Accept"];
    if (body) {
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        NSData *bd = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
        if (bd) req.HTTPBody = bd;
    }
    NSInteger st = 0; NSString *err = nil;
    NSData *data = NPBiliSyncData(req, &st, &err);
    if (err) { if (errOut) *errOut = err; return nil; }
    if (st != 200 || !data.length) {
        if (errOut) *errOut = [NSString stringWithFormat:@"腾讯视频接口返回 %ld", (long)st];
        return nil;
    }
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (errOut) *errOut = @"腾讯视频返回异常";
        return nil;
    }
    if (errOut) *errOut = nil;
    return json;
}

static NSArray<NSDictionary *> *NPTencentSearchItems(NSString *query, NSString **errOut) {
    NSString *url = @"https://pbaccess.video.qq.com/trpc.videosearch.mobile_search.HttpMobileRecall/MbSearchHttp";
    NSString *uuid = [NSString stringWithFormat:@"%08X-%08X", arc4random(), arc4random()];
    NSDictionary *payload = @{
        @"version": @"26022601",
        @"clientType": @1,
        @"filterValue": @"",
        @"uuid": uuid,
        @"retry": @0,
        @"query": query ?: @"",
        @"pagenum": @0,
        @"pagesize": @30,
        @"queryFrom": @0,
        @"isneedQc": @YES,
        @"featureList": @[@"DEFAULT_FEFEATURE", @"PC_WANT_EPISODE_V2", @"PC_WANT_EPISODE"],
    };
    NSString *err = nil;
    id json = NPTencentRequestJSON(url, @"POST", payload, @"https://v.qq.com/x/search/", &err);
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (errOut) *errOut = err ?: @"腾讯视频搜索失败";
        return @[];
    }
    NSDictionary *data = [json[@"data"] isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
    NSDictionary *nl = [data[@"normalList"] isKindOfClass:[NSDictionary class]] ? data[@"normalList"] : nil;
    NSArray *items = [nl[@"itemList"] isKindOfClass:[NSArray class]] ? nl[@"itemList"] : nil;
    if (!items.count) {
        if (errOut) *errOut = err.length ? err : @"腾讯视频搜索无结果";
        return @[];
    }
    if (errOut) *errOut = nil;
    return items;
}

static NSArray<NSDictionary *> *NPTencentAlbumsFromItems(NSArray<NSDictionary *> *items) {
    NSMutableArray<NSDictionary *> *albums = [NSMutableArray array];
    for (NSDictionary *it in items) {
        if (![it isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *doc = [it[@"doc"] isKindOfClass:[NSDictionary class]] ? it[@"doc"] : nil;
        NSDictionary *vi = [it[@"videoInfo"] isKindOfClass:[NSDictionary class]] ? it[@"videoInfo"] : nil;
        if ([doc[@"dataType"] integerValue] != 2 || !vi) continue;
        NSString *title = NPBiliStripHTML([vi[@"title"] isKindOfClass:[NSString class]] ? vi[@"title"] : @"");
        if (!title.length) continue;
        NSMutableArray<NSDictionary *> *eps = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        for (NSString *key in @[@"episodeSites", @"playSites"]) {
            NSArray *sites = [vi[key] isKindOfClass:[NSArray class]] ? vi[key] : nil;
            for (NSDictionary *site in sites) {
                if (![site isKindOfClass:[NSDictionary class]]) continue;
                NSArray *list = [site[@"episodeInfoList"] isKindOfClass:[NSArray class]] ? site[@"episodeInfoList"] : nil;
                for (NSDictionary *e in list) {
                    if (![e isKindOfClass:[NSDictionary class]]) continue;
                    NSString *vid = [e[@"id"] isKindOfClass:[NSString class]] ? e[@"id"] : nil;
                    if (!vid.length || [seen containsObject:vid]) continue;
                    NSString *ept = [e[@"title"] isKindOfClass:[NSString class]] ? e[@"title"] : @"";
                    if (!ept.length || [ept containsString:@"..."]) continue;
                    [seen addObject:vid];
                    [eps addObject:@{
                        @"vid": vid,
                        @"title": ept,
                        @"duration": @([e[@"duration"] doubleValue]),
                    }];
                }
            }
        }
        if (eps.count) {
            [albums addObject:@{
                @"id": [doc[@"id"] isKindOfClass:[NSString class]] ? doc[@"id"] : @"",
                @"title": title,
                @"episodes": eps,
            }];
        }
    }
    return albums;
}

static NSArray<NSDictionary *> *NPTencentVideosFromItems(NSArray<NSDictionary *> *items) {
    NSMutableArray<NSDictionary *> *videos = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSDictionary *it in items) {
        if (![it isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *doc = [it[@"doc"] isKindOfClass:[NSDictionary class]] ? it[@"doc"] : nil;
        NSDictionary *vi = [it[@"videoInfo"] isKindOfClass:[NSDictionary class]] ? it[@"videoInfo"] : nil;
        if ([doc[@"dataType"] integerValue] != 1 || !vi) continue;
        NSString *vid = [doc[@"id"] isKindOfClass:[NSString class]] ? doc[@"id"] : nil;
        if (!vid.length || [seen containsObject:vid]) continue;
        [seen addObject:vid];
        NSString *title = NPBiliStripHTML([vi[@"title"] isKindOfClass:[NSString class]] ? vi[@"title"] : @"");
        if (!title.length) continue;
        NSDictionary *vd = [vi[@"videoDoc"] isKindOfClass:[NSDictionary class]] ? vi[@"videoDoc"] : nil;
        double dur = [vd[@"timeLong"] doubleValue];
        [videos addObject:@{@"vid": vid, @"title": title, @"duration": @(dur)}];
    }
    return videos;
}

static NSArray<NSString *> *NPTencentAlbumVideoIds(NSString *albumId, NSString **errOut) {
    if (!albumId.length) { if (errOut) *errOut = @"无效的腾讯专辑编号"; return @[]; }
    NSString *enc = [albumId stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]] ?: albumId;
    NSString *urlString = [NSString stringWithFormat:@"https://node.video.qq.com/x/api/float_vinfo2?cid=%@", enc];
    NSString *err = nil;
    id json = NPTencentRequestJSON(urlString, @"GET", nil, @"https://v.qq.com/", &err);
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (errOut) *errOut = err ?: @"腾讯专辑信息获取失败";
        return @[];
    }
    NSDictionary *c = [json[@"c"] isKindOfClass:[NSDictionary class]] ? json[@"c"] : nil;
    NSArray *raw = [c[@"video_ids"] isKindOfClass:[NSArray class]] ? c[@"video_ids"] : nil;
    NSMutableArray<NSString *> *vids = [NSMutableArray array];
    for (id v in raw) {
        if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) [vids addObject:v];
    }
    if (!vids.count) {
        if (errOut) *errOut = @"腾讯专辑没有可用剧集";
        return @[];
    }
    if (errOut) *errOut = nil;
    return vids;
}

static NSDictionary *NPTencentPickEpisode(NSDictionary *album, NSInteger expectedEp) {
    NSArray *eps = [album[@"episodes"] isKindOfClass:[NSArray class]] ? album[@"episodes"] : nil;
    if (!eps.count) return nil;
    if (expectedEp > 0) {
        for (NSDictionary *e in eps) {
            if (![e isKindOfClass:[NSDictionary class]]) continue;
            NSString *t = [e[@"title"] isKindOfClass:[NSString class]] ? e[@"title"] : @"";
            NSInteger idx = [[t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] integerValue];
            if (idx == expectedEp) return e;
        }
        if ((NSUInteger)expectedEp <= eps.count) {
            NSDictionary *e = eps[(NSUInteger)expectedEp - 1];
            if ([e isKindOfClass:[NSDictionary class]]) return e;
        }
        return nil;
    }
    return [eps.firstObject isKindOfClass:[NSDictionary class]] ? eps.firstObject : nil;
}

static void NPTencentAppendDanmakuXML(NSMutableString *xml, NSDictionary *it) {
    if (![it isKindOfClass:[NSDictionary class]]) return;
    id contentObj = it[@"content"];
    if (![contentObj isKindOfClass:[NSString class]] || ![(NSString *)contentObj length]) return;
    NSString *content = (NSString *)contentObj;
    double sec = [it[@"time_offset"] doubleValue] / 1000.0;
    NSInteger mode = 1;
    long color = 16777215;
    NSDictionary *style = nil;
    id cs = it[@"content_style"];
    if ([cs isKindOfClass:[NSDictionary class]]) style = cs;
    else if ([cs isKindOfClass:[NSString class]] && [(NSString *)cs length]) {
        id p = [NSJSONSerialization JSONObjectWithData:[(NSString *)cs dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        if ([p isKindOfClass:[NSDictionary class]]) style = p;
    }
    if (style) {
        NSString *hex = nil;
        id gc = style[@"gradient_colors"];
        if ([gc isKindOfClass:[NSArray class]] && [gc count] > 0 && [gc[0] isKindOfClass:[NSString class]]) hex = gc[0];
        if (!hex.length && [style[@"color"] isKindOfClass:[NSString class]]) hex = style[@"color"];
        if (hex.length) {
            NSString *h = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
            if (h.length >= 6) {
                unsigned int v = 0;
                NSScanner *sc = [NSScanner scannerWithString:[h substringToIndex:6]];
                if ([sc scanHexInt:&v]) color = (long)v;
            }
        }
        if ([style[@"position"] integerValue] == 1) mode = 5;
    }
    [xml appendFormat:@"<d p=\"%.3f,%ld,25,%ld,0,0,0,0\">%@</d>", sec, (long)mode, color, NPXMLEscape(content)];
}

static NSData *NPTencentFetchDanmakuXML(NSString *vid, NSString **errOut) {
    if (!vid.length) { if (errOut) *errOut = @"无效的腾讯视频编号"; return nil; }
    NSString *baseURL = [NSString stringWithFormat:@"https://dm.video.qq.com/barrage/base/%@", vid];
    NSString *err = nil;
    id base = NPTencentRequestJSON(baseURL, @"GET", nil, @"https://v.qq.com/", &err);
    if (![base isKindOfClass:[NSDictionary class]]) { if (errOut) *errOut = err ?: @"腾讯视频弹幕接口失败"; return nil; }
    NSDictionary *segIndex = [base[@"segment_index"] isKindOfClass:[NSDictionary class]] ? base[@"segment_index"] : nil;
    if (!segIndex.count) { if (errOut) *errOut = @"该视频没有弹幕分段"; return nil; }
    NSArray<NSString *> *keys = [segIndex.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSInteger va = [a integerValue], vb = [b integerValue];
        if (va < vb) return NSOrderedAscending;
        if (va > vb) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSMutableArray<NSString *> *chunks = [NSMutableArray arrayWithCapacity:keys.count];
    for (NSUInteger i = 0; i < keys.count; i++) [chunks addObject:@""];
    dispatch_group_t group = dispatch_group_create();
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSDictionary *seg = [segIndex[keys[i]] isKindOfClass:[NSDictionary class]] ? segIndex[keys[i]] : nil;
        NSString *name = [seg[@"segment_name"] isKindOfClass:[NSString class]] ? seg[@"segment_name"] : nil;
        if (!name.length) continue;
        NSString *urlString = [NSString stringWithFormat:@"https://dm.video.qq.com/barrage/segment/%@/%@", vid, name];
        NSURL *url = [NSURL URLWithString:urlString];
        if (!url) continue;
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
        req.timeoutInterval = 15.0;
        [req setValue:kNPBiliUA forHTTPHeaderField:@"User-Agent"];
        [req setValue:@"https://v.qq.com/" forHTTPHeaderField:@"Referer"];
        dispatch_group_enter(group);
        NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (data.length && !error) {
                id j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                NSArray *list = [j isKindOfClass:[NSDictionary class]] && [j[@"barrage_list"] isKindOfClass:[NSArray class]] ? j[@"barrage_list"] : nil;
                if (list.count) {
                    NSMutableString *xml = [NSMutableString string];
                    for (NSDictionary *it in list) NPTencentAppendDanmakuXML(xml, it);
                    @synchronized(chunks) {
                        if (i < chunks.count) chunks[i] = xml ?: @"";
                    }
                }
            }
            dispatch_group_leave(group);
        }];
        [task resume];
    }
    long waitResult = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(90 * NSEC_PER_SEC)));
    NSMutableString *out = [NSMutableString stringWithString:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?><i>"];
    for (NSString *c in chunks) if (c.length) [out appendString:c];
    [out appendString:@"</i>"];
    if (waitResult != 0 && out.length < 80) { if (errOut) *errOut = @"腾讯视频弹幕请求超时"; return nil; }
    if (errOut) *errOut = nil;
    return [out dataUsingEncoding:NSUTF8StringEncoding];
}

static BOOL NPBiliTitleMatchesEpisode(NSString *title, NSInteger ep) {
    if (ep <= 0) return YES;
    if (!title.length) return NO;
    NSString *p1 = [NSString stringWithFormat:@"第\\s*0*%ld\\s*[集话話期回]", (long)ep];
    if (NPRegexFirstGroup(title, p1, 0)) return YES;
    NSString *p2 = [NSString stringWithFormat:@"(?:^|[^A-Za-z])[Ee][Pp]?\\s*0*%ld(?:[^0-9]|$)", (long)ep];
    if (NPRegexFirstGroup(title, p2, 0)) return YES;
    NSString *p3 = [NSString stringWithFormat:@"(?:^|[-_ ])0*%ld(?:[^0-9]|$)", (long)ep];
    if (NPRegexFirstGroup(title, p3, 0)) return YES;
    return NO;
}

static double NPBiliDurationSeconds(id value) {
    if ([value isKindOfClass:[NSNumber class]]) return [value doubleValue];
    if (![value isKindOfClass:[NSString class]]) return 0;
    NSArray<NSString *> *parts = [(NSString *)value componentsSeparatedByString:@":"];
    double total = 0;
    for (NSString *p in parts) {
        if (!p.length) continue;
        total = total * 60.0 + [p doubleValue];
    }
    return total;
}

static NSString *NPTencentSeasonText(NSInteger season) {
    NSArray<NSString *> *cn = @[@"零", @"一", @"二", @"三", @"四", @"五", @"六", @"七", @"八", @"九", @"十"];
    if (season >= 1 && season <= 10) return cn[(NSUInteger)season];
    return [NSString stringWithFormat:@"%ld", (long)season];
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

- (NSArray<NSString *> *)cachePathCandidatesForURL:(NSURL *)url name:(NSString *)name {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    void (^addKey)(NSString *) = ^(NSString *k) {
        if (k.length && ![keys containsObject:k]) [keys addObject:k];
    };
    addKey(url.absoluteString ?: @"");
    if (url.isFileURL && url.path.length) {
        NSString *path = url.path;
        addKey([NSURL fileURLWithPath:path].absoluteString);
        if ([path hasPrefix:@"/private/var/"]) {
            NSString *p2 = [path substringFromIndex:8]; // 去掉 /private
            addKey([NSURL fileURLWithPath:p2].absoluteString);
        } else if ([path hasPrefix:@"/var/"]) {
            NSString *p2 = [@"/private" stringByAppendingString:path];
            addKey([NSURL fileURLWithPath:p2].absoluteString);
        }
        addKey(path.lastPathComponent ?: @"");
    }
    addKey(name ?: @"");
    addKey([(name ?: @"") lastPathComponent]);
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSString *k in keys) {
        NSString *file = [NPMD5Hex([k dataUsingEncoding:NSUTF8StringEncoding]) stringByAppendingString:@".json"];
        NSString *full = [self.cacheDir stringByAppendingPathComponent:file];
        if (![paths containsObject:full]) [paths addObject:full];
    }
    return paths;
}

- (NSString *)cachePathForURL:(NSURL *)url name:(NSString *)name {
    NSArray<NSString *> *cands = [self cachePathCandidatesForURL:url name:name];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in cands) {
        if ([fm fileExistsAtPath:p]) return p;
    }
    return cands.firstObject;
}

- (NSString *)cacheSourceForPath:(NSString *)path {
    NSString *side = [path stringByAppendingString:@".source"];
    NSString *src = [NSString stringWithContentsOfFile:side encoding:NSUTF8StringEncoding error:nil];
    src = [src stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (src.length) return src;
    return @"public";
}

- (void)writeCacheSource:(NSString *)source forPath:(NSString *)path {
    if (!path.length || !source.length) return;
    [source writeToFile:[path stringByAppendingString:@".source"]
               atomically:YES
                 encoding:NSUTF8StringEncoding
                    error:nil];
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

- (void)startPublicMatchForOverlay:(NPDanmakuOverlayView *)overlay name:(NSString *)name generation:(NSInteger)gen {
    NPDanmakuSettings *st = [NPDanmakuSettings shared];
    if (st.bilibiliEnabled) {
        [self matchBilibiliForOverlay:overlay name:name generation:gen];
        return;
    }
    if (st.tencentEnabled) {
        [self matchTencentForOverlay:overlay name:name generation:gen];
        return;
    }
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration == gen)
            NPDanmakuShowToast(@"在线弹幕源已全部关闭（双指长按屏幕 → 弹幕设置）");
    });
}

- (void)fallbackToTencentForOverlay:(NPDanmakuOverlayView *)overlay name:(NSString *)name generation:(NSInteger)gen {
    NPDanmakuSettings *st = [NPDanmakuSettings shared];
    if (st.tencentEnabled) {
        [self matchTencentForOverlay:overlay name:name generation:gen];
        return;
    }
    if (st.bilibiliEnabled) {
        [self matchBilibiliUGForOverlay:overlay name:name generation:gen];
        return;
    }
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration == gen)
            NPDanmakuShowToast(@"未匹配到弹幕（双指长按屏幕可手动搜索）");
    });
}

- (void)fallbackToBilibiliUGForOverlay:(NPDanmakuOverlayView *)overlay name:(NSString *)name generation:(NSInteger)gen {
    NPDanmakuSettings *st = [NPDanmakuSettings shared];
    if (st.bilibiliEnabled) {
        [self matchBilibiliUGForOverlay:overlay name:name generation:gen];
        return;
    }
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration == gen) {
            NSString *msg = (!st.bilibiliEnabled && !st.tencentEnabled)
                ? @"在线弹幕源已全部关闭（双指长按屏幕 → 弹幕设置）"
                : @"未匹配到弹幕（可开启另一弹幕源或双指长按手动搜索）";
            NPDanmakuShowToast(msg);
        }
    });
}

- (BOOL)isCacheSourceEnabled:(NSString *)src {
    NPDanmakuSettings *st = [NPDanmakuSettings shared];
    if ([src isEqualToString:@"bilibili"]) return st.bilibiliEnabled;
    if ([src isEqualToString:@"tencent"]) return st.tencentEnabled;
    if ([src isEqualToString:@"public"]) return st.bilibiliEnabled || st.tencentEnabled;
    if ([src isEqualToString:@"dandanplay"]) return st.appId.length > 0 && st.appSecret.length > 0;
    return YES;
}

- (void)loadForOverlay:(NPDanmakuOverlayView *)overlay forceOnline:(BOOL)forceOnline {
    [self loadForOverlay:overlay forceOnline:forceOnline ignoreAutoMatch:NO];
}

- (void)reloadForSourceEnabled:(NPDanmakuOverlayView *)overlay {
    [self loadForOverlay:overlay forceOnline:NO ignoreAutoMatch:YES];
}

- (void)loadForOverlay:(NPDanmakuOverlayView *)overlay forceOnline:(BOOL)forceOnline ignoreAutoMatch:(BOOL)ignoreAutoMatch {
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
                        [strongOverlay applyItems:items source:@"local"];
                        NPDanmakuShowToast([NSString stringWithFormat:@"已加载本地弹幕 · %@（%lu 条）", localPath.lastPathComponent, (unsigned long)items.count]);
                    });
                    return;
                }
            }
            // 2. 缓存
            NSString *cachePath = [self cachePathForURL:url name:name];
            if (cachePath.length) {
                NSString *cacheSource = [self cacheSourceForPath:cachePath];
                if ([self isCacheSourceEnabled:cacheSource]) {
                    NSData *data = [NSData dataWithContentsOfFile:cachePath];
                    if (data.length) {
                        NSArray<NPDanmakuItem *> *items = [NPDanmakuLoader parseData:data fileName:name];
                        if (items.count > 0) {
                            dispatch_async(dispatch_get_main_queue(), ^{
                                if (strongOverlay.loadGeneration != gen) return;
                                [strongOverlay applyItems:items source:cacheSource];
                                NPDanmakuShowToast([NSString stringWithFormat:@"已加载缓存弹幕（%lu 条）", (unsigned long)items.count]);
                            });
                            return;
                        }
                    }
                }
            }
        }

        NPDanmakuSettings *st = [NPDanmakuSettings shared];
        if (!st.autoMatch && !forceOnline && !ignoreAutoMatch) return;
        if (!st.appId.length || !st.appSecret.length) {
            [self startPublicMatchForOverlay:strongOverlay name:name generation:gen];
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
                [self startPublicMatchForOverlay:strongOverlay name:name generation:gen];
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
                [self startPublicMatchForOverlay:strongOverlay name:name generation:gen];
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

#pragma mark B站自动匹配 / 获取

- (void)matchBilibiliForOverlay:(NPDanmakuOverlayView *)overlay name:(NSString *)name generation:(NSInteger)gen {
    if (![NPDanmakuSettings shared].bilibiliEnabled) {
        [self fallbackToTencentForOverlay:overlay name:name generation:gen];
        return;
    }
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration == gen) NPDanmakuShowToast(@"正在匹配B站弹幕…");
    });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NPDanmakuOverlayView *strongOverlay = weakOverlay;
        if (!strongOverlay || strongOverlay.loadGeneration != gen) return;
        NSInteger season = 0, ep = 0;
        NSString *keyword = NPBiliSearchKeyword(name ?: @"", &season, &ep);
        if (!keyword.length) {
            [self fallbackToTencentForOverlay:strongOverlay name:name generation:gen];
            return;
        }
        NSString *err = nil;
        NSArray<NSDictionary *> *cands = NPBiliSearchCandidates(keyword, &err);
        if (!cands.count) {
            // 用原始文件名再试一次（去掉扩展名）
            NSString *fallback = [(name ?: @"") stringByDeletingPathExtension];
            if (fallback.length && ![fallback isEqualToString:keyword]) cands = NPBiliSearchCandidates(fallback, &err);
            if (!cands.count) {
                [self fallbackToTencentForOverlay:strongOverlay name:name generation:gen];
                return;
            }
        }
        NSDictionary *best = nil;
        double bestScore = -1.0;
        for (NSDictionary *c in cands) {
            double score = NPBiliTitleScore(keyword, c[@"title"] ?: @"", season);
            if ([c[@"eps"] isKindOfClass:[NSArray class]] && [c[@"eps"] count] > 0) score += 2.0;
            if (score > bestScore) { bestScore = score; best = c; }
        }
        if (!best || bestScore < 28.0) {
            [self fallbackToTencentForOverlay:strongOverlay name:name generation:gen];
            return;
        }
        [self fetchBilibiliEpisodeWithEpId:0
                                  seasonId:[best[@"seasonId"] longLongValue]
                                     title:best[@"title"] ?: @""
                                   overlay:strongOverlay
                                generation:gen
                                 saveCache:YES
                               expectedEp:ep
                     allowTencentFallback:YES];
    });
}

- (void)fetchBilibiliEpisodeWithEpId:(long long)epId
                            seasonId:(long long)seasonId
                               title:(NSString *)title
                             overlay:(NPDanmakuOverlayView *)overlay
                          generation:(NSInteger)gen
                           saveCache:(BOOL)saveCache
                         expectedEp:(NSInteger)expectedEp
               allowTencentFallback:(BOOL)allowTencentFallback {
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration == gen) NPDanmakuShowToast(@"正在获取B站弹幕…");
    });
    NSString *err = nil;
    NSDictionary *details = NPBiliSeasonDetails(seasonId, epId, &err);
    NSDictionary *epObj = NPBiliPickEpisode(details, epId, expectedEp);
    NSData *raw = nil;
    if (epObj) raw = NPBiliFetchXMLForEpisode(epObj, &err);
    NSArray<NPDanmakuItem *> *items = raw.length ? [NPDanmakuLoader parseData:raw fileName:overlay.videoName] : @[];
    if (!items.count) {
        if (allowTencentFallback) {
            [self fallbackToTencentForOverlay:overlay name:overlay.videoName ?: @"" generation:gen];
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakOverlay.loadGeneration == gen)
                NPDanmakuShowToast([NSString stringWithFormat:@"B站弹幕加载失败%@", err.length ? [NSString stringWithFormat:@"：%@", err] : @"：没有可用弹幕"]);
        });
        return;
    }
    if (saveCache && raw.length) {
        NSString *cachePath = [self cachePathForURL:overlay.videoURL name:overlay.videoName];
        if (cachePath.length) {
            [raw writeToFile:cachePath atomically:YES];
            [self writeCacheSource:@"bilibili" forPath:cachePath];
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration != gen) return;
        [weakOverlay applyItems:items source:@"bilibili"];
        NPDanmakuShowToast([NSString stringWithFormat:@"已加载B站弹幕 · %@（%lu 条）", title.length ? title : @"当前视频", (unsigned long)items.count]);
    });
}

- (void)loadBilibiliEpisodeId:(long long)epId seasonId:(long long)seasonId title:(NSString *)title overlay:(NPDanmakuOverlayView *)overlay {
    if (!overlay || epId <= 0) return;
    overlay.loadGeneration += 1;
    NSInteger gen = overlay.loadGeneration;
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NPDanmakuOverlayView *strongOverlay = weakOverlay;
        if (!strongOverlay || strongOverlay.loadGeneration != gen) return;
        [self fetchBilibiliEpisodeWithEpId:epId seasonId:seasonId title:title overlay:strongOverlay generation:gen saveCache:YES expectedEp:0 allowTencentFallback:NO];
    });
}

- (void)loadSearchResult:(NSDictionary *)r overlay:(NPDanmakuOverlayView *)overlay {
    if (!r || !overlay) return;
    if ([r[@"source"] isEqualToString:@"bilibili"]) {
        [self loadBilibiliEpisodeId:[r[@"biliEpId"] longLongValue]
                           seasonId:[r[@"biliSeasonId"] longLongValue]
                              title:r[@"title"] ?: @""
                            overlay:overlay];
    } else if ([r[@"source"] isEqualToString:@"tencent"]) {
        [self loadTencentVid:r[@"txVid"] ?: @"" title:r[@"title"] ?: @"" overlay:overlay];
    } else {
        long long eid = [r[@"episodeId"] longLongValue];
        if (eid > 0) [self loadEpisode:eid title:r[@"title"] ?: @"" overlay:overlay];
    }
}

- (void)searchBilibiliEpisodes:(NSString *)keyword completion:(void (^)(NSArray<NSDictionary *> * _Nullable, NSString * _Nullable))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *err = nil;
        NSArray<NSDictionary *> *cands = NPBiliSearchCandidates(keyword, &err);
        NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
        NSInteger candUsed = 0;
        for (NSDictionary *c in cands) {
            if (candUsed >= 6 || results.count >= 120) break;
            NSArray *eps = [c[@"eps"] isKindOfClass:[NSArray class]] ? c[@"eps"] : @[];
            if (!eps.count) continue;
            candUsed++;
            NSString *animeTitle = c[@"title"] ?: @"";
            long long seasonId = [c[@"seasonId"] longLongValue];
            for (NSDictionary *e in eps) {
                if (![e isKindOfClass:[NSDictionary class]] || results.count >= 120) break;
                long long eid = [e[@"id"] longLongValue];
                if (eid <= 0) eid = [e[@"ep_id"] longLongValue];
                if (eid <= 0) continue;
                NSString *indexTitle = [e[@"index_title"] isKindOfClass:[NSString class]] ? e[@"index_title"] : ([e[@"title"] isKindOfClass:[NSString class]] ? e[@"title"] : @"");
                NSString *longTitle = [e[@"long_title"] isKindOfClass:[NSString class]] ? e[@"long_title"] : @"";
                NSString *epTitle = longTitle.length ? [NSString stringWithFormat:@"%@ %@", indexTitle, longTitle] : indexTitle;
                NSString *full = epTitle.length ? [NSString stringWithFormat:@"%@ - %@", animeTitle, epTitle] : animeTitle;
                [results addObject:@{
                    @"source": @"bilibili",
                    @"biliEpId": @(eid),
                    @"biliSeasonId": @(seasonId),
                    @"animeTitle": animeTitle,
                    @"episodeTitle": epTitle,
                    @"title": full,
                }];
            }
        }
        if (!results.count) {
            NSInteger fetched = 0;
            for (NSDictionary *c in cands) {
                if (fetched >= 3 || results.count >= 120) break;
                NSArray *eps = [c[@"eps"] isKindOfClass:[NSArray class]] ? c[@"eps"] : @[];
                if (eps.count) continue;
                fetched++;
                NSString *e2 = nil;
                NSDictionary *det = NPBiliSeasonDetails([c[@"seasonId"] longLongValue], 0, &e2);
                NSArray<NSDictionary *> *all = NPBiliAllEpisodes(det);
                NSString *animeTitle = (det[@"title"] ?: c[@"title"]) ?: @"";
                long long seasonId = [c[@"seasonId"] longLongValue];
                for (NSDictionary *e in all) {
                    if (results.count >= 120) break;
                    long long eid = [e[@"id"] longLongValue];
                    if (eid <= 0) eid = [e[@"ep_id"] longLongValue];
                    if (eid <= 0) continue;
                    NSString *indexTitle = [e[@"title"] isKindOfClass:[NSString class]] ? e[@"title"] : @"";
                    NSString *longTitle = [e[@"long_title"] isKindOfClass:[NSString class]] ? e[@"long_title"] : @"";
                    NSString *epTitle = longTitle.length ? [NSString stringWithFormat:@"%@ %@", indexTitle, longTitle] : indexTitle;
                    NSString *full = epTitle.length ? [NSString stringWithFormat:@"%@ - %@", animeTitle, epTitle] : animeTitle;
                    [results addObject:@{
                        @"source": @"bilibili",
                        @"biliEpId": @(eid),
                        @"biliSeasonId": @(seasonId),
                        @"animeTitle": animeTitle,
                        @"episodeTitle": epTitle,
                        @"title": full,
                    }];
                }
            }
        }
        if (completion) completion(results.count ? results : nil, results.count ? nil : (err.length ? err : @"没有找到相关番剧"));
    });
}

#pragma mark 腾讯视频自动匹配 / 获取

- (void)matchTencentForOverlay:(NPDanmakuOverlayView *)overlay name:(NSString *)name generation:(NSInteger)gen {
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration == gen) NPDanmakuShowToast(@"正在匹配腾讯视频弹幕…");
    });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NPDanmakuOverlayView *strongOverlay = weakOverlay;
        if (!strongOverlay || strongOverlay.loadGeneration != gen) return;
        NSInteger season = 0, ep = 0;
        NSString *keyword = NPBiliSearchKeyword(name ?: @"", &season, &ep);
        if (!keyword.length) {
            [self fallbackToBilibiliUGForOverlay:strongOverlay name:name generation:gen];
            return;
        }
        NSString *query = keyword;
        if (season > 0) query = [keyword stringByAppendingFormat:@" 第%@季", NPTencentSeasonText(season)];
        NSString *err = nil;
        NSArray<NSDictionary *> *items = NPTencentSearchItems(query, &err);
        if (!items.count && ![query isEqualToString:keyword]) items = NPTencentSearchItems(keyword, &err);
        NSArray<NSDictionary *> *albums = NPTencentAlbumsFromItems(items);
        NSDictionary *bestAlbum = nil;
        double bestScore = -1.0;
        for (NSDictionary *a in albums) {
            double sc = NPBiliTitleScore(keyword, a[@"title"] ?: @"", season);
            if (sc > bestScore) { bestScore = sc; bestAlbum = a; }
        }
        if (bestAlbum && bestScore >= 30.0) {
            NSDictionary *epObj = NPTencentPickEpisode(bestAlbum, ep);
            NSString *vid = [epObj[@"vid"] isKindOfClass:[NSString class]] ? epObj[@"vid"] : nil;
            NSString *epTitle = [epObj[@"title"] isKindOfClass:[NSString class]] ? epObj[@"title"] : @"";
            if (!vid.length) {
                // 搜索接口只返回前几集预览；用专辑接口拿完整剧集列表
                NSString *albumId = [bestAlbum[@"id"] isKindOfClass:[NSString class]] ? bestAlbum[@"id"] : @"";
                NSString *albumErr = nil;
                NSArray<NSString *> *vids = NPTencentAlbumVideoIds(albumId, &albumErr);
                if (vids.count) {
                    NSInteger idx = ep > 0 ? ep - 1 : 0;
                    if (idx >= 0 && (NSUInteger)idx < vids.count) {
                        vid = vids[(NSUInteger)idx];
                        epTitle = ep > 0 ? [NSString stringWithFormat:@"第%ld集", (long)ep] : @"第1集";
                    }
                }
            }
            if (vid.length) {
                NSString *title = [NSString stringWithFormat:@"%@ %@", bestAlbum[@"title"] ?: @"", epTitle.length ? epTitle : @"第1集"];
                [self fetchTencentVid:vid title:title overlay:strongOverlay generation:gen saveCache:YES];
                return;
            }
        }
        // 没有找到专辑时，退而求其次匹配单个视频（要求标题高度相关）
        NSArray<NSDictionary *> *videos = NPTencentVideosFromItems(items);
        NSDictionary *bestVideo = nil;
        bestScore = -1.0;
        for (NSDictionary *v in videos) {
            double sc = NPBiliTitleScore(keyword, v[@"title"] ?: @"", season);
            if ([v[@"duration"] doubleValue] < 30.0) sc -= 20.0;
            if (sc > bestScore) { bestScore = sc; bestVideo = v; }
        }
        if (bestVideo && bestScore >= 50.0) {
            [self fetchTencentVid:bestVideo[@"vid"] title:bestVideo[@"title"] ?: @"" overlay:strongOverlay generation:gen saveCache:YES];
            return;
        }
        if ([NPDanmakuSettings shared].bilibiliEnabled) {
            [self fallbackToBilibiliUGForOverlay:strongOverlay name:name generation:gen];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (strongOverlay.loadGeneration == gen)
                    NPDanmakuShowToast([NSString stringWithFormat:@"腾讯视频未匹配到弹幕%@", err.length ? [NSString stringWithFormat:@"（%@）", err] : @"（可开启B站弹幕源或双指长按手动搜索）"]);
            });
        }
    });
}

- (void)fetchTencentVid:(NSString *)vid
                  title:(NSString *)title
                overlay:(NPDanmakuOverlayView *)overlay
             generation:(NSInteger)gen
              saveCache:(BOOL)saveCache {
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration == gen) NPDanmakuShowToast(@"正在获取腾讯视频弹幕…");
    });
    NSString *err = nil;
    NSData *raw = NPTencentFetchDanmakuXML(vid, &err);
    NSArray<NPDanmakuItem *> *items = raw.length ? [NPDanmakuLoader parseData:raw fileName:overlay.videoName] : @[];
    if (!items.count) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakOverlay.loadGeneration == gen)
                NPDanmakuShowToast([NSString stringWithFormat:@"腾讯视频弹幕加载失败%@", err.length ? [NSString stringWithFormat:@"：%@", err] : @"：没有可用弹幕"]);
        });
        return;
    }
    if (saveCache && raw.length) {
        NSString *cachePath = [self cachePathForURL:overlay.videoURL name:overlay.videoName];
        if (cachePath.length) {
            [raw writeToFile:cachePath atomically:YES];
            [self writeCacheSource:@"tencent" forPath:cachePath];
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration != gen) return;
        [weakOverlay applyItems:items source:@"tencent"];
        NPDanmakuShowToast([NSString stringWithFormat:@"已加载腾讯视频弹幕 · %@（%lu 条）", title.length ? title : @"当前视频", (unsigned long)items.count]);
    });
}

- (void)loadTencentVid:(NSString *)vid title:(NSString *)title overlay:(NPDanmakuOverlayView *)overlay {
    if (!overlay || !vid.length) return;
    overlay.loadGeneration += 1;
    NSInteger gen = overlay.loadGeneration;
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NPDanmakuOverlayView *strongOverlay = weakOverlay;
        if (!strongOverlay || strongOverlay.loadGeneration != gen) return;
        [self fetchTencentVid:vid title:title overlay:strongOverlay generation:gen saveCache:YES];
    });
}

- (void)searchTencentEpisodes:(NSString *)keyword completion:(void (^)(NSArray<NSDictionary *> * _Nullable, NSString * _Nullable))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *err = nil;
        NSArray<NSDictionary *> *items = NPTencentSearchItems(keyword, &err);
        NSArray<NSDictionary *> *albums = NPTencentAlbumsFromItems(items);
        NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
        NSInteger albumUsed = 0;
        for (NSDictionary *album in albums) {
            if (albumUsed >= 5 || results.count >= 120) break;
            NSArray<NSDictionary *> *eps = [album[@"episodes"] isKindOfClass:[NSArray class]] ? album[@"episodes"] : nil;
            if (!eps.count) continue;
            albumUsed++;
            NSString *animeTitle = album[@"title"] ?: @"";
            for (NSDictionary *e in eps) {
                if (results.count >= 120) break;
                NSString *vid = [e[@"vid"] isKindOfClass:[NSString class]] ? e[@"vid"] : nil;
                if (!vid.length) continue;
                NSString *et = [e[@"title"] isKindOfClass:[NSString class]] ? e[@"title"] : @"";
                NSString *epTitle = [et hasPrefix:@"第"] ? et : [NSString stringWithFormat:@"第%@集", et];
                [results addObject:@{
                    @"source": @"tencent",
                    @"txVid": vid,
                    @"animeTitle": animeTitle,
                    @"episodeTitle": epTitle,
                    @"title": [NSString stringWithFormat:@"%@ - %@", animeTitle, epTitle],
                    @"duration": e[@"duration"] ?: @0,
                }];
            }
        }
        if (!results.count) {
            NSArray<NSDictionary *> *videos = NPTencentVideosFromItems(items);
            NSInteger added = 0;
            for (NSDictionary *v in videos) {
                if (added >= 20) break;
                if ([v[@"duration"] doubleValue] < 20.0) continue;
                [results addObject:@{
                    @"source": @"tencent",
                    @"txVid": v[@"vid"] ?: @"",
                    @"animeTitle": @"腾讯视频",
                    @"episodeTitle": @"",
                    @"title": [NSString stringWithFormat:@"腾讯视频 · %@", v[@"title"] ?: @""],
                    @"duration": v[@"duration"] ?: @0,
                }];
                added++;
            }
        }
        if (completion) completion(results.count ? results : nil, results.count ? nil : (err.length ? err : @"没有找到相关视频"));
    });
}

#pragma mark B站普通视频（UGC）兜底匹配

- (void)matchBilibiliUGForOverlay:(NPDanmakuOverlayView *)overlay name:(NSString *)name generation:(NSInteger)gen {
    if (![NPDanmakuSettings shared].bilibiliEnabled) {
        [self fallbackToBilibiliUGForOverlay:overlay name:name generation:gen];
        return;
    }
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration == gen) NPDanmakuShowToast(@"正在搜索B站视频弹幕…");
    });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NPDanmakuOverlayView *strongOverlay = weakOverlay;
        if (!strongOverlay || strongOverlay.loadGeneration != gen) return;
        NSInteger season = 0, ep = 0;
        NSString *keyword = NPBiliSearchKeyword(name ?: @"", &season, &ep);
        if (!keyword.length) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (strongOverlay.loadGeneration == gen)
                    NPDanmakuShowToast(@"未匹配到弹幕（双指长按屏幕可手动搜索）");
            });
            return;
        }
        NSMutableCharacterSet *allowed = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
        [allowed removeCharactersInString:@"&+=?#"];
        NSString *enc = [keyword stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
        NSString *url = [NSString stringWithFormat:@"https://api.bilibili.com/x/web-interface/search/type?search_type=video&keyword=%@&page=1", enc];
        NSString *err = nil;
        id data = NPBiliGETJSON(url, @"https://search.bilibili.com/", &err);
        NSArray *res = [data isKindOfClass:[NSDictionary class]] && [data[@"result"] isKindOfClass:[NSArray class]] ? data[@"result"] : @[];
        NSDictionary *best = nil;
        double bestScore = -1.0;
        double bestDur = 0;
        for (NSDictionary *item in res) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSString *bvid = [item[@"bvid"] isKindOfClass:[NSString class]] ? item[@"bvid"] : nil;
            if (![bvid hasPrefix:@"BV"] || bvid.length < 10) continue;
            NSString *title = NPBiliStripHTML([item[@"title"] isKindOfClass:[NSString class]] ? item[@"title"] : @"");
            if (!title.length) continue;
            double dur = NPBiliDurationSeconds(item[@"duration"]);
            if (ep > 0 && dur > 0 && dur < 60.0) continue;
            if (!NPBiliTitleMatchesEpisode(title, ep)) continue;
            double sc = NPBiliTitleScore(keyword, title, season);
            if (ep > 0) sc += 8.0;
            if (sc > bestScore || (fabs(sc - bestScore) < 0.01 && dur > bestDur)) {
                bestScore = sc;
                bestDur = dur;
                best = @{@"bvid": bvid, @"title": title};
            }
        }
        if (!best || bestScore < 55.0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (strongOverlay.loadGeneration == gen)
                    NPDanmakuShowToast(@"未匹配到弹幕（可双指长按屏幕手动搜索）");
            });
            return;
        }
        [self fetchBilibiliBvid:best[@"bvid"] title:best[@"title"] overlay:strongOverlay generation:gen saveCache:YES];
    });
}

- (void)fetchBilibiliBvid:(NSString *)bvid
                    title:(NSString *)title
                  overlay:(NPDanmakuOverlayView *)overlay
               generation:(NSInteger)gen
                saveCache:(BOOL)saveCache {
    __weak NPDanmakuOverlayView *weakOverlay = overlay;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakOverlay.loadGeneration == gen) NPDanmakuShowToast(@"正在获取B站弹幕…");
    });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NPDanmakuOverlayView *strongOverlay = weakOverlay;
        if (!strongOverlay || strongOverlay.loadGeneration != gen) return;
        NSString *err = nil;
        id v = NPBiliGETJSON([NSString stringWithFormat:@"https://api.bilibili.com/x/web-interface/view?bvid=%@", bvid], @"https://www.bilibili.com/", &err);
        long long cid = [v isKindOfClass:[NSDictionary class]] ? [v[@"cid"] longLongValue] : 0;
        NSData *raw = nil;
        if (cid > 0) raw = NPBiliGETData([NSString stringWithFormat:@"https://comment.bilibili.com/%lld.xml", cid], @"https://www.bilibili.com/", &err);
        NSArray<NPDanmakuItem *> *items = raw.length ? [NPDanmakuLoader parseData:raw fileName:strongOverlay.videoName] : @[];
        if (!items.count) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (strongOverlay.loadGeneration == gen)
                    NPDanmakuShowToast([NSString stringWithFormat:@"B站视频弹幕加载失败%@", err.length ? [NSString stringWithFormat:@"：%@", err] : @"：没有可用弹幕"]);
            });
            return;
        }
        if (saveCache && raw.length) {
            NSString *cachePath = [self cachePathForURL:strongOverlay.videoURL name:strongOverlay.videoName];
            if (cachePath.length) {
                [raw writeToFile:cachePath atomically:YES];
                [self writeCacheSource:@"bilibili" forPath:cachePath];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (strongOverlay.loadGeneration != gen) return;
            [strongOverlay applyItems:items source:@"bilibili"];
            NPDanmakuShowToast([NSString stringWithFormat:@"已加载B站弹幕 · %@（%lu 条）", title.length ? title : @"当前视频", (unsigned long)items.count]);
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
            if (cachePath.length) {
                [raw writeToFile:cachePath atomically:YES];
                [self writeCacheSource:@"dandanplay" forPath:cachePath];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (strongOverlay.loadGeneration != gen) return;
            [strongOverlay applyItems:items source:@"dandanplay"];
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

- (void)searchPublicEpisodes:(NSString *)keyword completion:(void (^)(NSArray<NSDictionary *> * _Nullable, NSString * _Nullable))completion {
    NPDanmakuSettings *st = [NPDanmakuSettings shared];
    BOOL bili = st.bilibiliEnabled, tencent = st.tencentEnabled;
    if (bili) {
        [self searchBilibiliEpisodes:keyword completion:^(NSArray<NSDictionary *> *results, NSString *err) {
            if (results.count) {
                if (completion) completion(results, nil);
                return;
            }
            if (tencent) [self searchTencentEpisodes:keyword completion:completion];
            else if (completion) completion(nil, err.length ? err : @"没有找到相关番剧");
        }];
    } else if (tencent) {
        [self searchTencentEpisodes:keyword completion:completion];
    } else if (completion) {
        completion(nil, @"在线弹幕源已关闭（弹幕设置中开启）");
    }
}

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
        [self searchPublicEpisodes:kw completion:completion];
        return;
    }
    NPAPIPerform(req, ^(id json, NSString *err) {
        if (err) {
            [self searchPublicEpisodes:kw completion:completion];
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
        if (results.count) {
            if (completion) completion(results, nil);
        } else {
            [self searchPublicEpisodes:kw completion:completion];
        }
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
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <Carbon/Carbon.h>

#pragma mark - 工具函数

static NSString *JSLiteral(NSString *s) {
    if (!s) return @"\"\"";
    NSData *d = [NSJSONSerialization dataWithJSONObject:@[s] options:0 error:NULL];
    NSString *t = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (t.length < 2) return @"\"\"";
    return [t substringWithRange:NSMakeRange(1, t.length - 2)];
}

static NSString *RGBAColor(NSString *hex, CGFloat alpha) {
    NSString *h = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (h.length != 6) h = @"FFFFFF";
    unsigned v = 0;
    [[NSScanner scannerWithString:h] scanHexInt:&v];
    return [NSString stringWithFormat:@"rgba(%d,%d,%d,%.2f)",
            (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF, alpha];
}

static NSString *HexFromColor(NSColor *c) {
    NSColor *s = [c colorUsingColorSpace:[NSColorSpace sRGBColorSpace]] ?: c;
    return [NSString stringWithFormat:@"%02X%02X%02X",
            (int)round(s.redComponent * 255), (int)round(s.greenComponent * 255), (int)round(s.blueComponent * 255)];
}

static NSColor *ColorFromHex(NSString *hex) {
    NSString *h = hex;
    if ([h hasPrefix:@"#"]) h = [h substringFromIndex:1];
    if (h.length != 6) return NSColor.whiteColor;
    unsigned v = 0;
    [[NSScanner scannerWithString:h] scanHexInt:&v];
    return [NSColor colorWithSRGBRed:((v >> 16) & 0xFF) / 255.0
                                green:((v >> 8) & 0xFF) / 255.0
                                 blue:(v & 0xFF) / 255.0 alpha:1];
}

static NSString *PlainTextFromHTML(NSString *html) {
    if (!html) return @"";
    // 正则编译一次后复用（全书搜索时每章都调本函数，重复编译很费时）
    static NSRegularExpression *strip, *tags, *ws, *nl;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        strip = [NSRegularExpression regularExpressionWithPattern:@"<(script|style)[^>]*>[\\s\\S]*?</\\1>"
                                                          options:NSRegularExpressionCaseInsensitive error:NULL];
        tags = [NSRegularExpression regularExpressionWithPattern:@"<[^>]+>" options:0 error:NULL];
        ws = [NSRegularExpression regularExpressionWithPattern:@"[ \\t\\u3000]+" options:0 error:NULL];
        nl = [NSRegularExpression regularExpressionWithPattern:@"[\\n\\r]{2,}" options:0 error:NULL];
    });
    NSString *t = [strip stringByReplacingMatchesInString:html options:0 range:NSMakeRange(0, html.length) withTemplate:@" "];
    t = [tags stringByReplacingMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:@" "];
    NSArray *ents = @[@[@"&nbsp;", @" "], @[@"&lt;", @"<"], @[@"&gt;", @">"], @[@"&quot;", @"\""], @[@"&apos;", @"'"], @[@"&amp;", @"&"]];
    for (NSArray *p in ents) t = [t stringByReplacingOccurrencesOfString:p[0] withString:p[1]];
    t = [ws stringByReplacingMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:@" "];
    t = [nl stringByReplacingMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:@"\n"];
    return [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

// 恢复窗口位置时校验：窗口至少 55% 面积要落在某块屏幕的可见区内，
// 否则（换过显示器、分辨率变过）居中到主屏，避免窗口飘到屏幕外像「没记住位置」。
static NSRect MRVisibleFrame(NSRect f) {
    CGFloat best = 0;
    for (NSScreen *s in NSScreen.screens) {
        NSRect i = NSIntersectionRect(f, s.visibleFrame);
        if (!NSIsEmptyRect(i)) best = MAX(best, i.size.width * i.size.height);
    }
    CGFloat area = f.size.width * f.size.height;
    if (area <= 0 || best / area < 0.55) {
        NSScreen *main = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
        if (main) {
            NSRect v = main.visibleFrame;
            f.size.width = MIN(f.size.width, v.size.width);
            f.size.height = MIN(f.size.height, v.size.height);
            f.origin.x = v.origin.x + (v.size.width - f.size.width) / 2;
            f.origin.y = v.origin.y + (v.size.height - f.size.height) / 2;
        }
    }
    return f;
}

// 清理 EPUB 解包的临时目录：每次打开书都解压一份到临时目录，旧的从不删除会越积越多。
// 启动时调用，删掉 24 小时前的残留（当前会话还没解包，删旧的安全）。
static void MRCleanupTempDirs(void) {
    NSString *base = NSTemporaryDirectory();
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in [fm contentsOfDirectoryAtPath:base error:NULL]) {
        if (![name hasPrefix:@"MoyuReader-"]) continue;
        NSString *p = [base stringByAppendingPathComponent:name];
        NSDate *mod = [fm attributesOfItemAtPath:p error:NULL].fileModificationDate;
        if (mod && [[NSDate date] timeIntervalSinceDate:mod] > 24 * 3600)
            [fm removeItemAtPath:p error:NULL];
    }
}

#pragma mark - 设置

@interface MRPrefs : NSObject
@property CGFloat fontSize, lineHeight, pageMargin, bgAlpha, hiddenAlpha;
@property double idleDelay;
@property BOOL autoHide, clickThrough, alwaysOnTop, hideImages, pageMode, textShadow;
@property CGFloat normalAlpha;
@property (copy) NSString *fontFamily, *textHex, *bgColorHex;
+ (instancetype)shared;
- (void)save;
@end

@implementation MRPrefs
+ (instancetype)shared {
    static MRPrefs *p; static dispatch_once_t once;
    dispatch_once(&once, ^{
        p = [MRPrefs new];
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        p.fontSize = [d objectForKey:@"moyu.fontSize"] ? [d doubleForKey:@"moyu.fontSize"] : 19;
        p.lineHeight = [d objectForKey:@"moyu.lineHeight"] ? [d doubleForKey:@"moyu.lineHeight"] : 1.95;
        p.pageMargin = [d objectForKey:@"moyu.pageMargin"] ? [d doubleForKey:@"moyu.pageMargin"] : 26;
        p.fontFamily = [d stringForKey:@"moyu.fontFamily"] ?: @"Songti SC";
        p.textHex = [d stringForKey:@"moyu.textHex"] ?: @"1F1F1F";
        p.bgColorHex = [d stringForKey:@"moyu.bgColorHex"] ?: @"12100E";
        p.bgAlpha = [d objectForKey:@"moyu.bgAlpha"] ? [d doubleForKey:@"moyu.bgAlpha"] : 0.0;
        p.hiddenAlpha = [d objectForKey:@"moyu.hiddenAlpha"] ? [d doubleForKey:@"moyu.hiddenAlpha"] : 0.05;
        p.idleDelay = [d objectForKey:@"moyu.idleDelay"] ? [d doubleForKey:@"moyu.idleDelay"] : 0.0;
        p.autoHide = [d objectForKey:@"moyu.autoHide"] ? [d boolForKey:@"moyu.autoHide"] : YES;
        p.clickThrough = [d objectForKey:@"moyu.clickThrough"] ? [d boolForKey:@"moyu.clickThrough"] : YES;
        p.alwaysOnTop = [d objectForKey:@"moyu.alwaysOnTop"] ? [d boolForKey:@"moyu.alwaysOnTop"] : YES;
        p.hideImages = [d boolForKey:@"moyu.hideImages"];
        p.pageMode = [d boolForKey:@"moyu.pageMode"];
        p.textShadow = [d boolForKey:@"moyu.textShadow"];   // 默认关闭：不要晕影
        p.normalAlpha = [d objectForKey:@"moyu.normalAlpha"] ? [d doubleForKey:@"moyu.normalAlpha"] : 1.0;
    });
    return p;
}
- (void)save {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setDouble:self.fontSize forKey:@"moyu.fontSize"];
    [d setDouble:self.lineHeight forKey:@"moyu.lineHeight"];
    [d setDouble:self.pageMargin forKey:@"moyu.pageMargin"];
    [d setObject:self.fontFamily forKey:@"moyu.fontFamily"];
    [d setObject:self.textHex forKey:@"moyu.textHex"];
    [d setObject:self.bgColorHex forKey:@"moyu.bgColorHex"];
    [d setDouble:self.bgAlpha forKey:@"moyu.bgAlpha"];
    [d setDouble:self.hiddenAlpha forKey:@"moyu.hiddenAlpha"];
    [d setDouble:self.idleDelay forKey:@"moyu.idleDelay"];
    [d setBool:self.autoHide forKey:@"moyu.autoHide"];
    [d setBool:self.clickThrough forKey:@"moyu.clickThrough"];
    [d setBool:self.alwaysOnTop forKey:@"moyu.alwaysOnTop"];
    [d setBool:self.hideImages forKey:@"moyu.hideImages"];
    [d setBool:self.pageMode forKey:@"moyu.pageMode"];
    [d setBool:self.textShadow forKey:@"moyu.textShadow"];
    [d setDouble:self.normalAlpha forKey:@"moyu.normalAlpha"];
}
@end

#pragma mark - 数据模型

@interface MRChapter : NSObject
@property (copy) NSString *title;
@property (strong) NSURL *url;
@end
@implementation MRChapter @end

@interface MRBook : NSObject
@property (copy) NSString *path, *title, *author;
@property (strong) NSURL *root;
@property (strong) NSURL *coverURL;
@property (strong) NSArray <MRChapter *> *chapters;
@end
@implementation MRBook @end

@interface MRManifestItem : NSObject
@property (copy) NSString *itemID, *href, *type, *props;
@end
@implementation MRManifestItem @end

#pragma mark - EPUB 解析

@interface MRContainerParser : NSObject <NSXMLParserDelegate>
@property (strong) NSString *rootPath;
@end
@implementation MRContainerParser
- (void)parser:(NSXMLParser *)p didStartElement:(NSString *)e namespaceURI:(NSString *)n
   qualifiedName:(NSString *)q attributes:(NSDictionary *)a {
    if ([e isEqualToString:@"rootfile"] && !self.rootPath && a[@"full-path"]) self.rootPath = a[@"full-path"];
}
@end

@interface MRPackageParser : NSObject <NSXMLParserDelegate>
@property (strong) NSMutableDictionary <NSString *, MRManifestItem *> *items;
@property (strong) NSMutableArray <NSString *> *spine;
@property (strong) NSString *ncxID, *title, *author;
@property (strong) NSString *capture;
@property (strong) NSMutableString *buf;
@end
@implementation MRPackageParser
- (instancetype)init {
    if (self = [super init]) { _items = [NSMutableDictionary dictionary]; _spine = [NSMutableArray array]; }
    return self;
}
- (void)parser:(NSXMLParser *)p didStartElement:(NSString *)e namespaceURI:(NSString *)n
   qualifiedName:(NSString *)q attributes:(NSDictionary *)a {
    if ([e isEqualToString:@"item"]) {
        MRManifestItem *it = [MRManifestItem new];
        it.itemID = a[@"id"]; it.href = a[@"href"]; it.type = a[@"media-type"]; it.props = a[@"properties"] ?: @"";
        if (it.itemID && it.href) _items[it.itemID] = it;
    } else if ([e isEqualToString:@"itemref"]) {
        if (a[@"idref"]) [_spine addObject:a[@"idref"]];
    } else if ([e isEqualToString:@"spine"]) {
        if (a[@"toc"]) _ncxID = a[@"toc"];
    } else if (([e isEqualToString:@"title"] || [e isEqualToString:@"creator"]) &&
               [n containsString:@"purl.org/dc"]) {
        _capture = e; _buf = [NSMutableString string];
    }
}
- (void)parser:(NSXMLParser *)p foundCharacters:(NSString *)s { if (_buf) [_buf appendString:s]; }
- (void)parser:(NSXMLParser *)p didEndElement:(NSString *)e namespaceURI:(NSString *)n qualifiedName:(NSString *)q {
    if (_capture && [e isEqualToString:_capture]) {
        NSString *t = [_buf stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if ([e isEqualToString:@"title"] && self.title.length == 0) self.title = t;
        if ([e isEqualToString:@"creator"] && self.author.length == 0) self.author = t;
        _capture = nil; _buf = nil;
    }
}
@end

@interface MRNavParser : NSObject <NSXMLParserDelegate>
@property (strong) NSMutableDictionary <NSString *, NSString *> *map;
@property NSInteger depth, tocDepth;
@property (strong) NSString *href;
@property (strong) NSMutableString *buf;
@property BOOL inLink;
@end
@implementation MRNavParser
- (instancetype)init { if (self = [super init]) { _map = [NSMutableDictionary dictionary]; _tocDepth = -1; } return self; }
- (void)parser:(NSXMLParser *)p didStartElement:(NSString *)e namespaceURI:(NSString *)n
   qualifiedName:(NSString *)q attributes:(NSDictionary *)a {
    _depth++;
    if ([e isEqualToString:@"nav"] && _tocDepth < 0) {
        NSString *type = a[@"type"] ?: a[@"epub:type"] ?: @"";
        if (type.length == 0 || [type containsString:@"toc"]) _tocDepth = _depth;
    }
    if ([e isEqualToString:@"a"] && _tocDepth >= 0 && _depth > _tocDepth) {
        _href = a[@"href"]; _buf = [NSMutableString string]; _inLink = YES;
    }
}
- (void)parser:(NSXMLParser *)p foundCharacters:(NSString *)s { if (_inLink) [_buf appendString:s]; }
- (void)parser:(NSXMLParser *)p didEndElement:(NSString *)e namespaceURI:(NSString *)n qualifiedName:(NSString *)q {
    if ([e isEqualToString:@"a"] && _inLink) {
        _inLink = NO;
        NSString *t = [_buf stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *key = [_href componentsSeparatedByString:@"#"][0];
        if (key.length && t.length && !_map[key]) _map[key] = t;
        _href = nil; _buf = nil;
    }
    if ([e isEqualToString:@"nav"] && _depth == _tocDepth) _tocDepth = -1;
    _depth--;
}
@end

@interface MRNcxParser : NSObject <NSXMLParserDelegate>
@property (strong) NSMutableDictionary <NSString *, NSString *> *map;
@property BOOL inLabel; @property (strong) NSMutableString *buf; @property (strong) NSString *pending;
@end
@implementation MRNcxParser
- (instancetype)init { if (self = [super init]) _map = [NSMutableDictionary dictionary]; return self; }
- (void)parser:(NSXMLParser *)p didStartElement:(NSString *)e namespaceURI:(NSString *)n
   qualifiedName:(NSString *)q attributes:(NSDictionary *)a {
    if ([e isEqualToString:@"navLabel"]) { _inLabel = YES; _buf = [NSMutableString string]; }
    if ([e isEqualToString:@"content"] && a[@"src"]) {
        NSString *key = [a[@"src"] componentsSeparatedByString:@"#"][0];
        if (_pending.length && !_map[key]) _map[key] = _pending;
        _pending = nil;
    }
}
- (void)parser:(NSXMLParser *)p foundCharacters:(NSString *)s { if (_inLabel) [_buf appendString:s]; }
- (void)parser:(NSXMLParser *)p didEndElement:(NSString *)e namespaceURI:(NSString *)n qualifiedName:(NSString *)q {
    if ([e isEqualToString:@"navLabel"]) {
        _inLabel = NO;
        _pending = [_buf stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        _buf = nil;
    }
}
@end

static MRBook *LoadEPUB(NSURL *url, NSError **outErr) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"MoyuReader-%@", NSUUID.UUID.UUIDString]];
    [fm createDirectoryAtPath:tmp withIntermediateDirectories:YES attributes:nil error:NULL];

    NSTask *task = [NSTask new];
    task.launchPath = @"/usr/bin/unzip";
    task.arguments = @[@"-o", @"-qq", url.path, @"-d", tmp];
    NSPipe *pipe = [NSPipe pipe];
    task.standardError = pipe;
    @try { [task launch]; } @catch (NSException *e) { if (outErr) *outErr = [NSError errorWithDomain:@"moyu" code:1 userInfo:@{NSLocalizedDescriptionKey: e.reason ?: @"解包失败"}]; return nil; }
    [task waitUntilExit];
    if (task.terminationStatus != 0) {
        NSData *d = [pipe.fileHandleForReading readDataToEndOfFile];
        NSString *m = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        if (outErr) *outErr = [NSError errorWithDomain:@"moyu" code:2 userInfo:@{NSLocalizedDescriptionKey: m.length ? m : @"解包失败，可能不是有效的 EPUB"}];
        return nil;
    }

    NSString *containerPath = [tmp stringByAppendingPathComponent:@"META-INF/container.xml"];
    NSData *cData = [NSData dataWithContentsOfFile:containerPath];
    if (!cData) { if (outErr) *outErr = [NSError errorWithDomain:@"moyu" code:3 userInfo:@{NSLocalizedDescriptionKey: @"缺少 META-INF/container.xml，不是有效的 EPUB"}]; return nil; }
    MRContainerParser *cp = [MRContainerParser new];
    NSXMLParser *cx = [[NSXMLParser alloc] initWithData:cData];
    cx.delegate = cp;
    [cx parse];
    if (!cp.rootPath) { if (outErr) *outErr = [NSError errorWithDomain:@"moyu" code:4 userInfo:@{NSLocalizedDescriptionKey: @"container.xml 里没有 rootfile"}]; return nil; }

    NSString *opfPath = [tmp stringByAppendingPathComponent:cp.rootPath];
    NSData *oData = [NSData dataWithContentsOfFile:opfPath];
    if (!oData) { if (outErr) *outErr = [NSError errorWithDomain:@"moyu" code:5 userInfo:@{NSLocalizedDescriptionKey: @"OPF 文件读不到"}]; return nil; }
    MRPackageParser *pp = [MRPackageParser new];
    NSXMLParser *ox = [[NSXMLParser alloc] initWithData:oData];
    ox.delegate = pp;
    [ox parse];

    NSString *baseDir = [opfPath stringByDeletingLastPathComponent];
    NSString *baseRoot = tmp;

    __block NSDictionary *titleMap = nil;
    for (MRManifestItem *it in pp.items.allValues) {
        if ([it.props containsString:@"nav"]) {
            NSString *p = [baseDir stringByAppendingPathComponent:it.href.stringByRemovingPercentEncoding];
            NSData *d = [NSData dataWithContentsOfFile:p];
            if (d) {
                MRNavParser *np = [MRNavParser new];
                NSXMLParser *nx = [[NSXMLParser alloc] initWithData:d];
                nx.delegate = np; [nx parse];
                if (np.map.count) titleMap = np.map;
            }
            break;
        }
    }
    if (!titleMap.count) {
        MRManifestItem *ncx = nil;
        if (pp.ncxID) ncx = pp.items[pp.ncxID];
        if (!ncx) for (MRManifestItem *it in pp.items.allValues) if ([it.type isEqualToString:@"application/x-dtbncx+xml"]) { ncx = it; break; }
        if (ncx) {
            NSString *p = [baseDir stringByAppendingPathComponent:ncx.href.stringByRemovingPercentEncoding];
            NSData *d = [NSData dataWithContentsOfFile:p];
            if (d) {
                MRNcxParser *np = [MRNcxParser new];
                NSXMLParser *nx = [[NSXMLParser alloc] initWithData:d];
                nx.delegate = np; [nx parse];
                titleMap = np.map;
            }
        }
    }

    MRBook *book = [MRBook new];
    book.path = url.path;
    book.title = pp.title.length ? pp.title : url.lastPathComponent.stringByDeletingPathExtension;
    book.author = pp.author ?: @"";
    book.root = [NSURL fileURLWithPath:baseRoot];

    NSMutableArray *chapters = [NSMutableArray array];
    NSMutableSet *navHrefs = [NSMutableSet set];
    for (MRManifestItem *it in pp.items.allValues) if ([it.props containsString:@"nav"]) [navHrefs addObject:it.href];
    for (NSString *ref in pp.spine) {
        MRManifestItem *it = pp.items[ref];
        if (!it) continue;
        if (![it.type isEqualToString:@"application/xhtml+xml"] && ![it.type isEqualToString:@"text/html"]) continue;
        if ([navHrefs containsObject:it.href]) continue;
        NSString *href = it.href.stringByRemovingPercentEncoding ?: it.href;
        NSString *full = [baseDir stringByAppendingPathComponent:href];
        if (![NSFileManager.defaultManager fileExistsAtPath:full]) continue;
        MRChapter *ch = [MRChapter new];
        NSString *t = titleMap[href] ?: titleMap[it.href];
        ch.title = t.length ? t : [NSString stringWithFormat:@"第 %lu 节", (unsigned long)chapters.count + 1];
        ch.url = [NSURL fileURLWithPath:full];
        [chapters addObject:ch];
    }
    if (!chapters.count) { if (outErr) *outErr = [NSError errorWithDomain:@"moyu" code:6 userInfo:@{NSLocalizedDescriptionKey: @"这本书里没有可读的章节"}]; return nil; }

    book.chapters = chapters;
    for (MRManifestItem *it in pp.items.allValues) {
        if ([it.props containsString:@"cover-image"]) {
            book.coverURL = [NSURL fileURLWithPath:[baseDir stringByAppendingPathComponent:it.href.stringByRemovingPercentEncoding]];
            break;
        }
    }
    if (!book.coverURL) {
        for (MRManifestItem *it in pp.items.allValues) {
            if ([it.itemID isEqualToString:@"cover"] || [it.href.lowercaseString containsString:@"cover"]) {
                if ([it.type hasPrefix:@"image/"]) {
                    book.coverURL = [NSURL fileURLWithPath:[baseDir stringByAppendingPathComponent:it.href.stringByRemovingPercentEncoding]];
                    break;
                }
            }
        }
    }
    return book;
}

#pragma mark - 根视图

typedef void (^MRVoidBlock)(void);

@interface MRRootView : NSView
@property (copy) void (^onDrop)(NSURL *);
@end

@implementation MRRootView
- (instancetype)initWithFrame:(NSRect)r {
    if (self = [super initWithFrame:r]) {
        self.wantsLayer = YES;
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
    return self;
}
- (NSDragOperation)draggingEntered:(id <NSDraggingInfo>)sender {
    NSURL *u = [self urlFrom:sender];
    return (u && [u.pathExtension.lowercaseString isEqualToString:@"epub"]) ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id <NSDraggingInfo>)sender {
    NSURL *u = [self urlFrom:sender];
    if (!u) return NO;
    if (self.onDrop) self.onDrop(u);
    return YES;
}
- (NSURL *)urlFrom:(id <NSDraggingInfo>)sender {
    NSArray *items = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class]
                                                             options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    return items.count ? items[0] : nil;
}
@end

#pragma mark - 边界把手

@interface MRGripView : NSView
@property NSInteger hAxis;   // -1 左, 0 无, 1 右
@property NSInteger vAxis;   // -1 下, 0 无, 1 上
@property BOOL moves;        // 拖动整窗
@end

@implementation MRGripView {
    NSPoint _startMouse; NSRect _startFrame; BOOL _active;
}
- (BOOL)isOpaque { return NO; }
- (void)mouseDown:(NSEvent *)e {
    if (self.moves) { [self.window performWindowDragWithEvent:e]; return; }
    _startMouse = NSEvent.mouseLocation;
    _startFrame = self.window.frame;
    _active = YES;
}
- (void)mouseDragged:(NSEvent *)e {
    if (!_active) return;
    NSPoint cur = NSEvent.mouseLocation;
    CGFloat dx = cur.x - _startMouse.x, dy = cur.y - _startMouse.y;
    NSRect f = _startFrame;
    const CGFloat minW = 340, minH = 260;
    if (self.hAxis == -1) {
        CGFloat w = f.size.width - dx;
        if (w < minW) { dx = f.size.width - minW; w = minW; }
        f.origin.x = _startFrame.origin.x + dx; f.size.width = w;
    } else if (self.hAxis == 1) {
        f.size.width = MAX(minW, f.size.width + dx);
    }
    if (self.vAxis == -1) {
        CGFloat h = f.size.height - dy;
        if (h < minH) { dy = f.size.height - minH; h = minH; }
        f.origin.y = _startFrame.origin.y + dy; f.size.height = h;
    } else if (self.vAxis == 1) {
        f.size.height = MAX(minH, f.size.height + dy);
    }
    [self.window setFrame:f display:YES];
}
- (void)mouseUp:(NSEvent *)e { _active = NO; }
- (void)resetCursorRects {
    NSCursor *c = NSCursor.arrowCursor;
    if ((self.hAxis != 0) && (self.vAxis != 0)) {
        c = NSCursor.arrowCursor;
    } else if (self.hAxis != 0) c = NSCursor.resizeLeftRightCursor;
    else if (self.vAxis != 0) c = NSCursor.resizeUpDownCursor;
    [self addCursorRect:self.bounds cursor:c];
}
@end

#pragma mark - 工具条

@interface MRToolbarView : NSView
@property (copy) MRVoidBlock onOpen, onTOC, onLibrary, onSettings, onPrev, onNext, onHide, onBookmark, onMode;
@property (copy) void (^onSearch)(NSString *);
@property (strong) NSTextField *titleLabel;
@property (strong) NSSearchField *searchField;
@property (strong) NSButton *openBtn, *tocBtn, *libBtn, *prevBtn, *nextBtn, *setBtn, *hideBtn, *markBtn, *modeBtn;
@end

static NSButton *MRTextButton(NSString *title, id target, SEL action) {
    NSButton *b = [NSButton buttonWithTitle:title target:target action:action];
    b.bordered = NO;
    b.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:0.88],
        NSFontAttributeName: [NSFont systemFontOfSize:12 weight:NSFontWeightMedium]}];
    return b;
}

@implementation MRToolbarView
- (void)applyChromeStyle:(BOOL)transparent textColor:(NSColor *)color {
    NSColor *rgb = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]] ?: NSColor.whiteColor;
    CGFloat lum = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent;
    NSShadow *sh = nil;
    if (transparent) {
        sh = [NSShadow new];
        sh.shadowColor = (lum > 0.6) ? [NSColor colorWithWhite:1 alpha:0.75] : [NSColor colorWithWhite:0 alpha:0.9];
        sh.shadowBlurRadius = 3.0;
        sh.shadowOffset = NSMakeSize(0, 0);
    }
    NSColor *btnColor = transparent ? rgb : [NSColor colorWithWhite:1 alpha:0.9];
    NSString *modeTitle = _modeBtn.attributedTitle.string.length ? _modeBtn.attributedTitle.string : _modeBtn.title;
    for (NSButton *b in @[_openBtn, _tocBtn, _libBtn, _prevBtn, _nextBtn, _markBtn, _setBtn, _hideBtn, _modeBtn]) {
        NSString *t = (b == _modeBtn && modeTitle.length) ? modeTitle
                     : (b.attributedTitle.string.length ? b.attributedTitle.string : b.title);
        if (!t.length) continue;
        NSMutableDictionary *at = [@{NSForegroundColorAttributeName: btnColor,
                                     NSFontAttributeName: b.font ?: [NSFont systemFontOfSize:12 weight:NSFontWeightMedium]} mutableCopy];
        if (sh) at[NSShadowAttributeName] = sh;
        b.attributedTitle = [[NSAttributedString alloc] initWithString:t attributes:at];
    }
    NSMutableDictionary *lt = [@{NSForegroundColorAttributeName: (transparent ? [rgb colorWithAlphaComponent:0.72]
                                                                              : [NSColor colorWithWhite:1 alpha:0.55]),
                                 NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightMedium]} mutableCopy];
    if (sh) lt[NSShadowAttributeName] = sh;
    _titleLabel.attributedStringValue = [[NSAttributedString alloc] initWithString:_titleLabel.stringValue ?: @"" attributes:lt];
}
- (instancetype)initWithFrame:(NSRect)r {
    if (self = [super initWithFrame:r]) {
        self.wantsLayer = YES;
        self.layer.backgroundColor = [NSColor colorWithSRGBRed:0.09 green:0.09 blue:0.11 alpha:0.72].CGColor;
        self.layer.cornerRadius = 9;

        _openBtn = MRTextButton(@"打开", self, @selector(tapOpen));
        _tocBtn = MRTextButton(@"目录", self, @selector(tapTOC));
        _libBtn = MRTextButton(@"书库", self, @selector(tapLib));
        _prevBtn = MRTextButton(@"‹", self, @selector(tapPrev));
        _nextBtn = MRTextButton(@"›", self, @selector(tapNext));
        _markBtn = MRTextButton(@"书签", self, @selector(tapMark));
        _setBtn = MRTextButton(@"设置", self, @selector(tapSet));
        _modeBtn = MRTextButton(@"摸鱼模式", self, @selector(tapMode));
        _hideBtn = MRTextButton(@"隐身", self, @selector(tapHide));

        _searchField = [NSSearchField new];
        _searchField.placeholderString = @"搜索全书";
        _searchField.font = [NSFont systemFontOfSize:11.5];
        _searchField.controlSize = NSControlSizeSmall;
        _searchField.target = self;
        _searchField.action = @selector(tapSearch);

        _titleLabel = [NSTextField labelWithString:@""];
        _titleLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
        _titleLabel.textColor = [NSColor colorWithWhite:1 alpha:0.5];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

        for (NSView *v in @[_openBtn, _tocBtn, _libBtn, _prevBtn, _nextBtn, _searchField,
                            _markBtn, _modeBtn, _setBtn, _hideBtn, _titleLabel]) [self addSubview:v];
    }
    return self;
}
- (CGFloat)measureRow:(NSArray *)views spacing:(CGFloat)sp {
    CGFloat w = 12;
    for (NSView *v in views) {
        if ([v isKindOfClass:NSButton.class]) [(NSButton *)v sizeToFit];
        w += v.frame.size.width + sp;
    }
    return w + 8;
}
- (BOOL)twoRowsForWidth:(CGFloat)w {
    CGFloat one = [self measureRow:@[_openBtn, _tocBtn, _libBtn, _prevBtn, _nextBtn] spacing:8]
                 + [self measureRow:@[_markBtn, _modeBtn, _setBtn, _hideBtn] spacing:8]
                 + 128 + 60;
    return one > w;
}
- (CGFloat)heightForWidth:(CGFloat)w {
    return [self twoRowsForWidth:w - 24] ? 66 : 38;
}
- (void)layout {
    [super layout];
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    BOOL two = [self twoRowsForWidth:W];
    CGFloat sp = W < 420 ? 6 : 8;
    CGFloat rowH = two ? 24 : 20, gap = two ? 8 : 0;

    for (NSButton *b in @[_openBtn, _tocBtn, _libBtn, _prevBtn, _nextBtn, _markBtn, _modeBtn, _setBtn, _hideBtn]) {
        b.font = [NSFont systemFontOfSize:(W < 430 ? 11 : 12) weight:NSFontWeightMedium];
        b.attributedTitle = [[NSAttributedString alloc]
            initWithString:b.attributedTitle.string.length ? b.attributedTitle.string : b.title
                    attributes:@{NSForegroundColorAttributeName: b.attributedTitle.length
                                     ? [b.attributedTitle attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL]
                                     : [NSColor colorWithWhite:1 alpha:0.9],
                                 NSFontAttributeName: b.font}];
        [b sizeToFit];
    }

    CGFloat x, y;
    if (two) {
        y = H - 12 - rowH;                       // 第一行在上
    } else {
        y = (H - rowH) / 2;
    }
    x = 12;
    for (NSButton *b in @[_openBtn, _tocBtn, _libBtn, _prevBtn, _nextBtn]) {
        b.frame = NSMakeRect(x, y, b.frame.size.width, rowH); x += b.frame.size.width + sp;
    }
    if (!two) {
        x += 6;
        CGFloat searchW = MIN(140, MAX(72, W - x - 250));
        _searchField.frame = NSMakeRect(x, (H - 22) / 2, searchW, 22); x += searchW + 10;
        for (NSButton *b in @[_markBtn, _modeBtn, _setBtn, _hideBtn]) {
            b.frame = NSMakeRect(x, y, b.frame.size.width, rowH); x += b.frame.size.width + sp;
        }
        _titleLabel.frame = NSMakeRect(x + 2, (H - 18) / 2, MAX(0, W - x - 12), 18);
    } else {
        // 第二行：搜索框 + 功能按钮 + 标题
        CGFloat y2 = 12;
        CGFloat searchMin = 70;
        NSArray *row2 = @[_markBtn, _modeBtn, _setBtn, _hideBtn];
        CGFloat row2W = [self measureRow:row2 spacing:sp];
        CGFloat searchW = MAX(searchMin, W - row2W - 24);
        _searchField.frame = NSMakeRect(12, y2 + 1, searchW, 22);
        x = 12 + searchW + 10;
        for (NSButton *b in row2) {
            b.frame = NSMakeRect(x, y2 + (22 - rowH) / 2, b.frame.size.width, rowH); x += b.frame.size.width + sp;
        }
        _titleLabel.frame = NSMakeRect(x, y2 + 2, MAX(0, W - x - 10), 18);
    }
    _titleLabel.hidden = (W < 520);
}
- (void)tapOpen { if (self.onOpen) self.onOpen(); }
- (void)tapTOC { if (self.onTOC) self.onTOC(); }
- (void)tapLib { if (self.onLibrary) self.onLibrary(); }
- (void)tapPrev { if (self.onPrev) self.onPrev(); }
- (void)tapNext { if (self.onNext) self.onNext(); }
- (void)tapMark { if (self.onBookmark) self.onBookmark(); }
- (void)tapSet { if (self.onSettings) self.onSettings(); }
- (void)tapMode { if (self.onMode) self.onMode(); }
- (NSView *)hitTest:(NSPoint)p {
    NSView *v = [super hitTest:p];
    if (v == _titleLabel) return self;
    return v;
}
- (void)tapHide { if (self.onHide) self.onHide(); }
- (void)mouseDown:(NSEvent *)e { [self.window performWindowDragWithEvent:e]; }
- (void)tapSearch { if (self.onSearch) self.onSearch(self.searchField.stringValue); }
@end

#pragma mark - 侧栏列表

@interface MRListPanel : NSView <NSTableViewDataSource, NSTableViewDelegate>
@property (copy) void (^onSelect)(NSInteger chapterIndex);
@property (copy) void (^onSelectRow)(NSDictionary *row);
@property (copy) MRVoidBlock onClose;
@property (strong) NSTextField *header, *countLabel;
@property (strong) NSTableView *table;
@property (strong) NSScrollView *scroll;
@property (strong) NSArray <NSDictionary *> *rows;
@property (strong) NSButton *closeButton;
@property NSInteger currentChapter;
@property NSInteger mode; // 0=目录 1=搜索 2=书签
@end

@implementation MRListPanel
- (instancetype)initWithFrame:(NSRect)r {
    if (self = [super initWithFrame:r]) {
        self.wantsLayer = YES;
        self.layer.backgroundColor = [NSColor colorWithSRGBRed:0.07 green:0.07 blue:0.09 alpha:0.97].CGColor;
        self.layer.cornerRadius = 9;

        _header = [NSTextField labelWithString:@"目录"];
        _header.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        _header.textColor = [NSColor colorWithWhite:1 alpha:0.9];

        _countLabel = [NSTextField labelWithString:@""];
        _countLabel.font = [NSFont systemFontOfSize:10.5];
        _countLabel.textColor = [NSColor colorWithWhite:1 alpha:0.42];
        _countLabel.alignment = NSTextAlignmentRight;

        NSButton *close = MRTextButton(@"✕", self, @selector(tapClose));
        [self addSubview:_header]; [self addSubview:_countLabel]; [self addSubview:close];
        self.closeButton = close;

        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"main"];
        col.width = 290;
        _table = [NSTableView new];
        [_table addTableColumn:col];
        _table.headerView = nil;
        _table.rowHeight = 29;
        _table.backgroundColor = NSColor.clearColor;
        _table.selectionHighlightStyle = NSTableViewSelectionHighlightStyleRegular;
        _table.focusRingType = NSFocusRingTypeNone;
        _table.dataSource = self;
        _table.delegate = self;
        _table.style = NSTableViewStylePlain;

        _scroll = [NSScrollView new];
        _scroll.documentView = _table;
        _scroll.hasVerticalScroller = YES;
        _scroll.drawsBackground = NO;
        _scroll.scrollerStyle = NSScrollerStyleOverlay;
        [self addSubview:_scroll];
        _rows = @[];
    }
    return self;
}
@synthesize closeButton;
- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    _header.frame = NSMakeRect(12, h - 30, 120, 18);
    _countLabel.frame = NSMakeRect(w - 130, h - 29, 84, 16);
    self.closeButton.frame = NSMakeRect(w - 34, h - 32, 24, 20);
    _scroll.frame = NSMakeRect(4, 6, w - 8, h - 42);
}
- (void)setFrameSize:(NSSize)s { [super setFrameSize:s]; [self layout]; }
- (void)tapClose { if (self.onClose) self.onClose(); }

- (void)showChapters:(NSArray <MRChapter *> *)chapters current:(NSInteger)idx {
    _mode = 0;
    _header.stringValue = @"目录";
    NSMutableArray *rows = [NSMutableArray array];
    for (NSInteger i = 0; i < (NSInteger)chapters.count; i++)
        [rows addObject:@{@"title": chapters[i].title, @"sub": @"", @"idx": @(i)}];
    _rows = rows;
    _currentChapter = idx;
    _countLabel.stringValue = [NSString stringWithFormat:@"%lu 章", (unsigned long)chapters.count];
    [_table reloadData];
    if (idx >= 0 && idx < (NSInteger)_rows.count) {
        [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:idx] byExtendingSelection:NO];
        [_table scrollRowToVisible:idx];
    }
}
- (void)showSearch:(NSArray <NSDictionary *> *)rows query:(NSString *)q {
    _mode = 1;
    _header.stringValue = [NSString stringWithFormat:@"搜索 · %@", q];
    _rows = rows;
    _currentChapter = -1;
    _countLabel.stringValue = rows.count ? [NSString stringWithFormat:@"%lu 处", (unsigned long)rows.count] : @"无结果";
    [_table reloadData];
    if (rows.count) [_table scrollRowToVisible:0];
}
- (void)showBookmarks:(NSArray <NSDictionary *> *)marks {
    _mode = 2;
    _header.stringValue = @"书签";
    _rows = marks;
    _currentChapter = -1;
    _countLabel.stringValue = [NSString stringWithFormat:@"%lu 条", (unsigned long)marks.count];
    [_table reloadData];
}
- (void)highlight:(NSInteger)chapter { _currentChapter = chapter; [_table reloadData]; }

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _rows.count; }
- (CGFloat)tableView:(NSTableView *)t heightOfRow:(NSInteger)r { return _mode == 1 ? 42 : 29; }

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    NSTableCellView *cell = [t makeViewWithIdentifier:@"cell" owner:self];
    if (!cell) {
        cell = [NSTableCellView new];
        cell.identifier = @"cell";
        NSTextField *label = [NSTextField labelWithString:@""];
        label.font = [NSFont systemFontOfSize:12];
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.frame = NSMakeRect(10, 4, 272, 20);
        label.autoresizingMask = NSViewWidthSizable;
        [cell addSubview:label];
        cell.textField = label;

        NSTextField *sub = [NSTextField labelWithString:@""];
        sub.font = [NSFont systemFontOfSize:10.5];
        sub.textColor = [NSColor colorWithWhite:1 alpha:0.42];
        sub.lineBreakMode = NSLineBreakByTruncatingTail;
        sub.frame = NSMakeRect(10, 22, 272, 15);
        sub.autoresizingMask = NSViewWidthSizable;
        sub.tag = 200;
        [cell addSubview:sub];
    }
    NSDictionary *row = _rows[r];
    NSString *subText = row[@"sub"];
    NSInteger idx = [row[@"idx"] integerValue];
    BOOL twoLines = (_mode == 1 && subText.length > 0);
    cell.textField.frame = NSMakeRect(10, twoLines ? 21 : 4, 272, 20);
    cell.textField.stringValue = row[@"title"];
    cell.textField.textColor = (idx == _currentChapter) ?
        [NSColor colorWithSRGBRed:0.95 green:0.78 blue:0.42 alpha:1] :
        [NSColor colorWithWhite:1 alpha:0.85];
    NSTextField *sub = [cell viewWithTag:200];
    sub.frame = NSMakeRect(10, 4, 272, 15);
    sub.stringValue = twoLines ? subText : @"";
    return cell;
}
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    NSInteger r = _table.selectedRow;
    if (r < 0 || r >= (NSInteger)_rows.count) return;
    if (self.onSelectRow) self.onSelectRow(_rows[r]);
    if (self.onSelect) self.onSelect([_rows[r][@"idx"] integerValue]);
}
@end

#pragma mark - 设置窗口

@interface MRSettingsWindow : NSPanel
@property (copy) void (^onChange)(void);
@end

@implementation MRSettingsWindow {
    NSSlider *_size, *_line, *_margin, *_bgAlpha, *_hiddenAlpha, *_delay;
    NSTextField *_sizeVal, *_bgAlphaVal, *_hiddenAlphaVal;
    NSPopUpButton *_font;
    NSColorWell *_textColor, *_bgColor;
    NSButton *_autoHide, *_clickThrough, *_onTop, *_hideImages, *_textShadow;
    NSArray <NSString *> *_families;
}

static NSStackView *MRRow(NSString *labelText, NSView *control) {
    NSTextField *l = [NSTextField labelWithString:labelText];
    l.font = [NSFont systemFontOfSize:12];
    l.textColor = NSColor.secondaryLabelColor;
    [l.widthAnchor constraintEqualToConstant:78].active = YES;
    NSStackView *s = [NSStackView stackViewWithViews:@[l, control]];
    s.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    s.alignment = NSLayoutAttributeCenterY;
    s.spacing = 6;
    return s;
}

- (instancetype)init {
    NSRect r = NSMakeRect(0, 0, 372, 600);
    self = [super initWithContentRect:r styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskUtilityWindow) backing:NSBackingStoreBuffered defer:NO];
    self.releasedWhenClosed = NO;   // 关闭后由控制器持有，禁止自动释放
    self.title = @"外观设置";
    self.floatingPanel = YES;
    self.level = NSFloatingWindowLevel + 1;
    self.hidesOnDeactivate = NO;

    NSArray *wanted = @[@"Songti SC", @"PingFang SC", @"Hiragino Sans GB", @"Heiti SC",
                        @"STSong", @"Kaiti SC", @"STKaiti", @"Yuanti SC", @"Times New Roman"];
    NSArray *all = NSFontManager.sharedFontManager.availableFontFamilies;
    NSMutableArray *fams = [NSMutableArray array];
    for (NSString *f in wanted) if ([all containsObject:f]) [fams addObject:f];
    _families = fams;

    _size = [NSSlider sliderWithValue:19 minValue:13 maxValue:40 target:self action:@selector(sizeChanged)];
    _size.continuous = YES;
    _sizeVal = [NSTextField labelWithString:@"19"];
    _sizeVal.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    _sizeVal.textColor = NSColor.secondaryLabelColor;
    [_sizeVal.widthAnchor constraintEqualToConstant:34].active = YES;

    NSStackView *sizeRow = [NSStackView stackViewWithViews:@[]];
    sizeRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    sizeRow.spacing = 6;
    NSTextField *sl = [NSTextField labelWithString:@"字号"];
    sl.font = [NSFont systemFontOfSize:12]; sl.textColor = NSColor.secondaryLabelColor;
    [sl.widthAnchor constraintEqualToConstant:78].active = YES;
    [sizeRow addArrangedSubview:sl];
    [sizeRow addArrangedSubview:_size];
    [sizeRow addArrangedSubview:_sizeVal];

    _line = [NSSlider sliderWithValue:1.95 minValue:1.3 maxValue:2.8 target:self action:@selector(genericChanged)];
    _line.continuous = YES;
    _margin = [NSSlider sliderWithValue:26 minValue:0 maxValue:60 target:self action:@selector(genericChanged)];
    _margin.continuous = YES;

    _font = [NSPopUpButton new];
    for (NSString *f in fams) [_font addItemWithTitle:f];
    _font.target = self; _font.action = @selector(genericChanged);
    [_font.widthAnchor constraintEqualToConstant:170].active = YES;

    _textColor = [NSColorWell new];
    _textColor.target = self; _textColor.action = @selector(colorChanged);
    [_textColor.widthAnchor constraintEqualToConstant:56].active = YES;
    [_textColor.heightAnchor constraintEqualToConstant:24].active = YES;

    _bgColor = [NSColorWell new];
    _bgColor.target = self; _bgColor.action = @selector(colorChanged);
    [_bgColor.widthAnchor constraintEqualToConstant:56].active = YES;
    [_bgColor.heightAnchor constraintEqualToConstant:24].active = YES;

    _bgAlpha = [NSSlider sliderWithValue:0 minValue:0 maxValue:1 target:self action:@selector(alphaChanged)];
    _bgAlpha.continuous = YES;
    _bgAlphaVal = [NSTextField labelWithString:@"0%"];
    _bgAlphaVal.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    _bgAlphaVal.textColor = NSColor.secondaryLabelColor;
    [_bgAlphaVal.widthAnchor constraintEqualToConstant:40].active = YES;
    NSStackView *bgRow = [NSStackView stackViewWithViews:@[]];
    bgRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    bgRow.spacing = 6;
    NSTextField *bl = [NSTextField labelWithString:@"背景不透明度"];
    bl.font = [NSFont systemFontOfSize:12]; bl.textColor = NSColor.secondaryLabelColor;
    [bl.widthAnchor constraintEqualToConstant:78].active = YES;
    [bgRow addArrangedSubview:bl];
    [bgRow addArrangedSubview:_bgAlpha];
    [bgRow addArrangedSubview:_bgAlphaVal];

    _hiddenAlpha = [NSSlider sliderWithValue:0.05 minValue:0 maxValue:0.5 target:self action:@selector(alphaChanged)];
    _hiddenAlpha.continuous = YES;
    _hiddenAlphaVal = [NSTextField labelWithString:@"5%"];
    _hiddenAlphaVal.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    _hiddenAlphaVal.textColor = NSColor.secondaryLabelColor;
    [_hiddenAlphaVal.widthAnchor constraintEqualToConstant:40].active = YES;
    NSStackView *hidRow = [NSStackView stackViewWithViews:@[]];
    hidRow.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    hidRow.spacing = 6;
    NSTextField *hl = [NSTextField labelWithString:@"隐身透明度"];
    hl.font = [NSFont systemFontOfSize:12]; hl.textColor = NSColor.secondaryLabelColor;
    [hl.widthAnchor constraintEqualToConstant:78].active = YES;
    [hidRow addArrangedSubview:hl];
    [hidRow addArrangedSubview:_hiddenAlpha];
    [hidRow addArrangedSubview:_hiddenAlphaVal];

    _delay = [NSSlider sliderWithValue:0 minValue:0 maxValue:5 target:self action:@selector(genericChanged)];
    _delay.continuous = YES;

    _autoHide = [NSButton checkboxWithTitle:@"鼠标移开自动隐身" target:self action:@selector(toggleChanged)];
    _clickThrough = [NSButton checkboxWithTitle:@"隐身时鼠标可穿透（不挡下面窗口）" target:self action:@selector(toggleChanged)];
    _onTop = [NSButton checkboxWithTitle:@"窗口始终置顶" target:self action:@selector(toggleChanged)];
    _hideImages = [NSButton checkboxWithTitle:@"纯文字模式（隐藏书内插画）" target:self action:@selector(toggleChanged)];
    _textShadow = [NSButton checkboxWithTitle:@"文字投影（透明时更清晰，默认关闭）" target:self action:@selector(toggleChanged)];
    for (NSButton *b in @[_autoHide, _clickThrough, _onTop, _hideImages, _textShadow]) b.font = [NSFont systemFontOfSize:12];

    NSButton *reset = [NSButton buttonWithTitle:@"恢复默认" target:self action:@selector(resetTapped)];

    NSStackView *stack = [NSStackView stackViewWithViews:@[
        sizeRow, MRRow(@"行距", _line), MRRow(@"左右留白", _margin),
        MRRow(@"字体", _font), MRRow(@"文字颜色", _textColor),
        MRRow(@"背景颜色", _bgColor), bgRow, hidRow, MRRow(@"隐身延迟", _delay),
        _autoHide, _clickThrough, _onTop, _hideImages, _textShadow, reset
    ]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 14;
    stack.edgeInsets = NSEdgeInsetsMake(18, 18, 18, 18);
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    NSView *content = [NSView new];
    [content addSubview:stack];
    [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor].active = YES;
    [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor].active = YES;
    [stack.topAnchor constraintEqualToAnchor:content.topAnchor].active = YES;
    [stack.bottomAnchor constraintLessThanOrEqualToAnchor:content.bottomAnchor].active = YES;
    self.contentView = content;
    content.frame = r;
    [self refresh];
    return self;
}

- (void)refresh {
    MRPrefs *p = MRPrefs.shared;
    _size.doubleValue = p.fontSize; _sizeVal.stringValue = [NSString stringWithFormat:@"%d", (int)p.fontSize];
    _line.doubleValue = p.lineHeight;
    _margin.doubleValue = p.pageMargin;
    NSInteger fi = [_families indexOfObject:p.fontFamily];
    if (fi != NSNotFound) [_font selectItemAtIndex:fi];
    _textColor.color = ColorFromHex(p.textHex);
    _bgColor.color = ColorFromHex(p.bgColorHex);
    _bgAlpha.doubleValue = p.bgAlpha;
    _bgAlphaVal.stringValue = [NSString stringWithFormat:@"%d%%", (int)round(p.bgAlpha * 100)];
    _hiddenAlpha.doubleValue = p.hiddenAlpha;
    _hiddenAlphaVal.stringValue = [NSString stringWithFormat:@"%d%%", (int)round(p.hiddenAlpha * 100)];
    _delay.doubleValue = p.idleDelay;
    _autoHide.state = p.autoHide ? NSControlStateValueOn : NSControlStateValueOff;
    _clickThrough.state = p.clickThrough ? NSControlStateValueOn : NSControlStateValueOff;
    _onTop.state = p.alwaysOnTop ? NSControlStateValueOn : NSControlStateValueOff;
    _hideImages.state = p.hideImages ? NSControlStateValueOn : NSControlStateValueOff;
    _textShadow.state = p.textShadow ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)push { [MRPrefs.shared save]; if (self.onChange) self.onChange(); }
- (void)sizeChanged {
    MRPrefs.shared.fontSize = round(_size.doubleValue);
    _sizeVal.stringValue = [NSString stringWithFormat:@"%d", (int)MRPrefs.shared.fontSize];
    [self push];
}
- (void)genericChanged {
    MRPrefs *p = MRPrefs.shared;
    p.lineHeight = _line.doubleValue;
    p.pageMargin = round(_margin.doubleValue);
    if (_font.indexOfSelectedItem >= 0) p.fontFamily = _font.titleOfSelectedItem;
    p.idleDelay = _delay.doubleValue;
    [self push];
}
- (void)alphaChanged {
    MRPrefs *p = MRPrefs.shared;
    p.bgAlpha = _bgAlpha.doubleValue;
    p.hiddenAlpha = _hiddenAlpha.doubleValue;
    _bgAlphaVal.stringValue = [NSString stringWithFormat:@"%d%%", (int)round(p.bgAlpha * 100)];
    _hiddenAlphaVal.stringValue = [NSString stringWithFormat:@"%d%%", (int)round(p.hiddenAlpha * 100)];
    [self push];
}
- (void)colorChanged {
    MRPrefs *p = MRPrefs.shared;
    p.textHex = HexFromColor(_textColor.color);
    p.bgColorHex = HexFromColor(_bgColor.color);
    [self push];
}
- (void)toggleChanged {
    MRPrefs *p = MRPrefs.shared;
    p.autoHide = _autoHide.state == NSControlStateValueOn;
    p.clickThrough = _clickThrough.state == NSControlStateValueOn;
    p.alwaysOnTop = _onTop.state == NSControlStateValueOn;
    p.hideImages = _hideImages.state == NSControlStateValueOn;
    p.textShadow = _textShadow.state == NSControlStateValueOn;
    [self push];
}
- (void)resetTapped {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    for (NSString *k in @[@"moyu.fontSize", @"moyu.lineHeight", @"moyu.pageMargin", @"moyu.fontFamily",
                          @"moyu.textHex", @"moyu.bgColorHex", @"moyu.bgAlpha", @"moyu.hiddenAlpha",
                          @"moyu.idleDelay", @"moyu.autoHide", @"moyu.clickThrough", @"moyu.alwaysOnTop",
                          @"moyu.hideImages", @"moyu.pageMode", @"moyu.textShadow", @"moyu.normalAlpha"]) [d removeObjectForKey:k];
    // 与 MRPrefs 首次启动的出厂默认值保持一致
    MRPrefs *p = MRPrefs.shared;
    p.fontSize = 19; p.lineHeight = 1.95; p.pageMargin = 26;
    p.fontFamily = @"Songti SC"; p.textHex = @"1F1F1F"; p.bgColorHex = @"12100E";
    p.bgAlpha = 0; p.hiddenAlpha = 0.05; p.idleDelay = 0;
    p.autoHide = YES; p.clickThrough = YES; p.alwaysOnTop = YES; p.hideImages = NO; p.pageMode = NO;
    p.textShadow = NO; p.normalAlpha = 1.0;
    [p save];
    [self refresh];
    if (self.onChange) self.onChange();
}
@end

#pragma mark - 书库窗口

@interface MRLibraryView : NSView
@property (strong) NSArray <NSDictionary *> *books;
@property (strong) NSMutableDictionary <NSString *, NSImage *> *covers;
@property (copy) void (^onOpen)(NSInteger index);
@property (copy) void (^onDelete)(NSInteger index);
@property NSInteger hoverIndex;
@property (strong) NSTrackingArea *tracker;
@end

@implementation MRLibraryView
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithFrame:(NSRect)r {
    if (self = [super initWithFrame:r]) {
        _books = @[];
        _covers = [NSMutableDictionary dictionary];
        _hoverIndex = -1;
    }
    return self;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracker) [self removeTrackingArea:_tracker];
    _tracker = [[NSTrackingArea alloc] initWithRect:self.bounds options:(NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect) owner:self userInfo:nil];
    [self addTrackingArea:_tracker];
}
- (void)mouseMoved:(NSEvent *)e {
    NSInteger idx = [self indexAt:[self convertPoint:e.locationInWindow fromView:nil]];
    if (idx != _hoverIndex) { _hoverIndex = idx; [self setNeedsDisplay:YES]; }
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    NSInteger idx = [self indexAt:p];
    if (idx >= 0 && idx < (NSInteger)_books.count) {
        if (NSPointInRect(p, [self delRectForIndex:idx])) { if (self.onDelete) self.onDelete(idx); return; }
        if (self.onOpen) self.onOpen(idx);
    }
}
- (NSRect)delRectForIndex:(NSInteger)i {
    NSRect card = [self rectForIndex:i];
    return NSMakeRect(NSMaxX(card) - 26, card.origin.y + 6, 22, 22);
}
- (void)rightMouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    NSInteger idx = [self indexAt:p];
    if (idx < 0 || idx >= (NSInteger)_books.count) { [super rightMouseDown:e]; return; }
    NSMenu *m = [NSMenu new];
    NSMenuItem *d = [[NSMenuItem alloc] initWithTitle:@"从书库移除…" action:@selector(ctxDelete:) keyEquivalent:@""];
    d.target = self; d.representedObject = @(idx);
    [m addItem:d];
    NSMenuItem *r = [[NSMenuItem alloc] initWithTitle:@"在访达中显示" action:@selector(ctxReveal:) keyEquivalent:@""];
    r.target = self; r.representedObject = @(idx);
    [m addItem:r];
    [NSMenu popUpContextMenu:m withEvent:e forView:self];
}
- (void)ctxDelete:(NSMenuItem *)item {
    NSInteger i = [item.representedObject integerValue];
    if (i >= 0 && i < (NSInteger)_books.count && self.onDelete) self.onDelete(i);
}
- (void)ctxReveal:(NSMenuItem *)item {
    NSInteger i = [item.representedObject integerValue];
    if (i < 0 || i >= (NSInteger)_books.count) return;
    NSString *path = _books[i][@"path"];
    if (path.length) [NSWorkspace.sharedWorkspace selectFile:path inFileViewerRootedAtPath:path.stringByDeletingLastPathComponent];
}
static const CGFloat kCardW = 118, kCardH = 208, kGapX = 16, kGapY = 14, kPadX = 22, kPadY = 48;

- (NSInteger)columns {
    CGFloat W = self.bounds.size.width;
    return MAX(1, (NSInteger)floor((W - kPadX * 2 + kGapX) / (kCardW + kGapX)));
}
- (NSRect)rectForIndex:(NSInteger)i {
    NSInteger cols = [self columns];
    NSInteger col = i % cols, row = i / cols;
    return NSMakeRect(kPadX + col * (kCardW + kGapX), kPadY + row * (kCardH + kGapY), kCardW, kCardH);
}
- (NSInteger)indexAt:(NSPoint)p {
    for (NSInteger i = 0; i < (NSInteger)_books.count; i++) {
        if (NSPointInRect(p, NSInsetRect([self rectForIndex:i], -kGapX / 2, -kGapY / 2))) return i;
    }
    return -1;
}
- (void)drawRect:(NSRect)dirty {
    [[NSColor colorWithSRGBRed:0.13 green:0.12 blue:0.11 alpha:1] setFill];
    NSRectFill(self.bounds);

    [[NSColor colorWithWhite:1 alpha:0.5] setFill];
    [@"最近在读" drawAtPoint:NSMakePoint(kPadX + 2, 16)
               withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
                                NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:0.55]}];

    if (_books.count == 0) {
        [@"还没有书。按 ⌘O 打开一本 EPUB，它会出现在这里。"
            drawAtPoint:NSMakePoint(kPadX, 90)
        withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:13],
                         NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:0.45]}];
        return;
    }

    for (NSUInteger i = 0; i < _books.count; i++) {
        NSDictionary *b = _books[i];
        NSRect card = [self rectForIndex:i];
        NSRect cover = NSMakeRect(card.origin.x, card.origin.y, kCardW, 160);

        if ((NSInteger)i == _hoverIndex) {
            [[NSColor colorWithWhite:1 alpha:0.08] setFill];
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(card, -8, -6) xRadius:8 yRadius:8];
            [p fill];
        }

        NSImage *img = _covers[b[@"path"]];
        if (!img && b[@"cover"]) {
            img = [[NSImage alloc] initWithContentsOfFile:b[@"cover"]];
            if (img) _covers[b[@"path"]] = img;
        }
        if (img) {
            [NSGraphicsContext saveGraphicsState];
            [[NSBezierPath bezierPathWithRoundedRect:cover xRadius:4 yRadius:4] addClip];
            CGFloat imgAspect = img.size.width / MAX(1, img.size.height);
            CGFloat boxAspect = kCardW / 160.0;
            NSRect draw = cover;
            if (imgAspect > boxAspect) { draw.size.width = 160 * imgAspect; draw.origin.x -= (draw.size.width - kCardW) / 2; }
            else { draw.size.height = kCardW / MAX(0.001, imgAspect); draw.origin.y -= (draw.size.height - 160) / 2; }
            [img drawInRect:draw fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
            [NSGraphicsContext restoreGraphicsState];
        } else {
            [[NSColor colorWithWhite:1 alpha:0.1] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:cover xRadius:4 yRadius:4] fill];
            NSImage *ph = [NSImage imageWithSystemSymbolName:@"book.closed.fill" accessibilityDescription:nil];
            NSRect r2 = NSInsetRect(cover, 30, 50);
            [ph drawInRect:r2 fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:0.5 respectFlipped:YES hints:nil];
        }

        NSString *title = b[@"title"] ?: @"";
        NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
        ps.lineBreakMode = NSLineBreakByTruncatingTail;
        [title drawInRect:NSMakeRect(card.origin.x, card.origin.y + 168, kCardW, 16)
            withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium],
                             NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:0.92],
                             NSParagraphStyleAttributeName: ps}];
        NSString *meta = [NSString stringWithFormat:@"%@　%@", b[@"author"] ?: @"", b[@"progress"] ?: @""];
        [meta drawInRect:NSMakeRect(card.origin.x, card.origin.y + 185, kCardW, 14)
            withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:10],
                             NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:0.45],
                             NSParagraphStyleAttributeName: ps}];

        // 删除按钮：平时淡显，悬停时红底高亮
        BOOL hot = ((NSInteger)i == _hoverIndex);
        NSRect dr = [self delRectForIndex:i];
        NSBezierPath *dp = [NSBezierPath bezierPathWithOvalInRect:dr];
        NSColor *bg = hot ? [NSColor colorWithSRGBRed:0.82 green:0.28 blue:0.26 alpha:0.95]
                          : [NSColor colorWithWhite:0 alpha:0.46];
        [bg setFill];
        [dp fill];
        [[NSColor colorWithWhite:1 alpha:(hot ? 0.5 : 0.18)] setStroke];
        dp.lineWidth = 1;
        [dp stroke];
        NSString *xg = @"×";
        NSMutableParagraphStyle *cps = [NSMutableParagraphStyle new];
        cps.alignment = NSTextAlignmentCenter;
        [xg drawInRect:NSMakeRect(dr.origin.x, dr.origin.y + 3, dr.size.width, 16)
            withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
                             NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:(hot ? 1 : 0.92)],
                             NSParagraphStyleAttributeName: cps}];
    }
}
@end

@interface MRLibraryWindow : NSWindow
@property (copy) void (^onOpen)(NSString *path);
@property (copy) void (^onRemove)(NSString *path, BOOL deleteFile);
@property (strong) MRLibraryView *grid;
@property (strong) NSArray <NSDictionary *> *books;
- (void)reload;
@end

@implementation MRLibraryWindow
- (instancetype)init {
    NSRect r = NSMakeRect(0, 0, 500, 600);
    self = [super initWithContentRect:r styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable) backing:NSBackingStoreBuffered defer:NO];
    self.releasedWhenClosed = NO;   // 关闭后由控制器持有，禁止自动释放
    self.title = @"书库 · 最近在读";
    self.minSize = NSMakeSize(320, 300);
    self.backgroundColor = [NSColor colorWithSRGBRed:0.13 green:0.12 blue:0.11 alpha:1];

    _grid = [[MRLibraryView alloc] initWithFrame:r];
    _grid.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    __weak MRLibraryWindow *weakSelf = self;
    _grid.onOpen = ^(NSInteger i){ [weakSelf openIndex:i]; };
    _grid.onDelete = ^(NSInteger i){ [weakSelf confirmDelete:i]; };
    self.contentView = _grid;
    _books = @[];
    return self;
}
- (void)confirmDelete:(NSInteger)i {
    if (i < 0 || i >= (NSInteger)_books.count) return;
    NSDictionary *b = _books[i];
    NSString *path = b[@"path"];
    NSString *title = b[@"title"] ?: path.lastPathComponent;
    NSAlert *a = [NSAlert new];
    a.messageText = [NSString stringWithFormat:@"从书库移除《%@》？", title];
    a.informativeText = @"「仅移除书目」只清掉书库记录，原文件仍留在原位置；「移除并删除文件」会一并删除磁盘上的 EPUB。";
    [a addButtonWithTitle:@"仅移除书目"];
    [a addButtonWithTitle:@"移除并删除文件"];
    [a addButtonWithTitle:@"取消"];
    __weak MRLibraryWindow *ws = self;
    [a beginSheetModalForWindow:self completionHandler:^(NSModalResponse r) {
        MRLibraryWindow *s = ws;
        if (!s) return;
        if (r == NSAlertFirstButtonReturn) { if (s.onRemove) s.onRemove(path, NO); }
        else if (r == NSAlertSecondButtonReturn) { if (s.onRemove) s.onRemove(path, YES); }
    }];
}
- (void)openIndex:(NSInteger)i {
    if (i < 0 || i >= (NSInteger)_books.count) return;
    NSString *path = _books[i][@"path"];
    if (path.length && self.onOpen) self.onOpen(path);
}
- (void)reload {
    _books = [NSUserDefaults.standardUserDefaults arrayForKey:@"moyu.library"] ?: @[];
    _grid.books = _books;
    [_grid setNeedsDisplay:YES];
    self.title = [NSString stringWithFormat:@"书库 · 最近在读（%lu）　今日 %ld 分钟",
                  (unsigned long)_books.count, (long)[MRLibraryWindow todayMinutes]];
}
+ (NSInteger)todayMinutes {
    NSString *key = [NSString stringWithFormat:@"moyu.stat.%@", [MRLibraryWindow todayKey]];
    NSInteger seconds = [(NSNumber *)[NSUserDefaults.standardUserDefaults objectForKey:key] integerValue];
    return seconds / 60;
}
+ (NSString *)todayKey {
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd";
    return [f stringFromDate:[NSDate date]];
}
@end

#pragma mark - 阅读器核心

@interface MRReaderController : NSObject <WKNavigationDelegate, WKScriptMessageHandler, NSWindowDelegate>
@property (strong) NSWindow *window;
@property (strong) MRRootView *rootView;
@property (strong) WKWebView *webView;
@property (strong) MRToolbarView *toolbar;
@property (strong) MRListPanel *listPanel;
@property (strong) NSView *progressBar;
@property (strong) MRBook *book;
@property NSInteger index;
@property CGFloat ratio;
@property (weak) MRSettingsWindow *settingsWindow;
@property (weak) MRLibraryWindow *libraryWindow;
@property (strong) NSMutableArray <NSWindow *> *windowKeepAlive;   // 统一强持有，窗口引用用 weak，避免野指针
@property BOOL concealed;
@property (copy) NSString *pendingFind;
@property CGFloat pendingRatio;
@property (copy) NSString *lastQuery;
@property (strong) NSDate *hideDeadline;
@property (strong) NSTimer *pollTimer, *statTimer;
@property NSInteger pendingStat;
@property BOOL didPersistOnTerminate;
@property (strong) NSMutableArray <MRGripView *> *grips;
@end

@implementation MRReaderController

- (instancetype)init {
    if (self = [super init]) {
        _windowKeepAlive = [NSMutableArray array];
        NSRect frame = NSMakeRect(240, 160, 560, 800);
        NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:@"moyu.windowFrame"];
        if (saved.length) { NSRect r = NSRectFromString(saved); if (r.size.width > 200 && r.size.height > 200) frame = MRVisibleFrame(r); }

        _window = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskResizable |
                                                         NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                                                         NSWindowStyleMaskFullSizeContentView)
                                                backing:NSBackingStoreBuffered defer:NO];
        _window.releasedWhenClosed = NO;   // 关窗时不要自动释放，避免留下野指针
        [_windowKeepAlive addObject:_window];
        _window.opaque = NO;
        _window.backgroundColor = NSColor.clearColor;
        _window.titlebarAppearsTransparent = YES;
        _window.titleVisibility = NSWindowTitleHidden;
        _window.movableByWindowBackground = YES;
        _window.hasShadow = NO;
        _window.title = @"摸鱼阅读";
        _window.minSize = NSMakeSize(340, 260);
        _window.contentMinSize = NSMakeSize(340, 260);
        _window.delegate = self;
        _window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
        for (NSNumber *b in @[@(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton)])
            [[_window standardWindowButton:(NSWindowButton)[b integerValue]] setHidden:YES];

        _rootView = [[MRRootView alloc] initWithFrame:frame];
        _window.contentView = _rootView;

        WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
        WKUserContentController *ucc = [WKUserContentController new];
        [ucc addScriptMessageHandler:self name:@"moyu"];
        cfg.userContentController = ucc;
        [cfg.preferences setValue:@YES forKey:@"allowFileAccessFromFileURLs"];
        _webView = [[WKWebView alloc] initWithFrame:frame configuration:cfg];
        [_webView setValue:@NO forKey:@"drawsBackground"];
        if (@available(macOS 12.0, *)) _webView.underPageBackgroundColor = NSColor.clearColor;
        _webView.navigationDelegate = self;
        [_rootView addSubview:_webView];

        NSString *base = @"(function(){var st=document.createElement('style');st.id='moyu-base';"
                          "st.textContent='html,body{background:transparent !important;}::-webkit-scrollbar{width:0;height:0;display:none;}';"
                          "document.documentElement.appendChild(st);})();";
        [ucc addUserScript:[[WKUserScript alloc] initWithSource:base injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];

        NSString *hook =
            @"(function(){"
             "var K=0;"
             "function PM(){var v=getComputedStyle(document.documentElement).getPropertyValue('--moyu-pm');"
             "return parseFloat(v)||0;}"
             "function vp(){var v=document.getElementById('moyu-vp');if(v)return v;"
             "v=document.createElement('div');v.id='moyu-vp';"
             "var c=document.createElement('div');c.id='moyu-col';"
             "while(document.body.firstChild)c.appendChild(document.body.firstChild);"
             "v.appendChild(c);document.body.appendChild(v);return v;}"
             "function paint(){var pm=PM(),st=document.getElementById('moyu-page-style');"
             "if(!st){st=document.createElement('style');st.id='moyu-page-style';document.head.appendChild(st);}"
             "st.textContent='html,body{margin:0!important;padding:0!important;height:100%!important;"
             "overflow:hidden!important;}'"
             "+'#moyu-vp{position:fixed;left:0;top:0;width:100vw;height:100vh;overflow:hidden;}'"
             "+'#moyu-col{width:100vw;box-sizing:border-box;margin-top:'+pm+'px;"
             "height:calc(100vh - '+(pm*2)+'px);padding:0 '+pm+'px;"
             "column-width:calc(100vw - '+(pm*2)+'px);column-gap:'+(pm*2)+'px;column-fill:auto;"
             "will-change:transform;}'"
             "+'#moyu-col img{max-width:100%!important;max-height:calc(100vh - '+(pm*2)+'px)!important;}';}"
             "function stp(){return Math.max(80,window.innerWidth);}"
             "function maxK(){var c=document.getElementById('moyu-col');if(!c)return 0;"
             "return Math.max(0,Math.round((c.scrollWidth-window.innerWidth)/stp()));}"
             "function apply(){var c=document.getElementById('moyu-col');if(!c)return;"
             "var s=stp();c.style.transform='translate3d('+(-K*s)+'px,0,0)';}"
             "window.__moyuRatio=function(){var mk=maxK();return mk>0?Math.min(1,K/mk):0;};"
             "window.__moyuFlip=function(d){var mk=maxK();var n=K+d;"
             "if(n<0)return 'start';if(n>mk)return 'end';K=n;apply();return 'ok';};"
             "window.__moyuGoto=function(r){var mk=maxK();"
             "K=Math.round(Math.min(1,Math.max(0,r))*mk);apply();};"
             "window.__moyuRestyle=function(){paint();K=Math.min(K,maxK());"
             "var c=document.getElementById('moyu-col');if(c){c.style.transform='translate3d(0,0,0)';}"
             "apply();setTimeout(function(){var cc=document.getElementById('moyu-col');"
             "if(cc)cc.style.transform='translate3d('+(-K*stp())+'px,0,0)';},40);};"
             "window.__moyuRevealSel=function(){try{var s=window.getSelection();"
             "if(!s||!s.rangeCount)return 0;var rc=s.getRangeAt(0).getBoundingClientRect();"
             "var st=stp();var abs=rc.left+K*st;var nk=Math.max(0,Math.min(maxK(),Math.floor(abs/st)));"
             "K=nk;apply();rep();return K;}catch(e){return 0;}};"
             "var tr=0;function rep(){try{webkit.messageHandlers.moyu.postMessage("
             "{type:'page',ratio:window.__moyuRatio()});}catch(e){}}"
             "var lt=0;document.addEventListener('click',function(e){var n=Date.now();if(n-lt<380)return;lt=n;"
             "var t=e.target;if(t&&t.closest&&t.closest('a'))return;"
             "if(window.getSelection&&String(window.getSelection()).length>0)return;"
             "var side=e.clientX<window.innerWidth*0.5?'l':'r';"
             "try{webkit.messageHandlers.moyu.postMessage({type:'tap',side:side});}catch(err){}},true);"
             "var wt=0;document.addEventListener('wheel',function(e){e.preventDefault();var n=Date.now();"
             "if(n-wt<420)return;if(Math.abs(e.deltaY)<4)return;wt=n;"
             "var d=e.deltaY>0?1:-1;var r=window.__moyuFlip(d);"
             "if(r!=='ok'){try{webkit.messageHandlers.moyu.postMessage({type:r});}catch(err){}}},"
             "{passive:false});"
             "window.addEventListener('resize',function(){paint();apply();});"
             "vp();paint();setTimeout(function(){apply();rep();},240);})();";
        [ucc addUserScript:[[WKUserScript alloc] initWithSource:hook injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES]];

        _toolbar = [[MRToolbarView alloc] initWithFrame:NSMakeRect(12, frame.size.height - 52, frame.size.width - 24, 38)];
        [_rootView addSubview:_toolbar];
        _toolbar.onOpen = ^{ [self openDocument]; };
        _toolbar.onTOC = ^{ [self toggleTOC]; };
        _toolbar.onLibrary = ^{ [self showLibrary]; };
        _toolbar.onSettings = ^{ [self showSettings]; };
        _toolbar.onPrev = ^{ [self step:-1]; };
        _toolbar.onNext = ^{ [self step:1]; };
        _toolbar.onHide = ^{ [self concealNow]; };
        _toolbar.onBookmark = ^{ [self addBookmark]; };
        _toolbar.onSearch = ^(NSString *q){ [self runSearch:q]; };
        _toolbar.onMode = ^{ [self toggleMode]; };

        _listPanel = [[MRListPanel alloc] initWithFrame:NSMakeRect(12, 14, 302, frame.size.height - 84)];
        _listPanel.hidden = YES;
        _listPanel.alphaValue = 0;
        [_rootView addSubview:_listPanel];
        _listPanel.onClose = ^{ [self hideListPanel]; };
        _listPanel.onSelect = ^(NSInteger idx){ [self jumpTo:idx]; };
        __weak MRReaderController *weakSelf = self;
        _listPanel.onSelectRow = ^(NSDictionary *row){
            if (row[@"ratio"] && [row[@"ratio"] doubleValue] > 0) weakSelf.pendingRatio = [row[@"ratio"] doubleValue];
            [weakSelf jumpTo:[row[@"idx"] integerValue]];
        };

        _progressBar = [NSView new];
        _progressBar.wantsLayer = YES;
        _progressBar.layer.backgroundColor = [NSColor colorWithSRGBRed:0.93 green:0.74 blue:0.36 alpha:0.9].CGColor;
        [_rootView addSubview:_progressBar];

        // 边界把手：四边可缩放，顶部 14px 可拖动整窗
        _grips = [NSMutableArray array];
        NSArray *defs = @[@[@0, @-1], @[@-1, @0], @[@1, @0], @[@-1, @-1], @[@1, @-1], @[@-1, @1], @[@1, @1]];
        for (NSArray *d in defs) {
            MRGripView *g = [MRGripView new];
            g.hAxis = [d[0] integerValue];
            g.vAxis = [d[1] integerValue];
            [_rootView addSubview:g];
            [_grips addObject:g];
        }
        MRGripView *topDrag = [MRGripView new];
        topDrag.moves = YES;
        [_rootView addSubview:topDrag];
        [_grips addObject:topDrag];

        _rootView.onDrop = ^(NSURL *u){ [self openURL:u]; };

        [self layoutChrome];
        [self applyWindowSettings];
        [self installTimers];
        [self installKeyMonitor];
        [self showPlaceholder];

        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        [nc addObserver:self selector:@selector(winResized) name:NSWindowDidResizeNotification object:_window];
        [nc addObserver:self selector:@selector(winMoved) name:NSWindowDidMoveNotification object:_window];
    }
    return self;
}

#pragma mark 布局

- (void)winResized {
    [self layoutChrome];
    [self saveFrame];
    [self updateProgress];
    [_webView evaluateJavaScript:@"window.__moyuGoto&&window.__moyuGoto(window.__moyuRatio?window.__moyuRatio():0)"
                 completionHandler:nil];
}
- (void)winMoved { [self saveFrame]; }
- (void)saveFrame {
    [NSUserDefaults.standardUserDefaults setObject:NSStringFromRect(_window.frame) forKey:@"moyu.windowFrame"];
}
// 设置面板 / 书库窗口的位置和大小也记住（移动或缩放时即时保存）
- (void)auxWinMoved:(NSNotification *)n {
    NSWindow *w = n.object;
    if (![w isKindOfClass:NSWindow.class]) return;
    NSString *key = (w == _settingsWindow) ? @"moyu.settingsFrame" : @"moyu.libraryFrame";
    [NSUserDefaults.standardUserDefaults setObject:NSStringFromRect(w.frame) forKey:key];
}
// 阅读时长先攒在内存里，满 60 秒或退出时才写一次盘（原来每 5 秒写一次）
- (void)flushStats {
    if (_pendingStat <= 0) return;
    NSString *key = [NSString stringWithFormat:@"moyu.stat.%@", [MRLibraryWindow todayKey]];
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setInteger:[d integerForKey:key] + _pendingStat forKey:key];
    _pendingStat = 0;
}
- (void)layoutChrome {
    NSRect b = _rootView.bounds;
    _webView.frame = NSMakeRect(0, 0, b.size.width, MAX(80, b.size.height - 56));

    CGFloat W = b.size.width, H = b.size.height, e = 10, c = 22;
    NSInteger idx = 0;
    NSArray *frames = @[
        [NSValue valueWithRect:NSMakeRect(0, 0, W, e)],                    // bottom
        [NSValue valueWithRect:NSMakeRect(0, e, e, MAX(0, H - e * 2))],    // left
        [NSValue valueWithRect:NSMakeRect(W - e, e, e, MAX(0, H - e * 2))],// right
        [NSValue valueWithRect:NSMakeRect(0, 0, c, c)],                    // BL
        [NSValue valueWithRect:NSMakeRect(W - c, 0, c, c)],                // BR
        [NSValue valueWithRect:NSMakeRect(0, H - c, c, c)],                // TL
        [NSValue valueWithRect:NSMakeRect(W - c, H - c, c, c)]             // TR
    ];
    for (NSValue *v in frames) { if (idx < _grips.count) [(NSView *)_grips[idx++] setFrame:v.rectValue]; }
    if (idx < _grips.count) [(NSView *)_grips[idx] setFrame:NSMakeRect(0, H - 10, W, 10)];
    CGFloat tw = MAX(120, b.size.width - 24);
    CGFloat th = [_toolbar heightForWidth:tw];
    _toolbar.frame = NSMakeRect(12, b.size.height - 12 - th, tw, th);
    _webView.frame = NSMakeRect(0, 0, b.size.width, MAX(80, b.size.height - th - 18));
    [_toolbar setNeedsLayout:YES];
    _listPanel.frame = NSMakeRect(12, 14, MIN(302, b.size.width - 24), MAX(120, b.size.height - 84));
    [self updateProgress];
}
- (void)updateProgress {
    NSRect b = _rootView.bounds;
    CGFloat total = _book.chapters.count ? ((CGFloat)_index + _ratio) / (CGFloat)_book.chapters.count : 0;
    _progressBar.frame = NSMakeRect(0, 0, MAX(2, b.size.width * total), 2);
}

#pragma mark 外观

- (void)applyWindowSettings {
    MRPrefs *p = MRPrefs.shared;
    _window.level = p.alwaysOnTop ? NSFloatingWindowLevel : NSNormalWindowLevel;
    [self applyBackdrop];
    [self adjustToolbarForMode];
    [self updateModeButton];
}
- (void)adjustToolbarForMode {
    CGFloat a = MRPrefs.shared.bgAlpha;
    BOOL moyu = a < 0.05;
    if (moyu) {
        _toolbar.layer.backgroundColor = NSColor.clearColor.CGColor;
        _toolbar.layer.cornerRadius = 0;
    } else {
        _toolbar.layer.backgroundColor = [NSColor colorWithSRGBRed:0.09 green:0.09 blue:0.11 alpha:0.72].CGColor;
        _toolbar.layer.cornerRadius = 9;
    }
    _toolbar.searchField.wantsLayer = YES;
    _toolbar.searchField.layer.backgroundColor = (moyu ? [NSColor colorWithWhite:1 alpha:0.10]
                                                     : NSColor.clearColor).CGColor;
    _toolbar.searchField.layer.cornerRadius = 5;
    [_toolbar applyChromeStyle:moyu textColor:ColorFromHex(MRPrefs.shared.textHex)];
    [_toolbar setNeedsLayout:YES];
    [_toolbar setNeedsDisplay:YES];
}
- (void)updateModeButton {
    BOOL moyu = MRPrefs.shared.bgAlpha < 0.05;
    NSString *t = moyu ? @"摸鱼模式" : @"正常模式";
    _toolbar.modeBtn.attributedTitle = [[NSAttributedString alloc] initWithString:t attributes:@{
        NSForegroundColorAttributeName: (moyu ? [NSColor colorWithSRGBRed:0.95 green:0.78 blue:0.42 alpha:1]
                                             : [NSColor colorWithWhite:1 alpha:0.92]),
        NSFontAttributeName: [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold]}];
    [_toolbar.modeBtn sizeToFit];
    [_toolbar setNeedsLayout:YES];
}
- (void)toggleMode {
    MRPrefs *p = MRPrefs.shared;
    NSColor *tc = [ColorFromHex(p.textHex) colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
    CGFloat lum = tc ? (0.2126 * tc.redComponent + 0.7152 * tc.greenComponent + 0.0722 * tc.blueComponent) : 0.5;
    if (p.bgAlpha > 0.04) {           // 正常 -> 摸鱼：透明底配深色字
        p.normalAlpha = p.bgAlpha;
        p.bgAlpha = 0;
        if (lum > 0.55) p.textHex = @"1F1F1F";
    } else {                          // 摸鱼 -> 正常：深底配浅色字
        p.bgAlpha = (p.normalAlpha > 0.04 ? p.normalAlpha : 1.0);
        if (lum < 0.45) p.textHex = @"F2EDE4";
    }
    [p save];
    [self applyWindowSettings];
    [_settingsWindow refresh];
    [self applyStyle];
    [self applyBackdrop];
}
- (void)applyBackdrop {
    MRPrefs *p = MRPrefs.shared;
    CGFloat a = MAX(0, MIN(1, p.bgAlpha));
    BOOL moyu = a < 0.05;
    _toolbar.layer.backgroundColor = moyu
        ? [NSColor colorWithSRGBRed:0.09 green:0.09 blue:0.11 alpha:0.0].CGColor
        : [NSColor colorWithSRGBRed:0.09 green:0.09 blue:0.11 alpha:0.72].CGColor;
    _toolbar.layer.cornerRadius = moyu ? 0 : 9;
    if (a <= 0.001) {
        _rootView.layer.backgroundColor = NSColor.clearColor.CGColor;
        _rootView.layer.cornerRadius = 0;
        _rootView.layer.masksToBounds = NO;
        _window.hasShadow = NO;
    } else {
        _rootView.layer.backgroundColor = [ColorFromHex(p.bgColorHex) colorWithAlphaComponent:a].CGColor;
        _rootView.layer.cornerRadius = 10;
        _rootView.layer.masksToBounds = YES;
        _window.hasShadow = a > 0.12;
    }
}

- (NSString *)readerCSS {
    MRPrefs *p = MRPrefs.shared;
    NSString *color = RGBAColor(p.textHex, 1.0);
    NSString *fam = [p.fontFamily stringByReplacingOccurrencesOfString:@"\"" withString:@""];
    NSString *extra = @"";
    if (p.textShadow && p.bgAlpha < 0.3) extra = @"body{text-shadow:0 1px 2px rgba(0,0,0,.85);}"
                                                    @"p,h1,h2,h3{text-shadow:0 1px 2px rgba(0,0,0,.85);}";
    if (p.hideImages) extra = [extra stringByAppendingString:@"img,image,video,svg{display:none !important;}"];
    return [NSString stringWithFormat:
            @":root{--moyu-pm:%.0fpx;}"
             "html,body{background:transparent !important;margin:0 !important;padding:0 !important;}"
             "::-webkit-scrollbar{width:0;height:0;display:none;}"
             "body{color:%@ !important;font-size:%.0fpx !important;line-height:%.2f !important;"
             "font-family:\"%@\",\"Songti SC\",\"PingFang SC\",serif !important;text-align:justify !important;"
             "-webkit-font-smoothing:antialiased;overflow-wrap:break-word;}"
             "body *{background-color:transparent !important;}"
             "h1,h2,h3,h4,h5,h6{color:%@ !important;line-height:1.55 !important;margin:1.1em 0 .7em !important;}"
             "h1{font-size:1.35em !important;}h2{font-size:1.2em !important;}h3{font-size:1.08em !important;}"
             "p{margin:.5em 0 !important;text-indent:0 !important;}"
             "img{max-width:100%% !important;height:auto !important;opacity:.92;}"
             "a{color:%@ !important;text-decoration:none !important;}"
             "%@",
            p.pageMargin, color, p.fontSize, p.lineHeight, fam, color, color, extra];
}
- (void)applyStyle {
    NSString *js = [NSString stringWithFormat:
                    @"(function(){var s=document.getElementById('moyu-style');"
                     "if(!s){s=document.createElement('style');s.id='moyu-style';document.head.appendChild(s);}"
                     "s.textContent=%@;"
                     "if(window.__moyuRestyle){window.__moyuRestyle();window.__moyuGoto(%.4f);}})();",
                    JSLiteral([self readerCSS]), (double)_ratio];
    [_webView evaluateJavaScript:js completionHandler:nil];
}

#pragma mark 打开 / 阅读

- (void)openDocument {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowedFileTypes = @[@"epub"];
    panel.allowsMultipleSelection = NO;
    panel.message = @"选择 EPUB 电子书";
    if ([panel runModal] == NSModalResponseOK && panel.URL) [self openURL:panel.URL];
}
- (void)openURL:(NSURL *)url {
    if (_book && [_book.path isEqualToString:url.path]) return;
    [self showLoading:url.lastPathComponent.stringByDeletingPathExtension];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *err = nil;
        MRBook *b = LoadEPUB(url, &err);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!b) { [self showError:err]; return; }
            [self adoptBook:b];
        });
    });
}
- (void)adoptBook:(MRBook *)b {
    _book = b;
    NSInteger idx; CGFloat r;
    [self savedPosition:&idx ratio:&r forPath:b.path];
    _index = MIN(MAX(idx, 0), (NSInteger)b.chapters.count - 1);
    _ratio = r;
    [self loadChapter:_index restore:r];
    [_listPanel showChapters:b.chapters current:_index];
    [NSUserDefaults.standardUserDefaults setObject:b.path forKey:@"moyu.lastBook"];
    [self rememberBook:b];
    _window.title = b.title;
}
- (void)loadChapter:(NSInteger)idx restore:(CGFloat)r {
    if (!_book || idx < 0 || idx >= (NSInteger)_book.chapters.count) return;
    _index = idx;
    _ratio = (_pendingRatio > 0 ? _pendingRatio : r);
    [_webView loadFileURL:_book.chapters[idx].url allowingReadAccessToURL:_book.root];
    [self updateToolbarTitle];
}
- (void)step:(NSInteger)delta {
    NSInteger t = _index + delta;
    if (!_book || t < 0 || t >= (NSInteger)_book.chapters.count) return;
    [self loadChapter:t restore:0];
}
- (void)jumpTo:(NSInteger)idx {
    if (!_book || idx < 0 || idx >= (NSInteger)_book.chapters.count) return;
    if (_listPanel.mode == 1 && _lastQuery.length) _pendingFind = _lastQuery;
    [self loadChapter:idx restore:0];
    [_listPanel highlight:idx];
}
- (void)updateToolbarTitle {
    if (!_book) return;
    NSInteger pct = (NSInteger)round(((CGFloat)_index + _ratio) / MAX(1, (CGFloat)_book.chapters.count) * 100);
    _toolbar.titleLabel.stringValue = [NSString stringWithFormat:@"%@　%ld/%lu　%ld%%",
                                       _book.title, (long)(_index + 1), (unsigned long)_book.chapters.count, (long)pct];
    [self updateProgress];
}
- (void)savePosition {
    if (!_book) return;
    NSString *key = [@"moyu.pos." stringByAppendingString:_book.path];
    [NSUserDefaults.standardUserDefaults setObject:@{@"idx": @(_index), @"ratio": @(_ratio)} forKey:key];
}

- (void)savedPosition:(NSInteger *)idx ratio:(CGFloat *)ratio forPath:(NSString *)path {
    NSDictionary *d = [NSUserDefaults.standardUserDefaults dictionaryForKey:[@"moyu.pos." stringByAppendingString:path]];
    *idx = [d[@"idx"] integerValue];
    *ratio = [d[@"ratio"] doubleValue];
}

#pragma mark 书库

- (void)rememberBook:(MRBook *)b {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableArray *lib = [[d arrayForKey:@"moyu.library"] mutableCopy] ?: [NSMutableArray array];

    NSString *cover = [self coverCacheForBook:b];
    NSMutableDictionary *entry = [@{@"path": b.path, @"title": b.title, @"author": b.author ?: @"",
                                    @"count": @(b.chapters.count), @"date": @([[NSDate date] timeIntervalSince1970])} mutableCopy];
    if (cover) entry[@"cover"] = cover;
    NSInteger idx; CGFloat ratio;
    [self savedPosition:&idx ratio:&ratio forPath:b.path];
    entry[@"progress"] = [NSString stringWithFormat:@"%ld%%", (long)round(((CGFloat)idx + ratio) / MAX(1, (CGFloat)b.chapters.count) * 100)];

    NSMutableArray *newLib = [NSMutableArray array];
    for (NSDictionary *e in lib) if (![e[@"path"] isEqualToString:b.path]) [newLib addObject:e];
    [newLib insertObject:entry atIndex:0];
    if (newLib.count > 30) [newLib removeObjectsInRange:NSMakeRange(30, newLib.count - 30)];
    [d setObject:newLib forKey:@"moyu.library"];
}

- (void)removeFromLibrary:(NSString *)path deleteFile:(BOOL)del {
    if (!path.length) return;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableArray *lib = [[d arrayForKey:@"moyu.library"] mutableCopy] ?: [NSMutableArray array];
    NSMutableArray *keep = [NSMutableArray array];
    NSString *coverPath = nil;
    for (NSDictionary *e in lib) {
        if ([e[@"path"] isEqualToString:path]) { coverPath = e[@"cover"]; continue; }
        [keep addObject:e];
    }
    [d setObject:keep forKey:@"moyu.library"];
    [d removeObjectForKey:[@"moyu.pos." stringByAppendingString:path]];
    // 书签 / 章节文本缓存里同名条目也一并清掉
    for (NSString *k in d.dictionaryRepresentation.allKeys) {
        if ([k hasPrefix:@"moyu.marks."] && [k containsString:path]) [d removeObjectForKey:k];
    }
    if (coverPath.length) [[NSFileManager defaultManager] removeItemAtPath:coverPath error:NULL];
    if (del && [[NSFileManager defaultManager] fileExistsAtPath:path])
        [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    [_libraryWindow reload];
    [_libraryWindow.grid setNeedsDisplay:YES];
    if (_book && [_book.path isEqualToString:path]) {
        _book = nil; _index = 0; _ratio = 0;
        _toolbar.titleLabel.stringValue = @"摸鱼阅读";
        [self showPlaceholder];
    }
}

- (void)askRemoveCurrentBook {
    if (!_book) return;
    NSString *path = _book.path, *title = _book.title;
    NSAlert *a = [NSAlert new];
    a.messageText = [NSString stringWithFormat:@"从书库移除《%@》？", title];
    a.informativeText = @"「仅移除书目」只清掉书库记录；「移除并删除文件」会一并删除磁盘上的 EPUB。";
    [a addButtonWithTitle:@"仅移除书目"];
    [a addButtonWithTitle:@"移除并删除文件"];
    [a addButtonWithTitle:@"取消"];
    [a beginSheetModalForWindow:_window completionHandler:^(NSModalResponse r) {
        if (r == NSAlertFirstButtonReturn) [self removeFromLibrary:path deleteFile:NO];
        else if (r == NSAlertSecondButtonReturn) [self removeFromLibrary:path deleteFile:YES];
    }];
}

- (NSString *)coverCacheForBook:(MRBook *)b {    if (!b.coverURL || ![[NSFileManager defaultManager] fileExistsAtPath:b.coverURL.path]) return nil;
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0]
                     stringByAppendingPathComponent:@"MoyuReader/covers"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    // 用稳定的 FNV-1a 哈希做缓存文件名（NSString.hash 不保证跨启动一致，会导致封面缓存反复重建）
    unsigned long long fh = 1469598103934665603ULL;
    const char *cs = b.path.UTF8String;
    for (const char *cp = cs; cp && *cp; cp++) { fh ^= (unsigned char)*cp; fh *= 1099511628211ULL; }
    NSString *name = [NSString stringWithFormat:@"%llu.jpg", fh];
    NSString *out = [dir stringByAppendingPathComponent:name];
    if (![[NSFileManager defaultManager] fileExistsAtPath:out]) {
        NSImage *img = [[NSImage alloc] initWithContentsOfFile:b.coverURL.path];
        if (!img) return nil;
        NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:img.TIFFRepresentation];
        NSData *jpg = [rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor: @0.8}];
        [jpg writeToFile:out atomically:YES];
    }
    return out;
}

- (void)showLibrary {
    if (!_libraryWindow) {
        MRLibraryWindow *lib = [[MRLibraryWindow alloc] init];
        _libraryWindow = lib;
        _libraryWindow.level = NSFloatingWindowLevel;
        _libraryWindow.onOpen = ^(NSString *path){ [self openURL:[NSURL fileURLWithPath:path]]; };
        _libraryWindow.onRemove = ^(NSString *path, BOOL del){ [self removeFromLibrary:path deleteFile:del]; };
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(auxWinMoved:) name:NSWindowDidMoveNotification object:_libraryWindow];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(auxWinMoved:) name:NSWindowDidResizeNotification object:_libraryWindow];
        [_windowKeepAlive addObject:_libraryWindow];
    }
    [_libraryWindow reload];
    NSString *savedLib = [NSUserDefaults.standardUserDefaults stringForKey:@"moyu.libraryFrame"];
    if (savedLib.length) {
        NSRect r = NSRectFromString(savedLib);
        if (r.size.width > 200 && r.size.height > 200) [_libraryWindow setFrame:MRVisibleFrame(r) display:NO];
    } else {
        NSRect lf = _libraryWindow.frame, rf = _window.frame;
        NSRect vis = NSScreen.mainScreen.visibleFrame;
        CGFloat x = rf.origin.x - lf.size.width - 12;
        if (x < vis.origin.x + 10) x = rf.origin.x + 60;
        CGFloat y = MIN(rf.origin.y + rf.size.height - lf.size.height, NSMaxY(vis) - lf.size.height);
        [_libraryWindow setFrameOrigin:NSMakePoint(x, MAX(vis.origin.y + 10, y))];
    }
    [_libraryWindow makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

#pragma mark 目录 / 搜索 / 书签

- (void)toggleTOC {
    if (!_book) return;
    if (!_listPanel.hidden) { [self hideListPanel]; return; }
    [_listPanel showChapters:_book.chapters current:_index];
    [self showListPanel];
}
- (void)showListPanel {
    _listPanel.hidden = NO;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c){ c.duration = 0.16; _listPanel.animator.alphaValue = 1; }];
}
- (void)hideListPanel {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c){ c.duration = 0.14; _listPanel.animator.alphaValue = 0; }
                         completionHandler:^{ self->_listPanel.hidden = YES; }];
}
- (void)runSearch:(NSString *)q {
    NSString *query = [q stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _lastQuery = query;
    if (!_book || !query.length) { if (_book) [_listPanel showChapters:_book.chapters current:_index]; [self showListPanel]; return; }
    [_listPanel showSearch:@[] query:[query stringByAppendingString:@" 搜索中…"]];
    [self showListPanel];
    NSArray <MRChapter *> *chapters = _book.chapters;
    // 章节纯文本缓存：同一本书反复搜索时不用每章重新读盘+清洗（解包目录每次打开都换新路径，不会串书）
    static NSCache<NSString *, NSString *> *textCache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ textCache = [NSCache new]; textCache.countLimit = 1500; });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *rows = [NSMutableArray array];
        for (NSInteger i = 0; i < (NSInteger)chapters.count; i++) {
            NSString *text = [textCache objectForKey:chapters[i].url.path];
            if (!text) {
                NSString *html = [NSString stringWithContentsOfURL:chapters[i].url encoding:NSUTF8StringEncoding error:NULL];
                if (!html) continue;
                text = PlainTextFromHTML(html);
                [textCache setObject:text forKey:chapters[i].url.path];
            }
            NSRange r = [text rangeOfString:query options:NSCaseInsensitiveSearch];
            if (r.location != NSNotFound) {
                NSInteger s = MAX(0, (NSInteger)r.location - 16);
                NSInteger e = MIN((NSInteger)text.length, (NSInteger)NSMaxRange(r) + 40);
                NSString *snip = [[text substringWithRange:NSMakeRange(s, e - s)] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
                if (snip.length > 58) snip = [[snip substringToIndex:58] stringByAppendingString:@"…"];
                [rows addObject:@{@"title": chapters[i].title, @"sub": snip, @"idx": @(i)}];
            }
            if (rows.count > 400) break;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [_listPanel showSearch:rows query:query]; });
    });
}

- (void)addBookmark {
    if (!_book) return;
    NSString *key = [@"moyu.marks." stringByAppendingString:_book.path];
    NSMutableArray *marks = [[NSUserDefaults.standardUserDefaults arrayForKey:key] mutableCopy] ?: [NSMutableArray array];
    [marks addObject:@{@"idx": @(_index), @"ratio": @(_ratio),
                       @"title": _book.chapters[_index].title,
                       @"date": @([[NSDate date] timeIntervalSince1970])}];
    [NSUserDefaults.standardUserDefaults setObject:marks forKey:key];
    [self showBookmarks];
}
- (void)showBookmarks {
    if (!_book) return;
    NSArray *marks = [NSUserDefaults.standardUserDefaults arrayForKey:[@"moyu.marks." stringByAppendingString:_book.path]] ?: @[];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *m in marks)
        [rows addObject:@{@"title": m[@"title"], @"sub": [NSString stringWithFormat:@"%ld%%", (long)round([m[@"ratio"] doubleValue] * 100)],
                          @"idx": m[@"idx"], @"ratio": m[@"ratio"] ?: @0}];
    [_listPanel showBookmarks:rows];
    [self showListPanel];
}

#pragma mark 自动隐身

- (void)installTimers {
    MRPrefs *p = MRPrefs.shared;
    _pollTimer = [NSTimer timerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *t){ [self pollMouse]; }];
    [NSRunLoop.mainRunLoop addTimer:_pollTimer forMode:NSRunLoopCommonModes];
    _statTimer = [NSTimer timerWithTimeInterval:5 repeats:YES block:^(NSTimer *t){
        if (self->_window.visible && self->_window.alphaValue > 0.04 && !self->_concealed) {
            self->_pendingStat += 5;
            if (self->_pendingStat >= 60) [self flushStats];
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:_statTimer forMode:NSRunLoopCommonModes];
    if (p) {}
}
- (void)pollMouse {
    if (!_window.visible) return;
    if (_window.sheets.count) return;
    if (_settingsWindow.visible && _settingsWindow.keyWindow) return;
    if ([_window.firstResponder isKindOfClass:NSTextView.class]) return;

    NSPoint m = NSEvent.mouseLocation;
    NSRect f = NSInsetRect(_window.frame, -5, -5);
    if (NSPointInRect(m, f)) {
        _hideDeadline = nil;
        if (_concealed || _window.alphaValue < 0.985) [self reveal];
        return;
    }
    if (!MRPrefs.shared.autoHide || _window.frame.size.width <= 0) return;
    CGFloat wait = MRPrefs.shared.idleDelay;
    if (wait <= 0.05) { [self concealNow]; return; }
    if (!_hideDeadline) { _hideDeadline = [NSDate dateWithTimeIntervalSinceNow:wait]; return; }
    if ([_hideDeadline timeIntervalSinceNow] <= 0) [self concealNow];
}
- (void)reveal {
    _concealed = NO;
    _window.ignoresMouseEvents = NO;
    _toolbar.hidden = NO;
    _toolbar.alphaValue = 1;
    [self showChrome];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c){ c.duration = 0.22; _window.animator.alphaValue = 1; }];
}
- (void)concealNow {
    _concealed = YES;
    _hideDeadline = nil;
    _toolbar.alphaValue = 0;
    _toolbar.hidden = YES;
    [_listPanel setHidden:YES];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c){
        c.duration = 0.14;
        self.window.animator.alphaValue = MAX(0, MIN(1, MRPrefs.shared.hiddenAlpha));
    } completionHandler:^{
        if (self->_concealed) self->_window.ignoresMouseEvents = MRPrefs.shared.clickThrough;
    }];
}
- (void)showChrome {
    _toolbar.hidden = NO;
    _toolbar.alphaValue = 1;
}
- (void)hideChrome {
    _toolbar.alphaValue = 0;
    _toolbar.hidden = YES;
}

#pragma mark 设置

- (void)showSettings {
    if (!_settingsWindow) {
        MRSettingsWindow *sw = [[MRSettingsWindow alloc] init];
        _settingsWindow = sw;
        _settingsWindow.onChange = ^{
            [self applyWindowSettings];
            [self applyStyle];
        };
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(auxWinMoved:) name:NSWindowDidMoveNotification object:_settingsWindow];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(auxWinMoved:) name:NSWindowDidResizeNotification object:_settingsWindow];
        [_windowKeepAlive addObject:_settingsWindow];
    }
    [_settingsWindow refresh];
    BOOL restored = NO;
    NSString *savedSet = [NSUserDefaults.standardUserDefaults stringForKey:@"moyu.settingsFrame"];
    if (savedSet.length) {
        NSRect r = NSRectFromString(savedSet);
        if (r.size.width > 100 && r.size.height > 100) {
            NSRect want = NSMakeRect(r.origin.x, r.origin.y,
                                     _settingsWindow.frame.size.width, _settingsWindow.frame.size.height);
            [_settingsWindow setFrameOrigin:MRVisibleFrame(want).origin];
            restored = YES;
        }
    }
    if (!restored) {
        [_settingsWindow setFrameOrigin:NSMakePoint(_window.frame.origin.x + _window.frame.size.width + 12,
                                     _window.frame.origin.y + _window.frame.size.height - _settingsWindow.frame.size.height)];
    }
    [_settingsWindow makeKeyAndOrderFront:nil];
}

#pragma mark 键盘

- (void)installKeyMonitor {
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e){
        if (e.keyCode == 53) { [self concealNow]; return nil; }
        BOOL typing = [self.window.firstResponder isKindOfClass:NSTextView.class]
                   || [self.window.firstResponder isKindOfClass:NSTextField.class];
        if (!typing && !(e.modifierFlags & NSEventModifierFlagCommand)) {
            if (e.keyCode == 121 || e.keyCode == 49 || e.keyCode == 124 || e.keyCode == 125) { [self turnPage:1]; return nil; }
            if (e.keyCode == 116 || e.keyCode == 123 || e.keyCode == 126) { [self turnPage:-1]; return nil; }
        }
        if (e.modifierFlags & NSEventModifierFlagCommand) {
            if (e.keyCode == 123) { [self step:-1]; return nil; }
            if (e.keyCode == 124) { [self step:1]; return nil; }
            NSString *ch = e.charactersIgnoringModifiers;
            if ([ch isEqualToString:@"="] || [ch isEqualToString:@"+"]) { [self bumpFont:2]; return nil; }
            if ([ch isEqualToString:@"-"]) { [self bumpFont:-2]; return nil; }
        }
        return e;
    }];
}
- (void)turnPage:(NSInteger)dir {
    if (!_book) return;
    NSString *js = [NSString stringWithFormat:@"window.__moyuFlip?(window.__moyuFlip(%ld)):'none'", (long)dir];
    [_webView evaluateJavaScript:js completionHandler:^(id res, NSError *e){
        NSString *r = [res description];
        if ([r isEqualToString:@"end"]) {
            if (self->_index + 1 < (NSInteger)self->_book.chapters.count) { self->_pendingRatio = 0; [self step:1]; }
            else { NSBeep(); }
        } else if ([r isEqualToString:@"start"]) {
            if (self->_index - 1 >= 0) { self->_pendingRatio = 1.0; [self step:-1]; }
            else { NSBeep(); }
        } else {
            [self->_webView evaluateJavaScript:@"window.__moyuRatio?window.__moyuRatio():0"
                             completionHandler:^(id r2, NSError *e2){
                if (![r2 isKindOfClass:NSNumber.class]) return;
                self->_ratio = [r2 doubleValue];
                [self updateToolbarTitle];
                [self savePosition];
            }];
        }
    }];
}
- (void)bumpFont:(CGFloat)delta {
    MRPrefs *p = MRPrefs.shared;
    p.fontSize = MIN(40, MAX(13, p.fontSize + delta));
    [p save];
    [_settingsWindow refresh];
    [self applyStyle];
}

#pragma mark 网页回调

- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)n {
    [self applyStyle];
    NSString *js = [NSString stringWithFormat:
        @"window.__moyuRestyle?__moyuRestyle():0;window.__moyuGoto?__moyuGoto(%.4f):0;", _ratio];
    [_webView evaluateJavaScript:js completionHandler:nil];
    [self updateToolbarTitle];
    [self savePosition];
    [self rememberProgress];
    _pendingRatio = 0;
    if (_pendingFind.length) {
        NSString *q = _pendingFind; _pendingFind = nil;
        if (@available(macOS 11.0, *)) {
            WKFindConfiguration *cfg = [WKFindConfiguration new];
            cfg.caseSensitive = NO;
            cfg.wraps = YES;
            [_webView findString:q withConfiguration:cfg completionHandler:^(WKFindResult *r) {
                [self->_webView evaluateJavaScript:@"window.__moyuRevealSel&&window.__moyuRevealSel()"
                                 completionHandler:nil];
            }];
        }
    }
}
- (void)rememberProgress {
    if (!_book) return;
    NSInteger pct = (NSInteger)round(((CGFloat)_index + _ratio) / MAX(1, (CGFloat)_book.chapters.count) * 100);
    NSMutableArray *lib = [[NSUserDefaults.standardUserDefaults arrayForKey:@"moyu.library"] mutableCopy];
    if (!lib) return;
    for (NSUInteger i = 0; i < lib.count; i++) {
        NSMutableDictionary *e = [lib[i] mutableCopy];
        if ([e[@"path"] isEqualToString:_book.path]) {
            e[@"progress"] = [NSString stringWithFormat:@"%ld%%", (long)pct];
            lib[i] = e;
        }
    }
    [NSUserDefaults.standardUserDefaults setObject:lib forKey:@"moyu.library"];
}
- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)m {
    NSDictionary *body = m.body;
    if ([body isKindOfClass:NSDictionary.class] && [body[@"type"] isEqualToString:@"end"]) {
        self->_pendingRatio = 0; [self step:1];
        return;
    }
    if ([body isKindOfClass:NSDictionary.class] && [body[@"type"] isEqualToString:@"start"]) {
        self->_pendingRatio = 1.0; [self step:-1];
        return;
    }
    if ([body isKindOfClass:NSDictionary.class] && [body[@"type"] isEqualToString:@"tap"]) {
        [self turnPage:([body[@"side"] isEqualToString:@"l"] ? -1 : 1)];
        return;
    }
    if ([body isKindOfClass:NSDictionary.class]
        && ([body[@"type"] isEqualToString:@"scroll"] || [body[@"type"] isEqualToString:@"page"])) {
        _ratio = [body[@"ratio"] doubleValue];
        [self updateToolbarTitle];
        [self savePosition];
    }
}

#pragma mark 提示页

- (void)showPlaceholder {
    NSString *html = [NSString stringWithFormat:
                      @"<html><head><meta charset='utf-8'><style>%@"
                       ".ph{display:flex;flex-direction:column;align-items:center;justify-content:center;height:70vh;gap:16px;text-align:center;}"
                       ".ph h1{font-size:1.5em;letter-spacing:.22em;}</style></head><body><div class='ph'>"
                       "<h1>摸 鱼 阅 读</h1><p>把 EPUB 拖进来，或按 ⌘O 打开<br>鼠标移开自动隐身 · 背景透明只显文字</p>"
                       "</div></body></html>", [self readerCSS]];
    [_webView loadHTMLString:html baseURL:nil];
}
- (void)showLoading:(NSString *)name {
    NSString *html = [NSString stringWithFormat:
                      @"<html><head><meta charset='utf-8'><style>%@.ld{display:flex;align-items:center;justify-content:center;height:70vh;}</style>"
                       "</head><body><div class='ld'>正在载入《%@》…</div></body></html>", [self readerCSS], name];
    [_webView loadHTMLString:html baseURL:nil];
}
- (void)showError:(NSError *)e {
    NSAlert *a = [NSAlert new];
    a.messageText = @"打不开这本书";
    a.informativeText = e.localizedDescription ?: @"未知错误";
    [a runModal];
}

#pragma mark 窗口

- (void)showWindow {
    [_window makeKeyAndOrderFront:nil];
    _window.alphaValue = 1;
    _concealed = NO;
    _window.ignoresMouseEvents = NO;
    NSString *last = [NSUserDefaults.standardUserDefaults stringForKey:@"moyu.lastBook"];
    if (last.length && [[NSFileManager defaultManager] fileExistsAtPath:last]) [self openURL:[NSURL fileURLWithPath:last]];
}
- (void)stopTimers {
    [_pollTimer invalidate]; _pollTimer = nil;
    [_statTimer invalidate]; _statTimer = nil;
}

// 退出前落盘：只做保存，不做任何可能失效的对象访问
- (void)applicationWillTerminate {
    if (_didPersistOnTerminate) return;   // shouldTerminate 可能已经走过一遍，避免重复
    _didPersistOnTerminate = YES;
    [self stopTimers];
    if (_window) [self saveFrame];
    [self savePosition];
    [MRPrefs.shared save];
    [self flushStats];
    NSWindow *sw = _settingsWindow;
    NSWindow *lw = _libraryWindow;
    if (sw) [NSUserDefaults.standardUserDefaults setObject:NSStringFromRect(sw.frame) forKey:@"moyu.settingsFrame"];
    if (lw) [NSUserDefaults.standardUserDefaults setObject:NSStringFromRect(lw.frame) forKey:@"moyu.libraryFrame"];
    [NSUserDefaults.standardUserDefaults synchronize];   // 退出前统一落盘兜底
}
@end

#pragma mark - AppDelegate

@interface MRAppDelegate : NSObject <NSApplicationDelegate>
@property (strong) MRReaderController *reader;
@end

@implementation MRAppDelegate
- (NSString *)argPrefix:(NSString *)prefix {
    for (NSString *a in NSProcessInfo.processInfo.arguments) {
        if ([a hasPrefix:prefix]) {
            NSString *v = [a substringFromIndex:prefix.length];
            if ([v hasPrefix:@"="]) v = [v substringFromIndex:1];
            return v;
        }
    }
    return nil;
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    [self buildMenu];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ MRCleanupTempDirs(); });
    _reader = [MRReaderController new];
    [_reader showWindow];

    NSString *searchArg = nil;
    for (NSString *arg in NSProcessInfo.processInfo.arguments) {
        if ([arg.lowercaseString hasSuffix:@".epub"]) { [_reader openURL:[NSURL fileURLWithPath:arg]]; break; }
    }
    for (NSString *arg in NSProcessInfo.processInfo.arguments) {
        if ([arg hasPrefix:@"--search="]) searchArg = [arg substringFromIndex:9];
    }
    if (searchArg) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self->_reader runSearch:searchArg];
        });
    } else if ([NSProcessInfo.processInfo.arguments containsObject:@"--toc"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self->_reader toggleTOC];
        });
    } else if ([NSProcessInfo.processInfo.arguments containsObject:@"--settings"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self->_reader showSettings];
        });
    } else if ([self argPrefix:@"--resize"]) {
        NSString *v = [self argPrefix:@"--resize"];
        NSArray *wh = [v componentsSeparatedByString:@"x"];
        if (wh.count == 2) {
            NSSize sz = NSMakeSize([wh[0] doubleValue], [wh[1] doubleValue]);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                NSRect f = self->_reader.window.frame;
                [self->_reader.window setFrame:NSMakeRect(f.origin.x, f.origin.y + f.size.height - sz.height, sz.width, sz.height) display:YES];
            });
        }
    }
    if ([self argPrefix:@"--font"]) {
        NSInteger fs = [[self argPrefix:@"--font"] integerValue];
        if (fs > 0) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            MRPrefs.shared.fontSize = fs;
            [MRPrefs.shared save];
            [self->_reader applyStyle];
        });
    }
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--probe"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *js = @"(function(){var c=document.getElementById('moyu-col');var g=c?getComputedStyle(c):null;"
                            "var o={w:window.innerWidth,h:window.innerHeight,col:!!c,"
                            "sw:c?c.scrollWidth:-1,sh:c?c.scrollHeight:-1,"
                            "k:(window.__moyuRatio?window.__moyuRatio():-1),"
                            "tr:c?c.style.transform:'',"
                            "pm:getComputedStyle(document.documentElement).getPropertyValue('--moyu-pm'),"
                            "cwid:g?g.columnWidth:'',ccount:g?g.columnCount:'',cwidth:g?g.width:'',"
                            "padl:g?g.paddingLeft:'',chh:g?g.height:'',"
                            "cw2:c?c.clientWidth:-1,"
                            "ratio:(window.__moyuRatio?window.__moyuRatio():-1)};"
                            "return JSON.stringify(o);})()";
            [self->_reader.webView evaluateJavaScript:js completionHandler:^(id r, NSError *e){
                NSString *t = [NSString stringWithFormat:@"%@\nframe=%@\nweb=%@\nerr=%@", r,
                               NSStringFromRect(self->_reader.window.frame),
                               NSStringFromRect(self->_reader.webView.frame),
                               e.localizedDescription];
                [t writeToFile:@"/tmp/moyu_probe.txt" atomically:YES encoding:NSUTF8StringEncoding error:nil];
            }];
        });
    }
    if ([self argPrefix:@"--flip"]) {
        NSInteger k = [[self argPrefix:@"--flip"] integerValue];
        for (NSInteger i = 0; i < ABS(k); i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((1.6 + i * 0.5) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self->_reader turnPage:(k > 0 ? 1 : -1)];
            });
        }
    } else if ([NSProcessInfo.processInfo.arguments containsObject:@"--hide"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self->_reader concealNow];
        });
    } else if ([NSProcessInfo.processInfo.arguments containsObject:@"--mark"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self->_reader addBookmark];
        });
    } else if ([NSProcessInfo.processInfo.arguments containsObject:@"--library"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self->_reader showLibrary];
        });
    }
    [NSApp activateIgnoringOtherApps:YES];
    [self registerHotKey];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)s { return YES; }
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    if (!flag) { [_reader showWindow]; }
    return YES;
}
// 先在这里把需要保存的东西存好（此时窗口都还活着），再放行退出
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    [_reader applicationWillTerminate];
    return NSTerminateNow;
}
- (void)applicationWillTerminate:(NSNotification *)n { [_reader applicationWillTerminate]; }
- (BOOL)application:(NSApplication *)s openFile:(NSString *)file {
    [_reader openURL:[NSURL fileURLWithPath:file]];
    [_reader showWindow];
    return YES;
}

static OSStatus MRHotKeyHandler(EventHandlerCallRef next, EventRef ev, void *ud) {
    MRAppDelegate *d = (__bridge MRAppDelegate *)ud;
    if (d.reader.window.alphaValue > 0.5) [d.reader concealNow]; else [d.reader reveal];
    return noErr;
}
- (void)registerHotKey {
    EventTypeSpec t = {kEventClassKeyboard, kEventHotKeyPressed};
    InstallApplicationEventHandler(&MRHotKeyHandler, 1, &t, (__bridge void *)self, NULL);
    EventHotKeyID kid = {'MOYU', 1};
    RegisterEventHotKey(kVK_ANSI_R, controlKey | optionKey, kid, GetApplicationEventTarget(), 0, NULL);
}

- (void)buildMenu {
    NSMenu *main = [NSMenu new];
    NSMenuItem *appItem = [NSMenuItem new];
    [main addItem:appItem];
    NSMenu *appMenu = [NSMenu new];
    appItem.submenu = appMenu;
    [appMenu addItemWithTitle:@"关于 摸鱼阅读" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:NSMenuItem.separatorItem];
    [self add:appMenu title:@"外观设置…" sel:@selector(mSettings) key:@"," mods:NSEventModifierFlagCommand];
    [self add:appMenu title:@"书库" sel:@selector(mLibrary) key:@"l" mods:NSEventModifierFlagCommand];
    [appMenu addItem:NSMenuItem.separatorItem];
    [appMenu addItemWithTitle:@"退出 摸鱼阅读" action:@selector(terminate:) keyEquivalent:@"q"];

    NSMenuItem *fileItem = [NSMenuItem new];
    [main addItem:fileItem];
    NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:@"文件"];
    fileItem.submenu = fileMenu;
    [self add:fileMenu title:@"打开 EPUB…" sel:@selector(mOpen) key:@"o" mods:NSEventModifierFlagCommand];
    [fileMenu addItemWithTitle:@"关闭窗口" action:@selector(performClose:) keyEquivalent:@"w"];
    [self add:fileMenu title:@"从书库移除当前书…" sel:@selector(mRemoveCurrent) key:@"" mods:0];

    NSMenuItem *readItem = [NSMenuItem new];
    [main addItem:readItem];
    NSMenu *readMenu = [[NSMenu alloc] initWithTitle:@"阅读"];
    readItem.submenu = readMenu;
    [self add:readMenu title:@"目录" sel:@selector(mTOC) key:@"t" mods:NSEventModifierFlagCommand];
    [self add:readMenu title:@"搜索全书" sel:@selector(mSearch) key:@"f" mods:NSEventModifierFlagCommand];
    [self add:readMenu title:@"书签" sel:@selector(mMarks) key:@"d" mods:NSEventModifierFlagCommand];
    [readMenu addItem:NSMenuItem.separatorItem];
    [self add:readMenu title:@"下一章" sel:@selector(mNext) key:@"]" mods:NSEventModifierFlagCommand];
    [self add:readMenu title:@"上一章" sel:@selector(mPrev) key:@"[" mods:NSEventModifierFlagCommand];
    [readMenu addItem:NSMenuItem.separatorItem];
    [self add:readMenu title:@"放大字号" sel:@selector(mBigger) key:@"=" mods:NSEventModifierFlagCommand];
    [self add:readMenu title:@"缩小字号" sel:@selector(mSmaller) key:@"-" mods:NSEventModifierFlagCommand];
    [readMenu addItem:NSMenuItem.separatorItem];
    [self add:readMenu title:@"立即隐身" sel:@selector(mHide) key:@"h" mods:NSEventModifierFlagCommand | NSEventModifierFlagOption];

    NSApp.mainMenu = main;
}
- (void)add:(NSMenu *)menu title:(NSString *)t sel:(SEL)s key:(NSString *)k mods:(NSEventModifierFlags)m {
    NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:t action:s keyEquivalent:k];
    i.target = self;
    i.keyEquivalentModifierMask = m;
    [menu addItem:i];
}
- (void)mOpen { [_reader openDocument]; }
- (void)mTOC { [_reader toggleTOC]; }
- (void)mSettings { [_reader showSettings]; }
- (void)mLibrary { [_reader showLibrary]; }
- (void)mMarks { [_reader showBookmarks]; }
- (void)mNext { [_reader step:1]; }
- (void)mPrev { [_reader step:-1]; }
- (void)mBigger { [_reader bumpFont:2]; }
- (void)mSmaller { [_reader bumpFont:-2]; }
- (void)mHide { [_reader concealNow]; }
- (void)mRemoveCurrent { [_reader askRemoveCurrentBook]; }
- (void)mSearch {
    [_reader.window makeKeyAndOrderFront:nil];
    [_reader.window makeFirstResponder:_reader.toolbar.searchField];
}
@end

#pragma mark - main

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        // delegate 必须被强引用住，否则 NSApplication.delegate（weak）会留下野指针
        static MRAppDelegate *gDelegate;
        gDelegate = [MRAppDelegate new];
        app.delegate = gDelegate;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app run];
    }
    return 0;
}

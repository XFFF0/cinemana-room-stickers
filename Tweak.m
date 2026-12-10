// CinemanaStickers — image/GIF stickers for the Cinemana watch-room chat.
//  * Import sticker packs from a .zip (png/jpg/gif/webp) inside the app.
//  * Search GIFs on Giphy (API key can be set in-app with the 🔑 button).
// Everything travels as plain chat text, so the server/protocol is untouched:
//   "~gif:<giphyId | https url>"   "~img:<https url>"   (legacy "~stk:<emoji>")
// Imported stickers are uploaded (temporary, 72h) to litterbox.catbox.moe the first time they are sent,
// and the resulting URL is what the other members fetch.
#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>
#import <objc/runtime.h>
#import <zlib.h>

#ifndef GIPHY_KEY
#define GIPHY_KEY ""
#endif

static NSString *const kStk = @"~stk:";
static NSString *const kGif = @"~gif:";
static NSString *const kImg = @"~img:";
static const NSInteger kRichTag = 9001;
static const NSInteger kBtnTag  = 9002;
static const char kHidKey;

#pragma mark - Helpers

static BOOL CSHostAllowed(NSURL *u) {
    if (![u.scheme.lowercaseString isEqualToString:@"https"]) return NO;
    NSString *h = u.host.lowercaseString;
    for (NSString *ok in @[@"giphy.com", @"tenor.com", @"imgur.com", @"catbox.moe"]) {
        if ([h isEqualToString:ok] || [h hasSuffix:[@"." stringByAppendingString:ok]]) return YES;
    }
    return NO;
}

static NSURL *CSRemoteURL(NSString *arg, BOOL allowGiphyId) {
    arg = [arg stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!arg.length) return nil;
    if ([arg hasPrefix:@"http"]) {
        NSURL *u = [NSURL URLWithString:arg];
        return (u && CSHostAllowed(u)) ? u : nil;
    }
    if (!allowGiphyId) return nil;
    NSCharacterSet *bad = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
    if ([arg rangeOfCharacterFromSet:bad].location != NSNotFound) return nil;
    return [NSURL URLWithString:[NSString stringWithFormat:@"https://media.giphy.com/media/%@/200w.gif", arg]];
}

static NSURL *CSTokenURL(NSString *t) {
    if ([t hasPrefix:kGif]) return CSRemoteURL([t substringFromIndex:kGif.length], YES);
    if ([t hasPrefix:kImg]) return CSRemoteURL([t substringFromIndex:kImg.length], NO);
    return nil;
}

// 0 = text, 1 = emoji sticker (legacy), 2 = remote image/gif
static int CSKind(NSString *t) {
    if (![t isKindOfClass:NSString.class]) return 0;
    if ([t hasPrefix:kStk] && t.length > kStk.length && t.length < 40) return 1;
    if (([t hasPrefix:kGif] || [t hasPrefix:kImg]) && CSTokenURL(t)) return 2;
    return 0;
}
static CGFloat CSSize(NSString *t) { return CSKind(t) == 2 ? 150 : 84; }

static NSString *CSGiphyKey(void) {
    NSString *k = [NSUserDefaults.standardUserDefaults stringForKey:@"cs_giphy_key"];
    if (k.length) return k;
    NSString *b = @GIPHY_KEY;
    return b.length ? b : @"dc6zaTOxFJmzC";   // Giphy's public demo key (rate limited) — replace via the 🔑 button
}

static UIViewController *CSTopVC(void) {
    UIWindow *win = nil;
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes)
        if ([sc isKindOfClass:UIWindowScene.class])
            for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.isKeyWindow) win = w;
    UIViewController *v = win.rootViewController;
    while (v.presentedViewController) v = v.presentedViewController;
    return v;
}

#pragma mark - Caches / loading

static NSCache *CSCache(void) {
    static NSCache *c; static dispatch_once_t o;
    dispatch_once(&o, ^{ c = [NSCache new]; c.totalCostLimit = 48 * 1024 * 1024; });
    return c;
}

static UIImage *CSAnimated(NSData *d) {
    CGImageSourceRef s = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
    if (!s) return nil;
    size_t n = CGImageSourceGetCount(s);
    if (n <= 1) { CFRelease(s); return [UIImage imageWithData:d]; }
    size_t step = n > 60 ? (n + 59) / 60 : 1;
    NSMutableArray *frames = [NSMutableArray array];
    double total = 0;
    for (size_t i = 0; i < n; i += step) {
        CGImageRef cg = CGImageSourceCreateImageAtIndex(s, i, NULL);
        if (!cg) continue;
        double delay = 0.1;
        CFDictionaryRef p = CGImageSourceCopyPropertiesAtIndex(s, i, NULL);
        if (p) {
            CFDictionaryRef g = CFDictionaryGetValue(p, kCGImagePropertyGIFDictionary);
            if (g) {
                NSNumber *v = (__bridge NSNumber *)CFDictionaryGetValue(g, kCGImagePropertyGIFUnclampedDelayTime);
                if (!v || v.doubleValue <= 0.011) v = (__bridge NSNumber *)CFDictionaryGetValue(g, kCGImagePropertyGIFDelayTime);
                if (v && v.doubleValue > 0.011) delay = v.doubleValue;
            }
            CFRelease(p);
        }
        total += delay * step;
        [frames addObject:[UIImage imageWithCGImage:cg]];
        CGImageRelease(cg);
    }
    CFRelease(s);
    return frames.count ? [UIImage animatedImageWithImages:frames duration:MAX(total, 0.2)] : nil;
}

static void CSLoad(NSURL *url, BOOL animated, void (^done)(UIImage *)) {
    NSString *key = [NSString stringWithFormat:@"%d|%@", animated, url.absoluteString];
    UIImage *hit = [CSCache() objectForKey:key];
    if (hit) { done(hit); return; }
    NSURLRequest *rq = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReturnCacheDataElseLoad timeoutInterval:20];
    [[NSURLSession.sharedSession dataTaskWithRequest:rq completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        UIImage *img = nil;
        if (d.length && d.length < 5 * 1000 * 1000) img = animated ? CSAnimated(d) : [UIImage imageWithData:d];
        if (img) [CSCache() setObject:img forKey:key cost:d.length * 4];
        dispatch_async(dispatch_get_main_queue(), ^{ done(img); });
    }] resume];
}

static void CSThumb(NSString *path, void (^done)(UIImage *)) {
    NSString *key = [@"t|" stringByAppendingString:path];
    UIImage *hit = [CSCache() objectForKey:key];
    if (hit) { done(hit); return; }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UIImage *img = nil;
        CGImageSourceRef s = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
        if (s) {
            NSDictionary *o = @{(id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                                (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                                (id)kCGImageSourceThumbnailMaxPixelSize: @240};
            CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(s, 0, (__bridge CFDictionaryRef)o);
            if (cg) { img = [UIImage imageWithCGImage:cg]; CGImageRelease(cg); }
            CFRelease(s);
        }
        if (img) [CSCache() setObject:img forKey:key cost:240 * 240 * 4];
        dispatch_async(dispatch_get_main_queue(), ^{ done(img); });
    });
}

#pragma mark - Sticker packs on disk

static NSString *CSRoot(void) {
    NSString *d = [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
                    stringByAppendingPathComponent:@"CinemanaStickers"] copy];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}

static NSArray<NSString *> *CSPacks(void) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:CSRoot() error:nil]) {
        BOOL dir = NO;
        if ([NSFileManager.defaultManager fileExistsAtPath:[CSRoot() stringByAppendingPathComponent:n] isDirectory:&dir] && dir) [out addObject:n];
    }
    return [out sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

static NSArray<NSString *> *CSFiles(NSString *pack) {
    NSString *dir = [CSRoot() stringByAppendingPathComponent:pack];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *n in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
        [out addObject:[dir stringByAppendingPathComponent:n]];
    return out;
}

static uint32_t rd32(const uint8_t *p) { return p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24); }
static uint16_t rd16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }

static NSInteger CSUnzip(NSString *zipPath, NSString *dest) {
    NSData *z = [NSData dataWithContentsOfFile:zipPath options:NSDataReadingMappedIfSafe error:nil];
    if (z.length < 22) return 0;
    const uint8_t *b = z.bytes; long n = (long)z.length;
    long e = -1;
    for (long i = n - 22; i >= 0 && i >= n - 22 - 65535; i--) if (rd32(b + i) == 0x06054b50) { e = i; break; }
    if (e < 0) return 0;
    uint16_t cnt = rd16(b + e + 10); uint32_t cdOff = rd32(b + e + 16);
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm removeItemAtPath:dest error:nil];
    [fm createDirectoryAtPath:dest withIntermediateDirectories:YES attributes:nil error:nil];
    NSSet *exts = [NSSet setWithArray:@[@"png", @"jpg", @"jpeg", @"gif", @"webp"]];
    long p = cdOff; NSInteger made = 0;
    for (int k = 0; k < cnt && made < 300; k++) {
        if (p + 46 > n || rd32(b + p) != 0x02014b50) break;
        uint16_t method = rd16(b + p + 10); uint32_t csz = rd32(b + p + 20), usz = rd32(b + p + 24);
        uint16_t nl = rd16(b + p + 28), el = rd16(b + p + 30), cl = rd16(b + p + 32); uint32_t lo = rd32(b + p + 42);
        if (p + 46 + nl > n) break;
        NSString *name = [[NSString alloc] initWithBytes:b + p + 46 length:nl encoding:NSUTF8StringEncoding]
                      ?: [[NSString alloc] initWithBytes:b + p + 46 length:nl encoding:NSISOLatin1StringEncoding];
        p += 46 + nl + el + cl;
        if (!name.length || [name hasSuffix:@"/"] || [name containsString:@"__MACOSX"]) continue;
        NSString *base = name.lastPathComponent;
        if ([base hasPrefix:@"."]) continue;
        NSString *ext = base.pathExtension.lowercaseString;
        if (![exts containsObject:ext]) continue;
        if (usz == 0 || usz > 4000000) continue;
        if ((long)lo + 30 > n || rd32(b + lo) != 0x04034b50) continue;
        long ds = (long)lo + 30 + rd16(b + lo + 26) + rd16(b + lo + 28);
        if (ds + (long)csz > n) continue;
        NSMutableData *out = nil;
        if (method == 0) {
            out = [NSMutableData dataWithBytes:b + ds length:csz];
        } else if (method == 8) {
            out = [NSMutableData dataWithLength:usz];
            z_stream s; memset(&s, 0, sizeof s);
            s.next_in = (Bytef *)(b + ds); s.avail_in = csz; s.next_out = out.mutableBytes; s.avail_out = usz;
            if (inflateInit2(&s, -15) != Z_OK) continue;
            int r = inflate(&s, Z_FINISH);
            uLong tot = s.total_out;
            inflateEnd(&s);
            if (r != Z_STREAM_END) continue;
            out.length = tot;
        } else continue;
        NSString *stem = [[[base stringByDeletingPathExtension] componentsSeparatedByCharactersInSet:
                           [[NSCharacterSet alphanumericCharacterSet] invertedSet]] componentsJoinedByString:@""];
        if (stem.length > 20) stem = [stem substringToIndex:20];
        if (!stem.length) stem = @"s";
        NSString *fn = [NSString stringWithFormat:@"%03ld_%@.%@", (long)made, stem, ext];
        if ([out writeToFile:[dest stringByAppendingPathComponent:fn] atomically:YES]) made++;
    }
    return made;
}

#pragma mark - Upload (temporary host) for imported stickers

static void CSUpload(NSString *path, void (^done)(NSString *url)) {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    NSDictionary *hit = [ud dictionaryForKey:@"cs_upload_cache"][path];
    if (hit && [NSDate date].timeIntervalSince1970 - [hit[@"ts"] doubleValue] < 68 * 3600) { done(hit[@"url"]); return; }
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length || data.length > 4000000) { done(nil); return; }
    NSString *bd = [@"----cs" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSMutableData *body = [NSMutableData data];
    void (^field)(NSString *, NSString *) = ^(NSString *k, NSString *v) {
        [body appendData:[[NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"%@\"\r\n\r\n%@\r\n", bd, k, v] dataUsingEncoding:NSUTF8StringEncoding]];
    };
    field(@"reqtype", @"fileupload");
    field(@"time", @"72h");
    NSString *fname = [@"s." stringByAppendingString:path.pathExtension.lowercaseString];
    [body appendData:[[NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"fileToUpload\"; filename=\"%@\"\r\nContent-Type: application/octet-stream\r\n\r\n", bd, fname] dataUsingEncoding:NSUTF8StringEncoding]];
    [body appendData:data];
    [body appendData:[[NSString stringWithFormat:@"\r\n--%@--\r\n", bd] dataUsingEncoding:NSUTF8StringEncoding]];
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://litterbox.catbox.moe/resources/internals/api.php"]];
    rq.HTTPMethod = @"POST"; rq.timeoutInterval = 40;
    [rq setValue:[@"multipart/form-data; boundary=" stringByAppendingString:bd] forHTTPHeaderField:@"Content-Type"];
    rq.HTTPBody = body;
    [[NSURLSession.sharedSession dataTaskWithRequest:rq completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSString *s = d ? [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
        NSURL *u = [s hasPrefix:@"https://"] ? [NSURL URLWithString:s] : nil;
        NSString *res = (u && CSHostAllowed(u)) ? s : nil;
        if (res) {
            NSMutableDictionary *c = [[ud dictionaryForKey:@"cs_upload_cache"] mutableCopy] ?: [NSMutableDictionary dictionary];
            c[path] = @{@"url": res, @"ts": @([NSDate date].timeIntervalSince1970)};
            [ud setObject:c forKey:@"cs_upload_cache"];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ done(res); });
    }] resume];
}

#pragma mark - Message rendering

static void (*orig_configure)(id, SEL, NSDictionary *, double);
static double (*orig_height)(id, SEL, NSDictionary *, double);
static void (*orig_layout)(id, SEL);

static BOOL CSIsSystem(NSDictionary *m) { return [m[@"k"] isKindOfClass:NSString.class] && [m[@"k"] isEqualToString:@"s"]; }

static NSDictionary *CSBlankText(NSDictionary *m) {
    NSMutableDictionary *c = [m mutableCopy];
    c[@"text"] = @" ";
    return c;
}

static void CSCleanCell(id cell) {
    UIView *bubble = [cell valueForKey:@"bubble"];
    [[bubble viewWithTag:kRichTag] removeFromSuperview];
    if ([objc_getAssociatedObject(cell, &kHidKey) boolValue]) {
        [[cell valueForKey:@"textL"] setHidden:NO];
        objc_setAssociatedObject(cell, &kHidKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void new_configure(id self, SEL _cmd, NSDictionary *msg, double w) {
    CSCleanCell(self);
    NSString *t = [msg isKindOfClass:NSDictionary.class] ? msg[@"text"] : nil;
    int kind = CSIsSystem(msg) ? 0 : CSKind(t);
    if (!kind) { orig_configure(self, _cmd, msg, w); return; }

    orig_configure(self, _cmd, CSBlankText(msg), w);

    UIView *bubble = [self valueForKey:@"bubble"];
    UILabel *tl = [self valueForKey:@"textL"];
    UILabel *ed = [self valueForKey:@"edL"];
    BOOL me = [msg[@"me"] boolValue];
    CGFloat S = CSSize(t);
    CGRect bf = bubble.frame, tf = tl.frame;
    CGFloat pad = MAX(tf.origin.x, 8);
    CGFloat newW = MAX(bf.size.width, S + pad * 2);
    CGFloat delta = newW - bf.size.width;
    if (me) bf.origin.x -= delta;
    bf.size.width = newW;
    bf.size.height += S;
    bubble.frame = bf;
    if (kind == 2) bubble.backgroundColor = UIColor.clearColor;
    if (ed && !ed.hidden) { CGRect ef = ed.frame; ef.origin.y += S; ed.frame = ef; }

    tl.hidden = YES;
    objc_setAssociatedObject(self, &kHidKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(pad, tf.origin.y, S, S)];
    box.tag = kRichTag;
    box.userInteractionEnabled = NO;
    [bubble addSubview:box];

    if (kind == 1) {
        UILabel *l = [[UILabel alloc] initWithFrame:box.bounds];
        l.text = [t substringFromIndex:kStk.length];
        l.font = [UIFont systemFontOfSize:S * 0.78];
        l.textAlignment = NSTextAlignmentCenter;
        l.adjustsFontSizeToFitWidth = YES;
        l.minimumScaleFactor = 0.3;
        [box addSubview:l];
    } else {
        UIImageView *iv = [[UIImageView alloc] initWithFrame:box.bounds];
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.layer.cornerRadius = 10; iv.clipsToBounds = YES;
        [box addSubview:iv];
        __weak UIImageView *wiv = iv;
        CSLoad(CSTokenURL(t), YES, ^(UIImage *img) { if (img) { wiv.image = img; [wiv startAnimating]; } });
    }
}

static double new_height(id self, SEL _cmd, NSDictionary *msg, double w) {
    NSString *t = [msg isKindOfClass:NSDictionary.class] ? msg[@"text"] : nil;
    if (!CSIsSystem(msg) && CSKind(t)) return orig_height(self, _cmd, CSBlankText(msg), w) + CSSize(t);
    return orig_height(self, _cmd, msg, w);
}

#pragma mark - Picker sheet

@interface CSSheet : UIView <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UITextFieldDelegate, UIDocumentPickerDelegate>
@property (nonatomic, weak) UIView *panel;
@property (nonatomic, strong) UISegmentedControl *seg;
@property (nonatomic, strong) UIButton *closeB, *keyB;
@property (nonatomic, strong) UIScrollView *packBar;
@property (nonatomic, strong) UICollectionView *stk, *gifs;
@property (nonatomic, strong) UITextField *q;
@property (nonatomic, strong) UILabel *status;
@property (nonatomic, strong) NSArray<NSString *> *packs, *files;
@property (nonatomic, strong) NSArray<NSDictionary *> *results;
@property (nonatomic, copy) NSString *selPack;
@property (nonatomic, strong) NSURLSessionDataTask *task;
@property (nonatomic, assign) BOOL busy;
@end

static CSSheet *gSheet;

static void CSPlaceSheet(UIView *panel) {
    if (!gSheet || gSheet.superview != panel) return;
    UITextField *f = [panel valueForKey:@"_field"];
    if (!f) return;
    CGRect fr = [panel convertRect:f.frame fromView:f.superview];
    CGFloat bottom = fr.origin.y - 6;
    CGFloat top = MAX(56, bottom - 360);
    gSheet.frame = CGRectMake(0, top, panel.bounds.size.width, MAX(140, bottom - top));
}

@implementation CSSheet

+ (void)showFor:(UIView *)panel {
    if (gSheet.superview == panel) { [gSheet removeFromSuperview]; gSheet = nil; return; }   // toggle
    [gSheet removeFromSuperview];
    CSSheet *s = [[CSSheet alloc] initWithFrame:CGRectMake(0, 60, panel.bounds.size.width, 300)];
    s.panel = panel;
    [panel addSubview:s];
    gSheet = s;
    CSPlaceSheet(panel);
    [panel bringSubviewToFront:s];
}

- (instancetype)initWithFrame:(CGRect)f {
    if (!(self = [super initWithFrame:f])) return nil;
    UIVisualEffectView *bg = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
    bg.frame = self.bounds; bg.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:bg];
    self.layer.cornerRadius = 16; self.clipsToBounds = YES;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    _seg = [[UISegmentedControl alloc] initWithItems:@[@"ستيكرات", @"GIF"]];
    _seg.selectedSegmentIndex = 0;
    [_seg addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventValueChanged];
    [self addSubview:_seg];

    _closeB = [UIButton buttonWithType:UIButtonTypeSystem];
    [_closeB setTitle:@"✕" forState:UIControlStateNormal];
    _closeB.titleLabel.font = [UIFont systemFontOfSize:18];
    [_closeB addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_closeB];

    _packBar = [UIScrollView new];
    _packBar.showsHorizontalScrollIndicator = NO;
    [self addSubview:_packBar];

    UICollectionViewFlowLayout *l1 = [UICollectionViewFlowLayout new];
    l1.minimumInteritemSpacing = 6; l1.minimumLineSpacing = 6; l1.sectionInset = UIEdgeInsetsMake(4, 8, 8, 8);
    _stk = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:l1];
    _stk.backgroundColor = UIColor.clearColor; _stk.dataSource = self; _stk.delegate = self;
    [_stk registerClass:UICollectionViewCell.class forCellWithReuseIdentifier:@"s"];
    [self addSubview:_stk];

    _q = [UITextField new];
    _q.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"ابحث عن GIF أو الصق رابط"
        attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.45]}];
    _q.textColor = UIColor.whiteColor;
    _q.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    _q.layer.cornerRadius = 10;
    _q.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)]; _q.leftViewMode = UITextFieldViewModeAlways;
    _q.clearButtonMode = UITextFieldViewModeWhileEditing;
    _q.returnKeyType = UIReturnKeySearch;
    _q.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _q.autocorrectionType = UITextAutocorrectionTypeNo;
    _q.delegate = self; _q.hidden = YES;
    [self addSubview:_q];

    _keyB = [UIButton buttonWithType:UIButtonTypeSystem];
    [_keyB setTitle:@"🔑" forState:UIControlStateNormal];
    _keyB.titleLabel.font = [UIFont systemFontOfSize:18];
    [_keyB addTarget:self action:@selector(askKey) forControlEvents:UIControlEventTouchUpInside];
    _keyB.hidden = YES;
    [self addSubview:_keyB];

    UICollectionViewFlowLayout *l2 = [UICollectionViewFlowLayout new];
    l2.minimumInteritemSpacing = 6; l2.minimumLineSpacing = 6; l2.sectionInset = UIEdgeInsetsMake(4, 8, 8, 8);
    _gifs = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:l2];
    _gifs.backgroundColor = UIColor.clearColor; _gifs.dataSource = self; _gifs.delegate = self; _gifs.hidden = YES;
    [_gifs registerClass:UICollectionViewCell.class forCellWithReuseIdentifier:@"g"];
    [self addSubview:_gifs];

    _status = [UILabel new];
    _status.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    _status.font = [UIFont systemFontOfSize:13];
    _status.textAlignment = NSTextAlignmentCenter;
    _status.numberOfLines = 2;
    _status.hidden = YES;
    [self addSubview:_status];

    [self reloadPacks];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    _seg.frame = CGRectMake(8, 8, MIN(180, W - 60), 30);
    _closeB.frame = CGRectMake(W - 44, 4, 40, 38);
    _packBar.frame = CGRectMake(0, 44, W, 36);
    _stk.frame = CGRectMake(0, 84, W, H - 84);
    _q.frame = CGRectMake(8, 44, W - 56, 34);
    _keyB.frame = CGRectMake(W - 44, 42, 40, 38);
    _gifs.frame = CGRectMake(0, 104, W, H - 104);
    _status.frame = CGRectMake(12, 84, W - 24, 36);
    if (!_stk.hidden && !_status.hidden) _status.center = CGPointMake(W / 2, H / 2 + 20);
    [_stk.collectionViewLayout invalidateLayout];
    [_gifs.collectionViewLayout invalidateLayout];
}

- (void)say:(NSString *)s { _status.text = s; _status.hidden = !s.length; [self setNeedsLayout]; }

- (void)close { [self endEditing:YES]; [self removeFromSuperview]; if (gSheet == self) gSheet = nil; }

- (void)segChanged {
    BOOL g = _seg.selectedSegmentIndex == 1;
    _stk.hidden = g; _packBar.hidden = g; _q.hidden = !g; _gifs.hidden = !g; _keyB.hidden = !g;
    [self say:nil];
    if (g) { if (!_results) [self search:@""]; }
    else [self reloadPacks];
}

- (void)send:(NSString *)token {
    UITextField *f = [(NSObject *)_panel valueForKey:@"_field"];
    NSString *draft = f.text;
    f.text = token;
    SEL sel = NSSelectorFromString(@"sendTap");
    if ([_panel respondsToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [_panel performSelector:sel];
#pragma clang diagnostic pop
    }
    if (draft.length && ![f.text length]) f.text = draft;
    [self close];
}

#pragma mark Packs

- (void)reloadPacks {
    _packs = CSPacks();
    if (!_selPack || ![_packs containsObject:_selPack]) _selPack = _packs.firstObject;
    _files = _selPack ? CSFiles(_selPack) : @[];
    for (UIView *v in _packBar.subviews) [v removeFromSuperview];
    CGFloat x = 8;
    NSMutableArray *titles = [NSMutableArray arrayWithObject:@"＋ ZIP"];
    [titles addObjectsFromArray:_packs];
    for (NSUInteger i = 0; i < titles.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.tag = (NSInteger)i;
        [b setTitle:titles[i] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        BOOL sel = i > 0 && [titles[i] isEqualToString:_selPack];
        b.backgroundColor = [UIColor colorWithWhite:1 alpha:sel ? 0.30 : 0.12];
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        b.layer.cornerRadius = 15;
        CGFloat w = MIN(160, [titles[i] sizeWithAttributes:@{NSFontAttributeName: b.titleLabel.font}].width + 24);
        b.frame = CGRectMake(x, 2, w, 30);
        x += w + 6;
        [b addTarget:self action:@selector(packTap:) forControlEvents:UIControlEventTouchUpInside];
        if (i > 0) [b addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(packHold:)]];
        [_packBar addSubview:b];
    }
    _packBar.contentSize = CGSizeMake(x + 8, 34);
    [_stk reloadData];
    [self say:_packs.count ? nil : @"اضغط ＋ ZIP لاستيراد حزمة ستيكرات (صور / GIF)"];
}

- (void)packTap:(UIButton *)b {
    if (b.tag == 0) { [self importZip]; return; }
    _selPack = _packs[b.tag - 1];
    [self reloadPacks];
}

- (void)packHold:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    NSString *pack = _packs[g.view.tag - 1];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"حذف الحزمة؟" message:pack preferredStyle:UIAlertControllerStyleAlert];
    __weak CSSheet *ws = self;
    [a addAction:[UIAlertAction actionWithTitle:@"حذف" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [NSFileManager.defaultManager removeItemAtPath:[CSRoot() stringByAppendingPathComponent:pack] error:nil];
        [ws reloadPacks];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"إلغاء" style:UIAlertActionStyleCancel handler:nil]];
    [CSTopVC() presentViewController:a animated:YES completion:nil];
}

- (void)importZip {
    UIDocumentPickerViewController *pk = [[UIDocumentPickerViewController alloc]
        initWithDocumentTypes:@[@"public.zip-archive", @"com.pkware.zip-archive", @"public.archive"] inMode:UIDocumentPickerModeImport];
    pk.delegate = self;
    [CSTopVC() presentViewController:pk animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)c didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *u = urls.firstObject;
    if (!u) return;
    NSString *stem = [[u.lastPathComponent stringByDeletingPathExtension] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    if (!stem.length) stem = @"Pack";
    if (stem.length > 24) stem = [stem substringToIndex:24];
    [self say:@"جاري الاستيراد…"];
    __weak CSSheet *ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSInteger n = CSUnzip(u.path, [CSRoot() stringByAppendingPathComponent:stem]);
        if (n == 0) [NSFileManager.defaultManager removeItemAtPath:[CSRoot() stringByAppendingPathComponent:stem] error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (n > 0) ws.selPack = stem;
            [ws reloadPacks];
            if (n == 0) [ws say:@"ما لقيت صور داخل الـ ZIP (png / jpg / gif / webp)"];
        });
    });
}

- (void)stickerHold:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    NSIndexPath *ip = [_stk indexPathForCell:(UICollectionViewCell *)g.view];
    if (!ip) return;
    NSString *path = _files[ip.item];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"حذف الستيكر؟" message:nil preferredStyle:UIAlertControllerStyleAlert];
    __weak CSSheet *ws = self;
    [a addAction:[UIAlertAction actionWithTitle:@"حذف" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        [ws reloadPacks];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"إلغاء" style:UIAlertActionStyleCancel handler:nil]];
    [CSTopVC() presentViewController:a animated:YES completion:nil];
}

- (void)sendFile:(NSString *)path {
    if (_busy) return;
    _busy = YES;
    [self say:@"جاري رفع الستيكر…"];
    __weak CSSheet *ws = self;
    CSUpload(path, ^(NSString *url) {
        ws.busy = NO;
        NSString *tok = url ? [kImg stringByAppendingString:url] : nil;
        if (!tok || tok.length > 295) { [ws say:@"فشل رفع الستيكر. تحقق من الإنترنت أو جرب صورة أصغر (أقل من 4MB)"]; return; }
        [ws send:tok];
    });
}

#pragma mark Giphy

- (void)askKey {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"مفتاح Giphy" message:@"الصق الـ API key من developers.giphy.com" preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *t) {
        t.text = [NSUserDefaults.standardUserDefaults stringForKey:@"cs_giphy_key"];
        t.autocapitalizationType = UITextAutocapitalizationTypeNone; t.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    __weak CSSheet *ws = self;
    [a addAction:[UIAlertAction actionWithTitle:@"حفظ" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *k = [a.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [NSUserDefaults.standardUserDefaults setObject:k forKey:@"cs_giphy_key"];
        ws.results = nil; [ws search:ws.q.text ?: @""];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"إلغاء" style:UIAlertActionStyleCancel handler:nil]];
    [CSTopVC() presentViewController:a animated:YES completion:nil];
}

- (void)search:(NSString *)s {
    [_task cancel];
    NSString *key = CSGiphyKey();
    NSString *enc = [s stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet] ?: @"";
    NSString *u = s.length
        ? [NSString stringWithFormat:@"https://api.giphy.com/v1/gifs/search?api_key=%@&limit=40&rating=pg-13&q=%@", key, enc]
        : [NSString stringWithFormat:@"https://api.giphy.com/v1/gifs/trending?api_key=%@&limit=40&rating=pg-13", key];
    [self say:@"جاري البحث…"];
    __weak CSSheet *ws = self;
    _task = [NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:u] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        if (e.code == NSURLErrorCancelled) return;
        NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        NSMutableArray *out = [NSMutableArray array];
        if ([j isKindOfClass:NSDictionary.class] && [j[@"data"] isKindOfClass:NSArray.class])
            for (NSDictionary *it in j[@"data"]) {
                NSString *gid = it[@"id"];
                NSString *th = it[@"images"][@"fixed_width_small_still"][@"url"] ?: it[@"images"][@"fixed_width_still"][@"url"];
                if (gid.length && th.length) [out addObject:@{@"id": gid, @"thumb": th}];
            }
        NSInteger code = [j[@"meta"][@"status"] integerValue];
        dispatch_async(dispatch_get_main_queue(), ^{
            ws.results = out; [ws.gifs reloadData];
            if (out.count) [ws say:nil];
            else if (!d) [ws say:@"ما كدرت أتصل بـ Giphy. تحقق من الإنترنت"];
            else if (code == 401 || code == 403 || code == 429) [ws say:[NSString stringWithFormat:@"Giphy رفض المفتاح (%ld). اضغط 🔑 والصق مفتاحك", (long)code]];
            else [ws say:@"لا توجد نتائج"];
        });
    }];
    [_task resume];
}

- (BOOL)textFieldShouldReturn:(UITextField *)tf {
    NSString *t = [tf.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([t hasPrefix:@"http"]) {
        NSString *tok = [kImg stringByAppendingString:t];
        if (CSKind(tok) == 2 && tok.length <= 295) { [self send:tok]; return YES; }
        tf.text = @""; [self say:@"الرابط غير مدعوم (Giphy / Tenor / Imgur فقط)"];
        return YES;
    }
    [tf resignFirstResponder];
    [self search:t];
    return YES;
}

#pragma mark Collections

- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)s {
    return cv == _stk ? (NSInteger)_files.count : (NSInteger)_results.count;
}

- (CGSize)collectionView:(UICollectionView *)cv layout:(UICollectionViewLayout *)l sizeForItemAtIndexPath:(NSIndexPath *)ip {
    CGFloat W = cv.bounds.size.width - 16;
    NSInteger cols = cv == _stk ? MAX(3, (NSInteger)(W / 84)) : MAX(2, (NSInteger)(W / 120));
    CGFloat w = floor((W - 6 * (cols - 1)) / cols);
    return CGSizeMake(w, cv == _stk ? w : w * 0.75);
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)cv cellForItemAtIndexPath:(NSIndexPath *)ip {
    BOOL isStk = cv == _stk;
    UICollectionViewCell *c = [cv dequeueReusableCellWithReuseIdentifier:(isStk ? @"s" : @"g") forIndexPath:ip];
    UIImageView *iv = (UIImageView *)[c.contentView viewWithTag:77];
    if (!iv) {
        iv = [[UIImageView alloc] initWithFrame:c.contentView.bounds];
        iv.tag = 77;
        iv.contentMode = isStk ? UIViewContentModeScaleAspectFit : UIViewContentModeScaleAspectFill;
        iv.clipsToBounds = YES; iv.layer.cornerRadius = 8;
        iv.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
        iv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [c.contentView addSubview:iv];
        if (isStk) [c addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(stickerHold:)]];
    }
    iv.image = nil;
    NSString *tag = isStk ? _files[ip.item] : _results[ip.item][@"id"];
    iv.accessibilityIdentifier = tag;
    __weak UIImageView *wiv = iv;
    void (^set)(UIImage *) = ^(UIImage *img) { if ([wiv.accessibilityIdentifier isEqualToString:tag]) wiv.image = img; };
    if (isStk) CSThumb(tag, set);
    else CSLoad([NSURL URLWithString:_results[ip.item][@"thumb"]], NO, set);
    return c;
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)ip {
    if (cv == _stk) [self sendFile:_files[ip.item]];
    else [self send:[kGif stringByAppendingString:_results[ip.item][@"id"]]];
}

@end

#pragma mark - Input bar button

static void cs_openPicker(id self, SEL _cmd) { [CSSheet showFor:self]; }

static void new_layout(id self, SEL _cmd) {
    orig_layout(self, _cmd);
    UITextField *f = [self valueForKey:@"_field"];
    UIButton *send = [self valueForKey:@"_sendB"];
    UIView *c = f.superview;
    if (!f || !send || !c) return;
    UIButton *btn = (UIButton *)[c viewWithTag:kBtnTag];
    if (!btn) {
        btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = kBtnTag;
        [btn setTitle:@"😊" forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:22];
        [btn addTarget:self action:NSSelectorFromString(@"cs_openPicker") forControlEvents:UIControlEventTouchUpInside];
        [c addSubview:btn];
    }
    CGRect sf = [c convertRect:send.frame fromView:send.superview];
    CGRect ff = f.frame;
    CGFloat bw = 34;
    CGFloat bx = sf.origin.x - bw - 2;
    btn.frame = CGRectMake(bx, ff.origin.y, bw, ff.size.height);
    if (CGRectGetMaxX(ff) > bx - 4) { ff.size.width = MAX(60, bx - 4 - ff.origin.x); f.frame = ff; }
    CSPlaceSheet(self);
}

#pragma mark - Install

static BOOL gInstalled;

static BOOL CSInstall(void) {
    if (gInstalled) return YES;
    Class cell = objc_getClass("CPRCell"), panel = objc_getClass("CPRPanel");
    if (!cell || !panel) return NO;
    Method mc = class_getInstanceMethod(cell, NSSelectorFromString(@"configure:width:"));
    Method mh = class_getClassMethod(cell, NSSelectorFromString(@"heightFor:width:"));
    Method ml = class_getInstanceMethod(panel, @selector(layoutSubviews));
    if (!mc || !mh || !ml) return NO;
    orig_configure = (void *)method_setImplementation(mc, (IMP)new_configure);
    orig_height = (void *)method_setImplementation(mh, (IMP)new_height);
    orig_layout = (void *)method_setImplementation(ml, (IMP)new_layout);
    class_addMethod(panel, NSSelectorFromString(@"cs_openPicker"), (IMP)cs_openPicker, "v@:");
    gInstalled = YES;
    return YES;
}

static void CSRetry(int n) {
    if (CSInstall() || n <= 0) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ CSRetry(n - 1); });
}

__attribute__((constructor)) static void CSInit(void) {
    if (!CSInstall()) CSRetry(40);
}

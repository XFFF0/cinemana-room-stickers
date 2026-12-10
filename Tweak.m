// CinemanaStickers — adds stickers + GIFs to the Cinemana watch-room chat.
// Protocol-compatible: stickers/GIFs travel as plain chat text ("~stk:<emoji>", "~gif:<id|url>"),
// so users without this tweak just see the raw token and nothing breaks.
#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>
#import <objc/runtime.h>

#ifndef GIPHY_KEY
#define GIPHY_KEY ""
#endif

static NSString *const kStk = @"~stk:";
static NSString *const kGif = @"~gif:";
static const NSInteger kRichTag = 9001;
static const NSInteger kBtnTag  = 9002;
static const char kHidKey;

#pragma mark - Token helpers

static BOOL CSHostAllowed(NSURL *u) {
    if (![u.scheme.lowercaseString isEqualToString:@"https"]) return NO;
    NSString *h = u.host.lowercaseString;
    for (NSString *ok in @[@"giphy.com", @"tenor.com", @"imgur.com"]) {
        if ([h isEqualToString:ok] || [h hasSuffix:[@"." stringByAppendingString:ok]]) return YES;
    }
    return NO;
}

static NSURL *CSGifURL(NSString *arg) {
    arg = [arg stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!arg.length) return nil;
    if ([arg hasPrefix:@"http"]) {
        NSURL *u = [NSURL URLWithString:arg];
        return (u && CSHostAllowed(u)) ? u : nil;
    }
    NSCharacterSet *bad = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
    if ([arg rangeOfCharacterFromSet:bad].location != NSNotFound) return nil;
    return [NSURL URLWithString:[NSString stringWithFormat:@"https://media.giphy.com/media/%@/200w.gif", arg]];
}

// 0 = normal text, 1 = sticker, 2 = gif
static int CSKind(NSString *t) {
    if (![t isKindOfClass:NSString.class]) return 0;
    if ([t hasPrefix:kStk] && t.length > kStk.length && t.length < 40) return 1;
    if ([t hasPrefix:kGif] && t.length > kGif.length && CSGifURL([t substringFromIndex:kGif.length])) return 2;
    return 0;
}
static CGFloat CSSize(NSString *t) { return CSKind(t) == 2 ? 150 : 84; }

#pragma mark - GIF loading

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
    NSURLRequest *rq = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReturnCacheDataElseLoad timeoutInterval:15];
    [[NSURLSession.sharedSession dataTaskWithRequest:rq completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        UIImage *img = nil;
        if (d.length && d.length < 4 * 1000 * 1000) img = animated ? CSAnimated(d) : [UIImage imageWithData:d];
        if (img) [CSCache() setObject:img forKey:key cost:d.length * 4];
        dispatch_async(dispatch_get_main_queue(), ^{ done(img); });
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
        iv.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
        [box addSubview:iv];
        NSURL *u = CSGifURL([t substringFromIndex:kGif.length]);
        __weak UIImageView *wiv = iv;
        CSLoad(u, YES, ^(UIImage *img) { if (img) { wiv.image = img; [wiv startAnimating]; } });
    }
}

static double new_height(id self, SEL _cmd, NSDictionary *msg, double w) {
    NSString *t = [msg isKindOfClass:NSDictionary.class] ? msg[@"text"] : nil;
    if (!CSIsSystem(msg) && CSKind(t)) return orig_height(self, _cmd, CSBlankText(msg), w) + CSSize(t);
    return orig_height(self, _cmd, msg, w);
}

#pragma mark - Picker sheet

static NSArray<NSString *> *CSEmojis(void) {
    return @[@"😂",@"🤣",@"😍",@"😘",@"🥰",@"😎",@"🤩",@"😭",@"😡",@"🤬",@"😱",@"🥶",
             @"🤔",@"🙄",@"😴",@"🤮",@"🤡",@"👻",@"💀",@"👽",@"🙈",@"🙉",@"🙊",@"💩",
             @"👍",@"👎",@"👏",@"🙌",@"🙏",@"💪",@"🤝",@"✌️",@"🤞",@"👀",@"🧠",@"🔥",
             @"❤️",@"💔",@"💯",@"✨",@"🎉",@"🎬",@"🍿",@"📺",@"🎮",@"⚽️",@"🏆",@"👑",
             @"🌹",@"☕️",@"🍕",@"🍔",@"🎂",@"🚀",@"🌙",@"☀️",@"⚡️",@"🌈",@"🦁",@"🐐"];
}

@interface CSSheet : UIView <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UITextFieldDelegate>
@property (nonatomic, weak) UIView *panel;
@property (nonatomic, strong) UISegmentedControl *seg;
@property (nonatomic, strong) UIButton *closeB;
@property (nonatomic, strong) UICollectionView *stk, *gifs;
@property (nonatomic, strong) UITextField *q;
@property (nonatomic, strong) NSArray<NSDictionary *> *results;
@property (nonatomic, strong) NSURLSessionDataTask *task;
@end

static CSSheet *gSheet;

@implementation CSSheet

+ (void)showFor:(UIView *)panel {
    UIWindow *win = panel.window;
    if (!win) {
        for (UIScene *sc in UIApplication.sharedApplication.connectedScenes)
            if ([sc isKindOfClass:UIWindowScene.class])
                for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.isKeyWindow) win = w;
    }
    if (!win) return;
    [gSheet removeFromSuperview];
    CSSheet *s = [[CSSheet alloc] initWithFrame:CGRectMake(0, win.bounds.size.height - 360, win.bounds.size.width, 360)];
    s.panel = panel;
    s.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
    [win addSubview:s];
    gSheet = s;
}

- (instancetype)initWithFrame:(CGRect)f {
    if (!(self = [super initWithFrame:f])) return nil;
    UIVisualEffectView *bg = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
    bg.frame = self.bounds; bg.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:bg];
    self.layer.cornerRadius = 18; self.clipsToBounds = YES;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    _seg = [[UISegmentedControl alloc] initWithItems:@[@"ستيكرات", @"GIF"]];
    _seg.selectedSegmentIndex = 0;
    [_seg addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventValueChanged];
    [self addSubview:_seg];

    _closeB = [UIButton buttonWithType:UIButtonTypeSystem];
    [_closeB setTitle:@"✕" forState:UIControlStateNormal];
    _closeB.titleLabel.font = [UIFont systemFontOfSize:20];
    [_closeB addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_closeB];

    UICollectionViewFlowLayout *l1 = [UICollectionViewFlowLayout new];
    _stk = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:l1];
    _stk.backgroundColor = UIColor.clearColor; _stk.dataSource = self; _stk.delegate = self;
    [_stk registerClass:UICollectionViewCell.class forCellWithReuseIdentifier:@"s"];
    [self addSubview:_stk];

    _q = [UITextField new];
    _q.placeholder = @"ابحث عن GIF أو الصق رابط (Giphy / Tenor / Imgur)";
    _q.borderStyle = UITextBorderStyleRoundedRect;
    _q.returnKeyType = UIReturnKeySearch;
    _q.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _q.autocorrectionType = UITextAutocorrectionTypeNo;
    _q.delegate = self; _q.hidden = YES;
    [self addSubview:_q];

    UICollectionViewFlowLayout *l2 = [UICollectionViewFlowLayout new];
    _gifs = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:l2];
    _gifs.backgroundColor = UIColor.clearColor; _gifs.dataSource = self; _gifs.delegate = self; _gifs.hidden = YES;
    [_gifs registerClass:UICollectionViewCell.class forCellWithReuseIdentifier:@"g"];
    [self addSubview:_gifs];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    CGFloat bot = self.safeAreaInsets.bottom;
    _seg.frame = CGRectMake(12, 10, MIN(240, W - 70), 32);
    _closeB.frame = CGRectMake(W - 52, 6, 44, 40);
    _stk.frame = CGRectMake(0, 52, W, H - 52 - bot);
    _q.frame = CGRectMake(12, 52, W - 24, 36);
    _gifs.frame = CGRectMake(0, 94, W, H - 94 - bot);
}

- (void)close { [self endEditing:YES]; [self removeFromSuperview]; if (gSheet == self) gSheet = nil; }

- (void)segChanged {
    BOOL g = _seg.selectedSegmentIndex == 1;
    _stk.hidden = g; _q.hidden = !g; _gifs.hidden = !g;
    if (g && !_results) [self search:@""];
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

#pragma mark Giphy

- (void)search:(NSString *)s {
    NSString *key = @GIPHY_KEY;
    if (!key.length) return;
    [_task cancel];
    NSString *enc = [s stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet] ?: @"";
    NSString *u = s.length
        ? [NSString stringWithFormat:@"https://api.giphy.com/v1/gifs/search?api_key=%@&limit=30&rating=pg-13&q=%@", key, enc]
        : [NSString stringWithFormat:@"https://api.giphy.com/v1/gifs/trending?api_key=%@&limit=30&rating=pg-13", key];
    __weak CSSheet *ws = self;
    _task = [NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:u] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        if (!d) return;
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        NSMutableArray *out = [NSMutableArray array];
        for (NSDictionary *it in j[@"data"]) {
            NSString *gid = it[@"id"];
            NSString *th = it[@"images"][@"fixed_width_small_still"][@"url"] ?: it[@"images"][@"fixed_width_still"][@"url"];
            if (gid.length && th.length) [out addObject:@{@"id": gid, @"thumb": th}];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ ws.results = out; [ws.gifs reloadData]; });
    }];
    [_task resume];
}

- (BOOL)textFieldShouldReturn:(UITextField *)tf {
    NSString *t = [tf.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([t hasPrefix:@"http"]) {
        NSString *tok = [kGif stringByAppendingString:t];
        if (CSKind(tok) == 2 && tok.length <= 290) { [self send:tok]; return YES; }
        tf.text = @""; tf.placeholder = @"الرابط غير مدعوم (Giphy / Tenor / Imgur فقط)";
        return YES;
    }
    [tf resignFirstResponder];
    [self search:t];
    return YES;
}

#pragma mark Collection

- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)s {
    return cv == _stk ? CSEmojis().count : _results.count;
}

- (CGSize)collectionView:(UICollectionView *)cv layout:(UICollectionViewLayout *)l sizeForItemAtIndexPath:(NSIndexPath *)ip {
    CGFloat W = cv.bounds.size.width - 16;
    NSInteger cols = cv == _stk ? 6 : 3;
    CGFloat w = floor(W / cols) - 6;
    return CGSizeMake(w, cv == _stk ? w : w * 0.8);
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)cv cellForItemAtIndexPath:(NSIndexPath *)ip {
    UICollectionViewCell *c = [cv dequeueReusableCellWithReuseIdentifier:(cv == _stk ? @"s" : @"g") forIndexPath:ip];
    for (UIView *v in c.contentView.subviews) [v removeFromSuperview];
    if (cv == _stk) {
        UILabel *l = [[UILabel alloc] initWithFrame:c.contentView.bounds];
        l.text = CSEmojis()[ip.item]; l.textAlignment = NSTextAlignmentCenter;
        l.font = [UIFont systemFontOfSize:c.bounds.size.width * 0.7];
        l.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [c.contentView addSubview:l];
    } else {
        UIImageView *iv = [[UIImageView alloc] initWithFrame:c.contentView.bounds];
        iv.contentMode = UIViewContentModeScaleAspectFill; iv.clipsToBounds = YES; iv.layer.cornerRadius = 8;
        iv.backgroundColor = [UIColor colorWithWhite:1 alpha:0.1];
        iv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [c.contentView addSubview:iv];
        NSURL *u = [NSURL URLWithString:_results[ip.item][@"thumb"]];
        __weak UIImageView *wiv = iv;
        CSLoad(u, NO, ^(UIImage *img) { wiv.image = img; });
    }
    return c;
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)ip {
    if (cv == _stk) [self send:[kStk stringByAppendingString:CSEmojis()[ip.item]]];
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

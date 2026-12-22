#import "BCLanguage.h"
// Navegador completo con el motor de Safari: cada fuente "bc_webkit" tiene sus pestañas (WKWebView)
// en una ventana fuera de la pantalla; un temporizador copia la imagen de la pestaña activa a una textura.
// La sesión (cookies, inicios de sesión) queda en el almacén persistente de WebKit de la app.
#import "WebKitSource.h"
#import "Engine.h"
#import <objc/message.h>
#include <pthread.h>
#include <graphics/graphics.h>

typedef struct {
    obs_source_t *self;
    pthread_mutex_t lock;
    uint8_t *pixels; uint32_t w, h; bool dirty;
    gs_texture_t *tex; uint32_t tw, th;
    void *host;
} BCWebSrc;
static pthread_mutex_t gHostLock = PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary<NSValue *, BCWebHost *> *gHosts;

@interface BCWebHost () <WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate> {
@public
    BCWebSrc *_data;
}
- (instancetype)initWithSource:(obs_source_t *)src data:(BCWebSrc *)d width:(uint32_t)w height:(uint32_t)h urls:(NSArray<NSString *> *)urls active:(NSInteger)active;
- (void)settingsURL:(NSString *)url width:(uint32_t)w height:(uint32_t)h;
- (void)shutdown;
- (uint32_t)w; - (uint32_t)h;
@end

@interface BCWebStage : NSView
@property (nonatomic, weak) BCWebHost *host;
@property (nonatomic) NSRect visible, full;   // en 0…1 del lienzo
@property (nonatomic, strong) NSView *clip;
- (void)place;
@end

#pragma mark - Fuente de libobs

static const char *webName(void *unused) { return "Boig · navegador Safari"; }
static NSArray<NSString *> *tabsFrom(obs_data_t *s) {
    NSString *t = [NSString stringWithUTF8String:obs_data_get_string(s, "mesaTabs") ?: ""];
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *l in [t componentsSeparatedByString:@"\n"]) if (l.length) [a addObject:l];
    if (!a.count) { NSString *u = [NSString stringWithUTF8String:obs_data_get_string(s, "url") ?: ""]; [a addObject:u.length ? u : @"https://www.google.com"]; }
    return a;
}
static void *webCreate(obs_data_t *s, obs_source_t *source) {
    BCWebSrc *d = bzalloc(sizeof(BCWebSrc));
    d->self = source; pthread_mutex_init(&d->lock, NULL);
    d->w = (uint32_t)obs_data_get_int(s, "width") ?: 1920; d->h = (uint32_t)obs_data_get_int(s, "height") ?: 1080;
    NSArray *urls = tabsFrom(s); NSInteger active = (NSInteger)obs_data_get_int(s, "mesaTab");
    uint32_t w = d->w, h = d->h;
    void (^make)(void) = ^{
        BCWebHost *host = [[BCWebHost alloc] initWithSource:source data:d width:w height:h urls:urls active:active];
        pthread_mutex_lock(&gHostLock); d->host = (__bridge_retained void *)host; pthread_mutex_unlock(&gHostLock);
    };
    if (NSThread.isMainThread) make(); else dispatch_async(dispatch_get_main_queue(), make);
    return d;
}
static void webDestroy(void *data) {
    BCWebSrc *d = data;
    pthread_mutex_lock(&gHostLock);
    void *h = d->host; d->host = NULL;
    if (h) ((__bridge BCWebHost *)h)->_data = NULL;
    pthread_mutex_unlock(&gHostLock);
    if (h) dispatch_async(dispatch_get_main_queue(), ^{ BCWebHost *host = CFBridgingRelease(h); [host shutdown]; });
    obs_enter_graphics(); if (d->tex) gs_texture_destroy(d->tex); obs_leave_graphics();
    bfree(d->pixels); pthread_mutex_destroy(&d->lock); bfree(d);
}
static void webUpdate(void *data, obs_data_t *s) {
    BCWebSrc *d = data;
    NSString *url = [NSString stringWithUTF8String:obs_data_get_string(s, "url") ?: ""];
    uint32_t w = (uint32_t)obs_data_get_int(s, "width") ?: 1920, h = (uint32_t)obs_data_get_int(s, "height") ?: 1080;
    pthread_mutex_lock(&d->lock); d->w = w; d->h = h; pthread_mutex_unlock(&d->lock);
    dispatch_async(dispatch_get_main_queue(), ^{
        pthread_mutex_lock(&gHostLock); BCWebHost *host = d && d->host ? (__bridge BCWebHost *)d->host : nil; pthread_mutex_unlock(&gHostLock);
        [host settingsURL:url width:w height:h];
    });
}
static uint32_t webWidth(void *data) { return ((BCWebSrc *)data)->w; }
static uint32_t webHeight(void *data) { return ((BCWebSrc *)data)->h; }
static void webRender(void *data, gs_effect_t *unused) {
    BCWebSrc *d = data;
    pthread_mutex_lock(&d->lock);
    if (d->dirty && d->pixels) {
        if (d->tex && (gs_texture_get_width(d->tex) != d->tw || gs_texture_get_height(d->tex) != d->th)) { gs_texture_destroy(d->tex); d->tex = NULL; }
        if (!d->tex) d->tex = gs_texture_create(d->tw, d->th, GS_RGBA, 1, NULL, GS_DYNAMIC);
        if (d->tex) gs_texture_set_image(d->tex, d->pixels, d->tw * 4, false);
        d->dirty = false;
    }
    gs_texture_t *tex = d->tex; uint32_t w = d->w, h = d->h;
    pthread_mutex_unlock(&d->lock);
    if (!tex) return;
    gs_effect_t *eff = obs_get_base_effect(OBS_EFFECT_PREMULTIPLIED_ALPHA);
    const bool srgb = gs_framebuffer_srgb_enabled();
    gs_enable_framebuffer_srgb(false);
    gs_blend_state_push();
    gs_blend_function(GS_BLEND_ONE, GS_BLEND_INVSRCALPHA);
    gs_effect_set_texture(gs_effect_get_param_by_name(eff, "image"), tex);
    while (gs_effect_loop(eff, "Draw")) gs_draw_sprite(tex, 0, w, h);
    gs_blend_state_pop();
    gs_enable_framebuffer_srgb(srgb);
}
static void webDefaults(obs_data_t *s) {
    obs_data_set_default_int(s, "width", 1920); obs_data_set_default_int(s, "height", 1080);
    obs_data_set_default_string(s, "url", "https://www.google.com");
}
void BCRegisterWebKit(void) {
    struct obs_source_info info = {
        .id = "bc_webkit", .type = OBS_SOURCE_TYPE_INPUT, .output_flags = OBS_SOURCE_VIDEO | OBS_SOURCE_CUSTOM_DRAW,
        .get_name = webName, .create = webCreate, .destroy = webDestroy, .update = webUpdate, .get_defaults = webDefaults,
        .get_width = webWidth, .get_height = webHeight, .video_render = webRender,
    };
    obs_register_source(&info);
}
BOOL BCWebKitIsSource(obs_source_t *source) {
    return source && !strcmp(obs_source_get_unversioned_id(source) ?: "", "bc_webkit");
}

#pragma mark - Pestañas

@implementation BCWebHost {
    obs_source_t *_source; NSWindow *_park; NSMutableArray<WKWebView *> *_tabs; NSInteger _active;
    NSTimer *_timer; BOOL _pending; BCWebStage *_stage; uint32_t _w, _h; NSString *_lastURL;
    uint8_t *_buf; size_t _cap;
}
+ (instancetype)hostFor:(obs_source_t *)source { return source ? gHosts[[NSValue valueWithPointer:source]] : nil; }
- (NSArray<WKWebView *> *)tabs { return _tabs; }
- (NSInteger)active { return _active; }
- (WKWebView *)current { return _active >= 0 && _active < (NSInteger)_tabs.count ? _tabs[(NSUInteger)_active] : nil; }

- (instancetype)initWithSource:(obs_source_t *)src data:(BCWebSrc *)d width:(uint32_t)w height:(uint32_t)h urls:(NSArray<NSString *> *)urls active:(NSInteger)active {
    if (!(self = [super init])) return nil;
    _source = src; _data = d; _w = w; _h = h; _tabs = [NSMutableArray array];
    if (!gHosts) gHosts = [NSMutableDictionary dictionary];
    gHosts[[NSValue valueWithPointer:src]] = self;
    // Ventana aparcada fuera de la pantalla: las pestañas siguen vivas y pintándose aunque no se vean.
    _park = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, w, h) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    _park.releasedWhenClosed = NO; _park.ignoresMouseEvents = YES; _park.hasShadow = NO; _park.excludedFromWindowsMenu = YES;
    _park.collectionBehavior = NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
    [_park orderBack:nil];
    for (NSString *u in urls) [self addTab:[self makeWebView:nil] url:u];
    _active = MAX(0, MIN(active, (NSInteger)_tabs.count - 1));
    [self showActive];
    // Al ritmo del vídeo de la mesa (29,97 / 30 / 50 / 60 imágenes por segundo).
    struct obs_video_info ovi; double fps = obs_get_video_info(&ovi) && ovi.fps_den ? (double)ovi.fps_num / ovi.fps_den : 30;
    _timer = [NSTimer timerWithTimeInterval:1.0 / MAX(24, MIN(60, fps)) target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
    return self;
}
- (void)shutdown {
    [_timer invalidate]; _timer = nil;
    [self detach];
    for (WKWebView *v in [_tabs copy]) [self dropView:v];
    [_tabs removeAllObjects];
    [_park orderOut:nil]; _park = nil;
    for (NSValue *k in gHosts.allKeys) if (gHosts[k] == self) [gHosts removeObjectForKey:k];
    free(_buf); _buf = NULL;
}

static NSString *fullscreenScript(void) {
    return @"(function(){if(window.__bcFS)return;window.__bcFS=1;var cur=null,saved=null;"
     "function fire(el){try{el.dispatchEvent(new Event('fullscreenchange',{bubbles:true}));el.dispatchEvent(new Event('webkitfullscreenchange',{bubbles:true}));}catch(e){}"
     "try{window.dispatchEvent(new Event('resize'));}catch(e){}}"
     "function enter(){var el=this;if(cur&&cur!==el)exit();if(cur===el)return Promise.resolve();cur=el;saved=el.getAttribute('style');"
     "el.setAttribute('style',(saved||'')+';position:fixed!important;left:0!important;top:0!important;right:0!important;bottom:0!important;width:100vw!important;height:100vh!important;"
     "max-width:none!important;max-height:none!important;min-width:0!important;margin:0!important;transform:none!important;z-index:2147483647!important;background:#000!important');"
     "el.setAttribute('data-bc-fullscreen','1');document.documentElement.style.setProperty('overflow','hidden','important');"
     "setTimeout(function(){fire(el);},0);return Promise.resolve();}"
     "function exit(){if(!cur)return Promise.resolve();var el=cur;cur=null;if(saved===null)el.removeAttribute('style');else el.setAttribute('style',saved);"
     "el.removeAttribute('data-bc-fullscreen');document.documentElement.style.removeProperty('overflow');setTimeout(function(){fire(el);},0);return Promise.resolve();}"
     "var E=Element.prototype,D=Document.prototype;E.requestFullscreen=enter;E.webkitRequestFullscreen=enter;E.webkitRequestFullScreen=enter;"
     "D.exitFullscreen=exit;D.webkitExitFullscreen=exit;D.webkitCancelFullScreen=exit;"
     "function def(n,f){try{Object.defineProperty(D,n,{get:f,configurable:true});}catch(e){}}"
     "def('fullscreenElement',function(){return cur;});def('webkitFullscreenElement',function(){return cur;});def('webkitCurrentFullScreenElement',function(){return cur;});"
     "def('fullscreenEnabled',function(){return true;});def('webkitFullscreenEnabled',function(){return true;});"
     "def('fullscreen',function(){return !!cur;});def('webkitIsFullScreen',function(){return !!cur;});"
     "try{HTMLVideoElement.prototype.webkitEnterFullscreen=function(){enter.call(this);};HTMLVideoElement.prototype.webkitExitFullscreen=exit;"
     "Object.defineProperty(HTMLVideoElement.prototype,'webkitSupportsFullscreen',{get:function(){return true;},configurable:true});}catch(e){}"
     "document.addEventListener('keydown',function(e){if(e.key==='Escape'&&cur){exit();}},true);})();";
}
static WKWebViewConfiguration *baseConfig(void) {
    WKWebViewConfiguration *c = [WKWebViewConfiguration new];
    c.websiteDataStore = WKWebsiteDataStore.defaultDataStore;   // sesiones guardadas en disco
    c.applicationNameForUserAgent = @"Version/18.0 Safari/605.1.15";   // se presenta como Safari (Google lo acepta)
    c.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
    c.preferences.javaScriptCanOpenWindowsAutomatically = YES;
    // Sin pantalla completa del sistema: abría otro escritorio y sacaba la página de la imagen. En su lugar,
    // el «pantalla completa» de la página (YouTube, Vimeo…) llena el lienzo de la entrada (1920×1080).
    if ([c.preferences respondsToSelector:@selector(setElementFullscreenEnabled:)]) c.preferences.elementFullscreenEnabled = NO;
    [c.userContentController addUserScript:[[WKUserScript alloc] initWithSource:fullscreenScript() injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO]];
    return c;
}
- (WKWebView *)makeWebView:(WKWebViewConfiguration *)cfg {
    WKWebView *v = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, _w, _h) configuration:cfg ?: baseConfig()];
    v.navigationDelegate = self; v.UIDelegate = self; v.allowsBackForwardNavigationGestures = YES; v.allowsMagnification = NO;
    SEL occ = NSSelectorFromString(@"_setWindowOcclusionDetectionEnabled:");
    if ([v respondsToSelector:occ]) ((void (*)(id, SEL, BOOL))objc_msgSend)(v, occ, NO);   // que no se duerma fuera de la pantalla
    for (NSString *k in @[@"title", @"URL", @"canGoBack", @"canGoForward", @"loading"]) [v addObserver:self forKeyPath:k options:0 context:NULL];
    [self applyMute:v];
    return v;
}
- (void)dropView:(WKWebView *)v {
    for (NSString *k in @[@"title", @"URL", @"canGoBack", @"canGoForward", @"loading"]) [v removeObserver:self forKeyPath:k];
    [v stopLoading]; v.navigationDelegate = nil; v.UIDelegate = nil; [v removeFromSuperview];
}
- (void)addTab:(WKWebView *)v url:(NSString *)u {
    v.frame = NSMakeRect(0, 0, _w, _h); v.hidden = YES; [_park.contentView addSubview:v];
    [_tabs addObject:v];
    if (u.length) [self open:u in:v];
}
- (void)open:(NSString *)u in:(WKWebView *)v {
    u = [u stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSURL *url = nil;
    if ([u containsString:@"://"] || [u hasPrefix:@"about:"]) url = [NSURL URLWithString:u];
    else if ([u containsString:@"."] && ![u containsString:@" "]) url = [NSURL URLWithString:[@"https://" stringByAppendingString:u]];
    if (!url) {   // no parece una dirección: buscar en Google
        NSURLComponents *q = [NSURLComponents componentsWithString:@"https://www.google.com/search"];
        q.queryItems = @[[NSURLQueryItem queryItemWithName:@"q" value:u]]; url = q.URL;
    }
    if (url.isFileURL) [v loadFileURL:url allowingReadAccessToURL:url.URLByDeletingLastPathComponent];
    else [v loadRequest:[NSURLRequest requestWithURL:url]];
}
- (void)showActive {
    WKWebView *cur = self.current;
    for (WKWebView *v in _tabs) if ((!_stage || v != cur) && v.superview != _park.contentView) { [v removeFromSuperview]; v.frame = NSMakeRect(0, 0, _w, _h); v.pageZoom = 1; [_park.contentView addSubview:v]; }
    for (WKWebView *v in _tabs) v.hidden = v != cur;
    if (_stage) [_stage place];
    [self changed:YES];
}
- (void)changed:(BOOL)save {
    if (save) [self save];
    if (self.onChange) self.onChange();
}
- (void)save {
    NSMutableArray *urls = [NSMutableArray array];
    for (WKWebView *v in _tabs) { NSString *u = v.URL.absoluteString; if (u.length && ![u hasPrefix:@"about:"]) [urls addObject:u]; }
    if (!urls.count || !_source) return;
    NSString *cur = self.current.URL.absoluteString ?: urls.firstObject; _lastURL = cur;
    NSString *joined = [urls componentsJoinedByString:@"\n"];
    obs_data_t *s = obs_source_get_settings(_source);
    obs_data_set_string(s, "url", cur.UTF8String); obs_data_set_string(s, "mesaTabs", joined.UTF8String); obs_data_set_int(s, "mesaTab", _active);
    obs_data_release(s);
    [MREngine.shared rememberSettings:@{@"url": cur, @"mesaTabs": joined, @"mesaTab": @(_active)} forSource:_source];
}
- (void)settingsURL:(NSString *)url width:(uint32_t)w height:(uint32_t)h {
    if (w != _w || h != _h) {
        _w = w; _h = h; [_park setContentSize:NSMakeSize(w, h)];
        for (WKWebView *v in _tabs) if (v.superview == _park.contentView) v.frame = NSMakeRect(0, 0, w, h);
        if (_stage) [_stage place];
    }
    if (url.length && ![url isEqual:_lastURL] && ![url isEqual:self.current.URL.absoluteString]) { _lastURL = url; [self load:url]; }
}
- (void)observeValueForKeyPath:(NSString *)k ofObject:(id)o change:(NSDictionary *)c context:(void *)ctx {
    [self changed:[k isEqual:@"URL"]];
}

#pragma mark Acciones
- (void)load:(NSString *)url { WKWebView *v = self.current; if (v) [self open:url in:v]; }
- (void)newTab:(NSString *)url {
    [self addTab:[self makeWebView:nil] url:url.length ? url : @"https://www.google.com"];
    _active = (NSInteger)_tabs.count - 1; [self showActive];
}
- (void)selectTab:(NSInteger)i { if (i < 0 || i >= (NSInteger)_tabs.count) return; _active = i; [self showActive]; }
- (void)closeTab:(NSInteger)i {
    if (i < 0 || i >= (NSInteger)_tabs.count) return;
    if (_tabs.count == 1) { [self load:@"https://www.google.com"]; return; }
    WKWebView *v = _tabs[(NSUInteger)i]; [self dropView:v]; [_tabs removeObjectAtIndex:(NSUInteger)i];
    if (_active >= (NSInteger)_tabs.count || _active > i) _active = MAX(0, _active - 1);
    [self showActive];
}
- (void)goBack { [self.current goBack]; }
- (void)goForward { [self.current goForward]; }
- (void)reload { [self.current reload]; }
- (void)setMuted:(BOOL)m { _muted = m; for (WKWebView *v in _tabs) [self applyMute:v]; }
- (void)applyMute:(WKWebView *)v {
    SEL s = NSSelectorFromString(@"_setPageMuted:");
    if ([v respondsToSelector:s]) ((void (*)(id, SEL, NSUInteger))objc_msgSend)(v, s, _muted ? 1 : 0);
}

#pragma mark Ventana grande
- (void)attachTo:(NSView *)view { [self attachTo:view visible:NSMakeRect(0, 0, 1, 1) full:NSMakeRect(0, 0, 1, 1)]; }
- (void)attachTo:(NSView *)view visible:(NSRect)visible full:(NSRect)full {
    [self detach];
    _stage = [[BCWebStage alloc] initWithFrame:view.bounds]; _stage.host = self; _stage.visible = visible; _stage.full = full;
    if (!NSEqualRects(visible, NSMakeRect(0, 0, 1, 1))) _stage.layer.backgroundColor = NSColor.clearColor.CGColor; _stage.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [view addSubview:_stage]; [_stage place];
    [view.window makeFirstResponder:self.current];
}
- (void)detach {
    if (!_stage) return;
    BCWebStage *st = _stage; _stage = nil;
    [self showActive];   // devuelve las pestañas a la ventana aparcada a su tamaño real
    [st removeFromSuperview];
}
- (uint32_t)w { return _w; } - (uint32_t)h { return _h; }

#pragma mark Imagen
- (void)tick {
    WKWebView *v = self.current;
    if (!v || _pending) return;
    pthread_mutex_lock(&gHostLock); BOOL alive = _data != NULL; pthread_mutex_unlock(&gHostLock);
    if (!alive || !(_stage || obs_source_showing(_source) || obs_source_active(_source))) return;
    CGFloat scale = v.window.backingScaleFactor ?: 2;
    WKSnapshotConfiguration *c = [WKSnapshotConfiguration new];
    c.afterScreenUpdates = NO; c.snapshotWidth = @(_w / scale);
    _pending = YES;
    __weak BCWebHost *weak = self; CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    [v takeSnapshotWithConfiguration:c completionHandler:^(NSImage *img, NSError *err) {
        BCWebHost *s = weak; if (!s) return;
        s->_pending = NO;
        if (img) [s upload:img];
        static int n; static double sum; sum += CFAbsoluteTimeGetCurrent() - t0;
        if (getenv("BC_DEBUG_WEB_LOG") && ++n % 60 == 0) { NSLog(@"[safari] captura media %.1f ms", sum / 60 * 1000); sum = 0; }
    }];
}
- (void)upload:(NSImage *)img {
    uint32_t W = _w, H = _h; size_t need = (size_t)W * H * 4;
    CGImageRef cg = [img CGImageForProposedRect:NULL context:nil hints:nil]; if (!cg) return;
    if (_cap < need) { free(_buf); _buf = malloc(need); _cap = need; }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(_buf, W, H, 8, W * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs); if (!ctx) return;
    CGContextSetRGBFillColor(ctx, 1, 1, 1, 1); CGContextFillRect(ctx, CGRectMake(0, 0, W, H));
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, W, H), cg);
    CGContextRelease(ctx);
    pthread_mutex_lock(&gHostLock);
    BCWebSrc *d = _data;
    if (d) {
        pthread_mutex_lock(&d->lock);
        if (d->tw != W || d->th != H || !d->pixels) { bfree(d->pixels); d->pixels = bmalloc(need); d->tw = W; d->th = H; }
        memcpy(d->pixels, _buf, need); d->dirty = true;
        pthread_mutex_unlock(&d->lock);
    }
    pthread_mutex_unlock(&gHostLock);
}

#pragma mark WKNavigationDelegate / WKUIDelegate
- (void)webView:(WKWebView *)v decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))h {
    // ⌘clic o botón central: en una pestaña nueva
    if (a.targetFrame.isMainFrame && a.navigationType == WKNavigationTypeLinkActivated && ((a.modifierFlags & NSEventModifierFlagCommand) || a.buttonNumber == 2)) {
        [self newTab:a.request.URL.absoluteString]; h(WKNavigationActionPolicyCancel); return;
    }
    h(a.shouldPerformDownload ? WKNavigationActionPolicyDownload : WKNavigationActionPolicyAllow);
}
- (void)webView:(WKWebView *)v decidePolicyForNavigationResponse:(WKNavigationResponse *)r decisionHandler:(void (^)(WKNavigationResponsePolicy))h {
    h(r.canShowMIMEType ? WKNavigationResponsePolicyAllow : WKNavigationResponsePolicyDownload);
}
- (void)webView:(WKWebView *)v navigationAction:(WKNavigationAction *)a didBecomeDownload:(WKDownload *)d { d.delegate = self; }
- (void)webView:(WKWebView *)v navigationResponse:(WKNavigationResponse *)r didBecomeDownload:(WKDownload *)d { d.delegate = self; }
- (void)download:(WKDownload *)d decideDestinationUsingResponse:(NSURLResponse *)r suggestedFilename:(NSString *)name completionHandler:(void (^)(NSURL *))h {
    NSURL *dir = [NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *base = name.stringByDeletingPathExtension, *ext = name.pathExtension; NSURL *u = [dir URLByAppendingPathComponent:name];
    for (int k = 2; [NSFileManager.defaultManager fileExistsAtPath:u.path]; k++)
        u = [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d%@%@", base, k, ext.length ? @"." : @"", ext]];
    h(u);
}
- (void)webView:(WKWebView *)v didFinishNavigation:(WKNavigation *)n { [self changed:YES]; }
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)v { [v reload]; }
- (WKWebView *)webView:(WKWebView *)v createWebViewWithConfiguration:(WKWebViewConfiguration *)cfg forNavigationAction:(WKNavigationAction *)a windowFeatures:(WKWindowFeatures *)f {
    // Ventanas emergentes y enlaces target=_blank: pestaña nueva (necesaria para inicios de sesión con ventana).
    WKWebView *n = [self makeWebView:cfg];
    [self addTab:n url:nil];
    _active = (NSInteger)_tabs.count - 1; [self showActive];
    return n;
}
- (void)webViewDidClose:(WKWebView *)v { NSUInteger i = [_tabs indexOfObject:v]; if (i != NSNotFound) [self closeTab:(NSInteger)i]; }
- (NSWindow *)dialogWindow { return _stage.window; }
- (void)webView:(WKWebView *)v runJavaScriptAlertPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(void))h {
    NSAlert *a = [NSAlert new]; a.messageText = v.title ?: BCTr(@"Página web"); a.informativeText = m; [a runModal]; h();
}
- (void)webView:(WKWebView *)v runJavaScriptConfirmPanelWithMessage:(NSString *)m initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(BOOL))h {
    NSAlert *a = [NSAlert new]; a.messageText = v.title ?: BCTr(@"Página web"); a.informativeText = m; [a addButtonWithTitle:BCTr(@"Aceptar")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    h([a runModal] == NSAlertFirstButtonReturn);
}
- (void)webView:(WKWebView *)v runJavaScriptTextInputPanelWithPrompt:(NSString *)p defaultText:(NSString *)t initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(NSString *))h {
    NSAlert *a = [NSAlert new]; a.messageText = p; NSTextField *tf = [NSTextField textFieldWithString:t ?: @""]; tf.frame = NSMakeRect(0, 0, 280, 24); a.accessoryView = tf;
    [a addButtonWithTitle:BCTr(@"Aceptar")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    h([a runModal] == NSAlertFirstButtonReturn ? tf.stringValue : nil);
}
- (void)webView:(WKWebView *)v runOpenPanelWithParameters:(WKOpenPanelParameters *)p initiatedByFrame:(WKFrameInfo *)f completionHandler:(void (^)(NSArray<NSURL *> *))h {
    NSOpenPanel *o = [NSOpenPanel openPanel]; o.allowsMultipleSelection = p.allowsMultipleSelection; o.canChooseDirectories = p.allowsDirectories;
    h([o runModal] == NSModalResponseOK ? o.URLs : nil);
}
@end

#pragma mark - Escenario en la ventana grande

@interface BCFlipView : NSView
@end
@implementation BCFlipView
- (BOOL)isFlipped { return YES; }
@end

@implementation BCWebStage
- (instancetype)initWithFrame:(NSRect)r {
    if ((self = [super initWithFrame:r])) {
        self.wantsLayer = YES; self.layer.backgroundColor = NSColor.blackColor.CGColor;
        _clip = [[BCFlipView alloc] initWithFrame:NSZeroRect]; _clip.wantsLayer = YES; _clip.layer.masksToBounds = YES; [self addSubview:_clip];
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
// Fuera de la página, el ratón sigue a lo que hay debajo (la pizarra o el vídeo de la composición).
- (NSView *)hitTest:(NSPoint)p { NSView *h = [super hitTest:p]; return h == self || h == _clip ? nil : h; }
- (void)place {
    BCWebHost *h = self.host; WKWebView *v = h.current; if (!v) return;
    uint32_t W = [h w];
    NSRect b = self.bounds; CGFloat s = MIN(b.size.width / 16, b.size.height / 9); if (s <= 0) return;
    NSRect c = NSMakeRect((b.size.width - 16 * s) / 2, (b.size.height - 9 * s) / 2, 16 * s, 9 * s);   // lienzo 16:9 (como el vídeo)
    NSRect (^map)(NSRect) = ^NSRect(NSRect u) { return NSMakeRect(c.origin.x + u.origin.x * c.size.width, c.origin.y + u.origin.y * c.size.height, u.size.width * c.size.width, u.size.height * c.size.height); };
    NSRect vis = NSIntegralRect(map(self.visible)), full = map(self.full);
    _clip.frame = vis;
    if (v.superview != _clip) { [v removeFromSuperview]; [_clip addSubview:v]; }
    v.hidden = NO; v.frame = NSMakeRect(round(full.origin.x - vis.origin.x), round(full.origin.y - vis.origin.y), round(full.size.width), round(full.size.height));
    v.pageZoom = full.size.width / W;   // la página sigue maquetada a W píxeles CSS: lo mismo que sale en la imagen
}
- (void)resizeSubviewsWithOldSize:(NSSize)old { [super resizeSubviewsWithOldSize:old]; [self place]; }
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    NSEventModifierFlags m = e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    if (m == NSEventModifierFlagCommand && self.host) {
        NSString *k = e.charactersIgnoringModifiers;
        if ([k isEqual:@"["]) { [self.host goBack]; return YES; }
        if ([k isEqual:@"]"]) { [self.host goForward]; return YES; }
        if ([k isEqual:@"r"]) { [self.host reload]; return YES; }
        if ([k isEqual:@"t"]) { [self.host newTab:nil]; return YES; }
    }
    return [super performKeyEquivalent:e];
}
@end

#import "BCLanguage.h"
#import "RemotePanel.h"
#import "WebRemote.h"
#import "Engine.h"
#import "Theme.h"
#import <CoreImage/CoreImage.h>

@implementation BCRemotePanel {
    NSWindow *_window; NSButton *_on, *_rec; NSPopUpButton *_net; NSTextField *_status;
    NSImageView *_qr[2]; NSButton *_copy[2]; NSTextField *_off[2], *_code[2]; NSButton *_renew;
}
+ (instancetype)shared { static BCRemotePanel *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [BCRemotePanel new]; }); return s; }

static NSImage *qrImage(NSString *text) {
    CIFilter *f = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [f setValue:[text dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"]; [f setValue:@"M" forKey:@"inputCorrectionLevel"];
    CIImage *code = f.outputImage; if (!code) return nil;
    CGRect quiet = CGRectInset(code.extent, -3, -3);   // margen blanco: sin él, algunas cámaras no lo leen
    CIImage *img = [[code imageByCompositingOverImage:[[CIImage imageWithColor:CIColor.whiteColor] imageByCroppingToRect:quiet]] imageByApplyingTransform:CGAffineTransformMakeScale(12, 12)];
    NSCIImageRep *rep = [NSCIImageRep imageRepWithCIImage:img]; NSImage *out = [[NSImage alloc] initWithSize:rep.size]; [out addRepresentation:rep]; return out;
}
- (NSTextField *)label:(NSString *)t frame:(NSRect)r size:(CGFloat)size dim:(BOOL)dim in:(NSView *)v {
    NSTextField *l = [NSTextField wrappingLabelWithString:t]; l.selectable = NO; l.frame = r; l.font = [NSFont systemFontOfSize:size]; l.textColor = dim ? BCThemeDim() : BCThemeText(); [v addSubview:l]; return l;
}
- (void)build {
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 640) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
    _window.title = BCTr(@"Tablet, móvil u otro ordenador"); _window.releasedWhenClosed = NO; _window.delegate = self; _window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; [_window center];
    NSView *v = _window.contentView;
    [self label:BCTr(@"Lee el guion, mira el Program y maneja la mesa desde cualquier dispositivo con navegador. Enciéndelo y escanea un código: no hay que instalar nada.") frame:NSMakeRect(20, 586, 600, 38) size:13 dim:NO in:v];
    _on = [NSButton checkboxWithTitle:BCTr(@"Activar en mi red") target:self action:@selector(changed:)]; _on.frame = NSMakeRect(20, 550, 160, 24); [v addSubview:_on];
    _net = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(186, 548, 434, 28)]; _net.target = self; _net.action = @selector(changed:); [v addSubview:_net];
    _rec = [NSButton checkboxWithTitle:BCTr(@"El enlace con mando puede iniciar y parar REC y MultiCorder") target:self action:@selector(changed:)]; _rec.frame = NSMakeRect(20, 518, 600, 24); [v addSubview:_rec];
    _status = [self label:@"" frame:NSMakeRect(20, 490, 600, 20) size:12 dim:YES in:v];
    NSArray *titles = @[BCTr(@"Solo ver"), BCTr(@"Con mando")], *texts = @[BCTr(@"Guion y Program. No puede cambiar nada."), BCTr(@"Guion, Program y mando de la mesa.")];
    for (int i = 0; i < 2; i++) {
        NSView *card = [[NSView alloc] initWithFrame:NSMakeRect(20 + i * 306, 78, 294, 400)]; BCThemeStyleCard(card); [v addSubview:card];
        [self label:titles[i] frame:NSMakeRect(16, 368, 262, 22) size:16 dim:NO in:card].font = [NSFont boldSystemFontOfSize:16];
        [self label:texts[i] frame:NSMakeRect(16, 346, 262, 18) size:12 dim:YES in:card];
        _off[i] = [self label:BCTr(@"Actívalo para ver el código") frame:NSMakeRect(37, 210, 220, 20) size:13 dim:YES in:card]; _off[i].alignment = NSTextAlignmentCenter;
        _qr[i] = [[NSImageView alloc] initWithFrame:NSMakeRect(37, 112, 220, 220)]; _qr[i].imageScaling = NSImageScaleProportionallyUpOrDown; _qr[i].wantsLayer = YES; _qr[i].layer.backgroundColor = NSColor.whiteColor.CGColor; _qr[i].layer.cornerRadius = 8;
        _qr[i].accessibilityLabel = [BCTr(@"Código QR: ") stringByAppendingString:titles[i]]; [card addSubview:_qr[i]];
        _code[i] = [self label:@"" frame:NSMakeRect(16, 56, 262, 46) size:13 dim:NO in:card]; _code[i].alignment = NSTextAlignmentCenter; _code[i].selectable = YES;
        _copy[i] = [NSButton buttonWithTitle:BCTr(@"Copiar enlace") target:self action:@selector(copyLink:)]; _copy[i].tag = i; _copy[i].frame = NSMakeRect(82, 16, 130, 32); [card addSubview:_copy[i]];
    }
    _renew = [NSButton buttonWithTitle:BCTr(@"Anular estos enlaces y crear otros") target:self action:@selector(renew:)]; _renew.frame = NSMakeRect(14, 42, 290, 32); [v addSubview:_renew];
    [self label:BCTr(@"Los dos dispositivos deben estar en la misma red, y que sea de confianza. Los enlaces cambian cada vez que abres la mesa; las 6 cifras solo valen con esta ventana abierta.") frame:NSMakeRect(20, 8, 600, 30) size:11 dim:YES in:v];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:@"BCWebRemoteChanged" object:nil];
}
- (void)show {
    if (!_window) [self build];
    if (!BCWebRemote.shared.addressIsCurrent) [BCWebRemote.shared restart];   // el Mac ha cambiado de wifi
    BCWebRemote.shared.pairing = YES;
    [self loadNetworks]; [self refresh]; [_window makeKeyAndOrderFront:nil];
}
- (void)windowWillClose:(NSNotification *)n { BCWebRemote.shared.pairing = NO; }   // al cerrar, los códigos de 6 cifras dejan de valer
- (void)loadNetworks {
    NSDictionary *s = MREngine.generalSettings; NSString *want = s[@"webInterface"];
    NSArray *all = BCWebRemote.interfaces; NSMutableArray *list = [NSMutableArray array];
    for (NSDictionary *d in all) if (![d[@"id"] isEqual:@"lo0"]) [list addObject:d];
    [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {   // primero la red normal, al final las direcciones automáticas sin router
        BOOL x = [a[@"address"] hasPrefix:@"169.254."], y = [b[@"address"] hasPrefix:@"169.254."];
        return x != y ? (x ? NSOrderedDescending : NSOrderedAscending) : [a[@"id"] compare:b[@"id"] options:NSNumericSearch];
    }];
    BOOL on = [s[@"webEnabled"] boolValue];
    if (!list.count || (on && [want isEqual:@"lo0"])) [list addObject:all.firstObject];
    [_net removeAllItems];
    for (NSDictionary *d in list) { NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:d[@"name"] action:nil keyEquivalent:@""]; it.representedObject = d[@"id"]; [_net.menu addItem:it]; if ([d[@"id"] isEqual:want]) [_net selectItem:it]; }
    _on.state = on; _rec.state = [s[@"webRecording"] boolValue];
}
- (void)refresh {
    if (!_window) return;
    BCWebRemote *r = BCWebRemote.shared; NSString *links[2] = {r.viewInvitation, r.invitation};
    for (int i = 0; i < 2; i++) {
        _qr[i].image = links[i] ? qrImage(links[i]) : nil; _qr[i].hidden = !links[i]; _off[i].hidden = links[i] != nil; _copy[i].enabled = links[i] != nil;
    }
    NSString *codes[2] = {r.viewCode, r.controlCode}, *host = [r.address stringByReplacingOccurrencesOfString:@"http://" withString:@""];
    for (int i = 0; i < 2; i++) _code[i].stringValue = codes[i] ? [NSString stringWithFormat:BCTr(@"Sin QR: abre %@\ny escribe %@ %@"), host, [codes[i] substringToIndex:3], [codes[i] substringFromIndex:3]] : @"";
    _renew.enabled = r.invitation != nil;
    _status.stringValue = r.invitation ? [NSString stringWithFormat:BCTr(@"Encendido en %@"), r.address] : r.status;
}
- (void)changed:(id)sender {
    NSMutableDictionary *g = [MREngine.generalSettings mutableCopy];
    g[@"webEnabled"] = @(_on.state == NSControlStateValueOn); g[@"webRecording"] = @(_rec.state == NSControlStateValueOn);
    if (_net.selectedItem) g[@"webInterface"] = _net.selectedItem.representedObject;
    if (![MREngine saveGeneralSettings:g]) { [self loadNetworks]; _status.stringValue = BCTr(@"No se pudo guardar el ajuste."); return; }
    [BCWebRemote.shared configure:MREngine.generalSettings]; [self refresh];
}
- (void)copyLink:(NSButton *)b {
    NSString *l = b.tag ? BCWebRemote.shared.invitation : BCWebRemote.shared.viewInvitation; if (!l) return;
    [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:l forType:NSPasteboardTypeString];
    _status.stringValue = b.tag ? BCTr(@"Copiado el enlace con mando.") : BCTr(@"Copiado el enlace solo para ver.");
}
- (void)renew:(id)s { [BCWebRemote.shared rotateKey]; [self refresh]; _status.stringValue = BCTr(@"Enlaces nuevos. Los dispositivos conectados tienen que escanear otra vez."); }
@end

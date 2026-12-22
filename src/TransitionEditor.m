#import "BCLanguage.h"
#import "TransitionEditor.h"
#import "Engine.h"
#import "BrandKit.h"
#import <AVFoundation/AVFoundation.h>

@implementation MRTransitionEditor {
    NSString *_slot;
    NSMutableDictionary *_options;
    NSPopUpButton *_effect;
    NSTextField *_duration, *_cut, *_file, *_message;
    NSPopUpButton *_choose;
    NSArray<NSView *> *_clipControls;
}

- (instancetype)initWithSlot:(NSString *)slot
{
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _slot = [slot copy];
        _options = [[[MREngine shared] optionsForSlot:slot] mutableCopy];
    }
    return self;
}

- (NSTextField *)label:(NSString *)text frame:(NSRect)frame
{
    NSTextField *label = [NSTextField labelWithString:text];
    label.frame = frame;
    [self.view addSubview:label];
    return label;
}

- (NSTextField *)number:(NSNumber *)value atY:(CGFloat)y
{
    NSTextField *f = [NSTextField textFieldWithString:value.stringValue];
    f.frame = NSMakeRect(124,y,105,24);
    [self.view addSubview:f];
    [self label:@"ms" frame:NSMakeRect(238,y+2,40,20)];
    return f;
}

- (void)loadView
{
    self.view = [[NSView alloc] initWithFrame:NSMakeRect(0,0,350,264)];
    NSTextField *title = [self label:_slot frame:NSMakeRect(16,226,318,24)];
    title.font = [NSFont boldSystemFontOfSize:17];
    [self label:BCTr(@"Efecto") frame:NSMakeRect(16,192,100,21)];
    _effect = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(122,190,211,27) pullsDown:NO];
    [_effect addItemsWithTitles:[MREngine effectsForSlot:_slot]];
    [_effect selectItemWithTitle:_options[@"effect"]];
    _effect.target = self; _effect.action = @selector(effectChanged);
    [self.view addSubview:_effect];
    [self label:BCTr(@"Duración") frame:NSMakeRect(16,156,100,21)];
    _duration = [self number:_options[@"duration"] atY:154];

    NSUInteger start = self.view.subviews.count;
    [self label:BCTr(@"Vídeo") frame:NSMakeRect(16,117,95,21)];
    _file = [self label:@"" frame:NSMakeRect(122,117,145,21)];
    _file.lineBreakMode = NSLineBreakByTruncatingMiddle; _file.hidden = YES;
    _choose = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(120,113,216,28) pullsDown:NO];
    _choose.target = self; _choose.action = @selector(stingerPicked:); _choose.autoenablesItems = NO;
    [self.view addSubview:_choose];
    [self label:BCTr(@"Punto de corte") frame:NSMakeRect(16,79,106,21)];
    _cut = [self number:_options[@"cut"] atY:77];
    _clipControls = [self.view.subviews subarrayWithRange:NSMakeRange(start,self.view.subviews.count-start)];
    _message = [self label:@"" frame:NSMakeRect(16,44,320,29)];
    _message.font = [NSFont systemFontOfSize:11];
    _message.textColor = NSColor.secondaryLabelColor;
    _message.maximumNumberOfLines = 2;
    _message.lineBreakMode = NSLineBreakByWordWrapping;
    NSButton *key=[NSButton buttonWithTitle:BCTr(@"Asignar tecla…") target:self action:@selector(mapShortcut)];
    key.frame=NSMakeRect(11,8,131,30);[self.view addSubview:key];
    NSButton *cancel = [NSButton buttonWithTitle:BCTr(@"Cancelar") target:self action:@selector(cancel)];
    cancel.frame = NSMakeRect(146,8,90,30);
    [self.view addSubview:cancel];
    NSButton *save = [NSButton buttonWithTitle:BCTr(@"Guardar") target:self action:@selector(save)];
    save.frame = NSMakeRect(240,8,94,30);
    [self.view addSubview:save];
    [self effectChanged];
}

- (void)mapShortcut { if(self.mapKey) self.mapKey(); }

- (void)effectChanged
{
    NSString *effect = _effect.titleOfSelectedItem;
    BOOL stinger = [effect isEqual:@"Stinger"];
    for (NSView *v in _clipControls) v.hidden = !stinger;
    _file.hidden = YES;
    [self rebuildStingerMenu];
    _duration.enabled = ![effect isEqual:@"Cut"];
    _message.stringValue = [effect isEqual:@"Cut"] ? BCTr(@"El corte es instantáneo.") :
        ([effect isEqual:@"Merge"] ? BCTr(@"Las capas compartidas cambian de posición y tamaño.") :
        (stinger ? BCTr(@"El corte cambia la entrada que hay debajo del vídeo.") : @""));
    _file.stringValue = [[MREngine shared] stingerPath:_options].lastPathComponent;
    if (stinger && ![_options[@"effect"] isEqual:@"Stinger"]) {
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:[[MREngine shared] stingerPath:_options]] options:nil];
        double seconds = CMTimeGetSeconds(asset.duration);
        if (isfinite(seconds) && seconds > 0) {
            _duration.integerValue = MIN(120000, llround(seconds * 1000));
            _cut.integerValue = _duration.integerValue / 2;
        }
    }
}

// Vídeos disponibles: los incluidos, los de cada kit de marca y uno propio.
- (void)rebuildStingerMenu
{
    [_choose removeAllItems];
    NSString *current = [[MREngine shared] stingerPath:_options];
    NSMenuItem *selected = nil;
    for (NSString *b in @[@"Barrido azul", @"Bandas cobre"]) {
        NSMenuItem *it = [_choose.menu addItemWithTitle:BCTr(b) action:nil keyEquivalent:@""];
        it.representedObject = @{@"builtin":b};
        if (!_options[@"file"] && [[MREngine shared] stingerPath:@{@"builtin":b}].length && [current isEqual:[[MREngine shared] stingerPath:@{@"builtin":b}]]) selected = it;
    }
    NSArray *brand = [BCBrandKit allBrandStingers];
    if (brand.count) {
        [_choose.menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *h = [_choose.menu addItemWithTitle:BCTr(@"De tu marca") action:nil keyEquivalent:@""]; h.enabled = NO;
        for (NSDictionary *st in brand) {
            NSMenuItem *it = [_choose.menu addItemWithTitle:[NSString stringWithFormat:@"%@ · %@", st[@"kit"], st[@"name"]] action:nil keyEquivalent:@""];
            it.representedObject = st; it.indentationLevel = 1;
            if ([_options[@"file"] isEqual:st[@"path"]]) selected = it;
        }
    }
    if (_options[@"file"] && !selected) {
        [_choose.menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *it = [_choose.menu addItemWithTitle:[_options[@"file"] lastPathComponent] action:nil keyEquivalent:@""];
        it.representedObject = @{@"file":_options[@"file"]}; selected = it;
    }
    [_choose.menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *other = [_choose.menu addItemWithTitle:BCTr(@"Otro vídeo…") action:nil keyEquivalent:@""]; other.representedObject = @{@"choose":@YES};
    if (!brand.count) {
        NSMenuItem *tip = [_choose.menu addItemWithTitle:BCTr(@"Crea los de tu marca en Kit de marca…") action:nil keyEquivalent:@""]; tip.enabled = NO;
    }
    if (selected) [_choose selectItem:selected];
}
- (void)useStingerFile:(NSString *)path cut:(NSNumber *)cut
{
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
    double seconds = CMTimeGetSeconds(asset.duration);
    if (!isfinite(seconds) || seconds <= 0) { _message.stringValue = BCTr(@"No se pudo leer ese vídeo."); return; }
    _duration.integerValue = MIN(120000, llround(seconds * 1000));
    _cut.integerValue = cut ? MIN(cut.integerValue, _duration.integerValue - 1) : _duration.integerValue / 2;
}
- (void)stingerPicked:(NSPopUpButton *)p
{
    NSDictionary *o = p.selectedItem.representedObject;
    if ([o[@"choose"] boolValue]) { [self chooseFile]; [self rebuildStingerMenu]; return; }
    if (o[@"builtin"]) {
        [_options removeObjectForKey:@"file"]; _options[@"builtin"] = o[@"builtin"];
        [self useStingerFile:[[MREngine shared] stingerPath:_options] cut:nil];
        _message.stringValue = BCTr(@"Stinger incluido en Boig Caster.");
    } else if (o[@"path"] || o[@"file"]) {
        _options[@"file"] = o[@"path"] ?: o[@"file"];
        [self useStingerFile:_options[@"file"] cut:o[@"cut"]];
        _message.stringValue = o[@"cut"] ? BCTr(@"Stinger de tu marca: el corte va justo cuando el logotipo tapa la pantalla.") : @"";
    }
}

- (void)chooseFile
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowedFileTypes = @[@"mov",@"mp4",@"m4v",@"mkv",@"webm",@"avi"];
    if ([panel runModal] != NSModalResponseOK) return;
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:panel.URL options:nil];
    double seconds = CMTimeGetSeconds(asset.duration);
    if (!isfinite(seconds) || seconds <= 0 || ![asset tracksWithMediaType:AVMediaTypeVideo].count) {
        _message.stringValue = BCTr(@"Elige un vídeo local con duración reconocida.");
        return;
    }
    _options[@"file"] = panel.URL.path;
    _file.stringValue = panel.URL.lastPathComponent;
    _duration.integerValue = MIN(120000,llround(seconds * 1000));
    _cut.integerValue = _duration.integerValue / 2;
    _message.stringValue = BCTr(@"Puedes acortar la animación ajustando su duración.");
}

static BOOL readMilliseconds(NSTextField *field, NSInteger *value)
{
    NSScanner *scanner = [NSScanner scannerWithString:field.stringValue];
    return [scanner scanInteger:value] && scanner.isAtEnd;
}

- (void)save
{
    NSString *effect = _effect.titleOfSelectedItem;
    NSInteger ms = 1, cut = 0;
    if (![effect isEqual:@"Cut"] && (!readMilliseconds(_duration,&ms) || ms < 1 || ms > 120000)) {
        _message.stringValue = BCTr(@"Indica una duración de 1 a 120.000 ms.");
        return;
    }
    if ([effect isEqual:@"Stinger"]) {
        NSString *path = [[MREngine shared] stingerPath:_options];
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
        double available = CMTimeGetSeconds(asset.duration);
        if (!isfinite(available) || ms > llround(available * 1000) || !readMilliseconds(_cut,&cut) || cut < 0 || cut >= ms) {
            _message.stringValue = BCTr(@"La duración debe caber en el vídeo y el corte debe ser anterior al final.");
            return;
        }
        _options[@"cut"] = @(cut);
    }
    _options[@"effect"] = effect;
    _options[@"duration"] = @(ms);
    [[MREngine shared] setOptions:_options forSlot:_slot];
    [self cancel];
}
- (void)cancel { if (self.closeEditor) self.closeEditor(); }
@end

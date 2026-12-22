#import "BCLanguage.h"
#import "DJMap.h"
#import "Engine.h"
#import "Shortcuts.h"
#import "ControlSurface.h"
#import "LitKey.h"
#import <CoreMIDI/CoreMIDI.h>

#pragma mark - MIDI de DJ Caster

@implementation BCDJMidi {
    MIDIClientRef _client; MIDIEndpointRef _dest, _connected; MIDIPortRef _input;
    BOOL _on; SInt32 _uid; int _channel; NSString *_status;
}
- (NSString *)status { return _status ?: BCTr(@"Desactivado"); }
- (void)close { if (_client) MIDIClientDispose(_client); _client = 0; _dest = 0; _input = 0; _connected = 0; }
- (void)dealloc { [self close]; }
- (void)connectSource {
    if (!_input) return;
    if (_connected) MIDIPortDisconnectSource(_input, _connected); _connected = 0;
    _status = BCTr(@"Puerto virtual «DJ Caster · Control» activo");
    if (!_uid) return;
    MIDIObjectRef src = 0; MIDIObjectType type;
    if (MIDIObjectFindByUniqueID(_uid, &src, &type) == noErr && type == kMIDIObjectType_Source && MIDIPortConnectSource(_input, src, NULL) == noErr) {
        _connected = src; _status = BCTr(@"Mando conectado · puerto virtual activo");
    } else _status = BCTr(@"Mando desconectado · puerto virtual activo");
}
- (void)receive:(UInt8)status a:(UInt8)a b:(UInt8)b {
    if ((status & 15) + 1 != _channel) return;
    UInt8 kind = status & 0xf0;
    if (kind == 0x90 && self.note) self.note(a, b > 0);
    else if (kind == 0x80 && self.note) self.note(a, NO);
    else if (kind == 0xb0 && self.cc) self.cc(a, b);
}
- (void)configureEnabled:(BOOL)on device:(SInt32)uid channel:(int)channel {
    BOOL devChanged = uid != _uid; _on = on; _uid = uid; _channel = MAX(1, MIN(16, channel));
    if (!on) { [self close]; _status = BCTr(@"Desactivado"); return; }
    if (_client) { if (devChanged) [self connectSource]; return; }
    __weak BCDJMidi *ws = self;
    MIDIReadBlock read = ^(const MIDIPacketList *list, void *src) {
        const MIDIPacket *p = &list->packet[0];
        for (UInt32 i = 0; i < list->numPackets; i++, p = MIDIPacketNext(p)) {
            UInt8 status = 0, bytes[2] = {0}; int used = 0;
            for (UInt16 j = 0; j < p->length; j++) {
                UInt8 b = p->data[j]; if (b >= 0xf8) continue;
                if (b & 0x80) { status = b < 0xf0 ? b : 0; used = 0; continue; }
                if (!status) continue;
                bytes[used++] = b; int length = ((status & 0xe0) == 0xc0) ? 1 : 2;
                if (used < length) continue; used = 0;
                UInt8 st = status, x = bytes[0], y = bytes[1];
                dispatch_async(dispatch_get_main_queue(), ^{ [ws receive:st a:x b:y]; });
            }
        }
    };
    OSStatus err = MIDIClientCreateWithBlock(CFSTR("DJ Caster"), &_client, ^(const MIDINotification *n) {
        if (n->messageID == kMIDIMsgSetupChanged) dispatch_async(dispatch_get_main_queue(), ^{ [ws connectSource]; });
    });
    if (!err) err = MIDIDestinationCreateWithBlock(_client, CFSTR("DJ Caster · Control"), &_dest, read);
    if (!err) err = MIDIInputPortCreateWithBlock(_client, CFSTR("Mando DJ"), &_input, read);
    if (err) { [self close]; _status = [NSString stringWithFormat:BCTr(@"CoreMIDI no pudo abrir el puerto (%d)"), (int)err]; return; }
    [self connectSource];
}
@end

#pragma mark - Ventana de mapeo

@interface BCDJMapWindow () <NSWindowDelegate> @end
@interface BCDJMapView : NSView @end
@implementation BCDJMapView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r { [[NSColor colorWithSRGBRed:.035 green:.04 blue:.05 alpha:1] setFill]; NSRectFill(r); }
@end

@implementation BCDJMapWindow {
    NSArray<NSString *> *_actions, *_continuous, *_rows;
    NSMutableDictionary *_map; NSDictionary *_defaults; void (^_changed)(void);
    NSTableView *_table; NSTextField *_info, *_midiStatus;
    NSButton *_midiOn; NSPopUpButton *_device, *_channel; NSArray *_deviceIds;
    BCLitButton *_keyBtn, *_learnBtn;
    id _monitor; NSString *_learning;   // acción esperando nota/CC MIDI
}
- (instancetype)initWithActions:(NSArray *)actions continuous:(NSArray *)continuous map:(NSMutableDictionary *)map defaults:(NSDictionary *)defaults changed:(void (^)(void))changed {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 960, 640) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:w])) return nil;
    w.title = BCTr(@"DJ Caster · Mapeo de teclado y MIDI"); w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; w.minSize = NSMakeSize(720, 480);
    w.releasedWhenClosed = NO; w.delegate = self;
    _actions = actions; _continuous = continuous; _rows = [actions arrayByAddingObjectsFromArray:continuous];
    _map = map; _defaults = defaults; _changed = [changed copy];
    [self build];
    return self;
}
- (NSMutableDictionary *)keys { if (![_map[@"keys"] isKindOfClass:NSMutableDictionary.class]) _map[@"keys"] = [NSMutableDictionary dictionaryWithDictionary:_map[@"keys"] ?: _defaults]; return _map[@"keys"]; }
- (NSMutableDictionary *)midi { if (![_map[@"midi"] isKindOfClass:NSMutableDictionary.class]) _map[@"midi"] = [NSMutableDictionary dictionaryWithDictionary:_map[@"midi"] ?: @{@"channel": @1}]; return _map[@"midi"]; }
- (NSMutableDictionary *)midiDict:(NSString *)k { NSMutableDictionary *m = [self midi]; if (![m[k] isKindOfClass:NSMutableDictionary.class]) m[k] = [NSMutableDictionary dictionaryWithDictionary:m[k] ?: @{}]; return m[k]; }
- (NSTextField *)label:(NSString *)s size:(CGFloat)sz { NSTextField *l = [NSTextField wrappingLabelWithString:s]; l.font = [NSFont systemFontOfSize:sz]; l.textColor = [NSColor colorWithWhite:1 alpha:.75]; return l; }
- (void)build {
    NSView *cv = [[BCDJMapView alloc] initWithFrame:self.window.contentView.bounds]; cv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; self.window.contentView = cv;
    CGFloat W = cv.bounds.size.width, H = cv.bounds.size.height;
    NSTextField *t = [NSTextField labelWithString:BCTr(@"MAPEO DE DJ CASTER")]; t.font = BCLitFont(18); t.textColor = BCLitYellow(); t.frame = NSMakeRect(18, 14, 400, 24); [cv addSubview:t];
    NSTextField *sub = [self label:BCTr(@"Las teclas de DJ Caster solo actúan con la ventana de DJ Caster delante. Las de la mesa de vídeo, con la mesa delante. Así nunca se pisan, aunque una tecla sea la misma en las dos. El mando MIDI de DJ tiene su propio puerto, dispositivo y canal.") size:12];
    sub.frame = NSMakeRect(18, 42, W - 36, 34); sub.autoresizingMask = NSViewWidthSizable; [cv addSubview:sub];
    // MIDI
    _midiOn = [NSButton checkboxWithTitle:BCTr(@"Mando MIDI de DJ") target:self action:@selector(midiChanged:)]; _midiOn.frame = NSMakeRect(18, 84, 150, 22); [cv addSubview:_midiOn];
    _device = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(170, 82, 280, 26) pullsDown:NO]; _device.target = self; _device.action = @selector(midiChanged:); [cv addSubview:_device];
    _channel = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(458, 82, 110, 26) pullsDown:NO]; for (int i = 1; i <= 16; i++) [_channel addItemWithTitle:[NSString stringWithFormat:BCTr(@"Canal %d"), i]];
    _channel.target = self; _channel.action = @selector(midiChanged:); [cv addSubview:_channel];
    _midiStatus = [self label:@"" size:11]; _midiStatus.frame = NSMakeRect(576, 86, W - 594, 18); _midiStatus.autoresizingMask = NSViewWidthSizable; [cv addSubview:_midiStatus];
    // Tabla
    NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(18, 116, W - 36, H - 116 - 96)]; sc.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; sc.hasVerticalScroller = YES;
    _table = [[NSTableView alloc] initWithFrame:sc.bounds]; _table.dataSource = self; _table.delegate = self; _table.rowHeight = 22; _table.usesAlternatingRowBackgroundColors = YES;
    _table.target = self; _table.doubleAction = @selector(assignKey:);
    for (NSArray *c in @[@[@"accion", BCTr(@"Acción"), @250], @[@"tecla", BCTr(@"Teclado (con DJ Caster delante)"), @190], @[@"midi", @"MIDI", @110], @[@"aviso", @"", @300]]) {
        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:c[0]]; col.title = c[1]; col.width = [c[2] doubleValue]; [_table addTableColumn:col];
    }
    sc.documentView = _table; [cv addSubview:sc];
    // Botones
    CGFloat by = H - 86;
    _keyBtn = [BCLitButton keyWithTitle:BCTr(@"Asignar tecla") color:BCLitYellow() target:self action:@selector(assignKey:)]; _keyBtn.frame = NSMakeRect(18, by, 150, 38); _keyBtn.autoresizingMask = NSViewMaxYMargin; [cv addSubview:_keyBtn];
    _learnBtn = [BCLitButton keyWithTitle:BCTr(@"MIDI Aprender") color:BCLitBlue() target:self action:@selector(learn:)]; _learnBtn.frame = NSMakeRect(176, by, 150, 38); _learnBtn.autoresizingMask = NSViewMaxYMargin; _learnBtn.blink = YES; [cv addSubview:_learnBtn];
    BCLitButton *clr = [BCLitButton keyWithTitle:BCTr(@"Quitar") color:BCLitRed() target:self action:@selector(clear:)]; clr.frame = NSMakeRect(334, by, 110, 38); clr.autoresizingMask = NSViewMaxYMargin; [cv addSubview:clr];
    BCLitButton *def = [BCLitButton keyWithTitle:BCTr(@"Teclas por defecto") color:BCLitWhite() target:self action:@selector(restore:)]; def.frame = NSMakeRect(452, by, 170, 38); def.autoresizingMask = NSViewMaxYMargin; [cv addSubview:def];
    _info = [self label:BCTr(@"Elige una acción y pulsa «Asignar tecla» (o doble clic) y luego la tecla. Para MIDI, «MIDI Aprender» y toca el botón o mueve el fader del mando.") size:11.5];
    _info.frame = NSMakeRect(18, by + 44, W - 36, 34); _info.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin; [cv addSubview:_info];
    [self reload];
}
- (void)reload {
    NSMutableDictionary *m = [self midi];
    _midiOn.state = [m[@"enabled"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    [_device removeAllItems]; NSMutableArray *ids = [NSMutableArray arrayWithObject:@0]; [_device addItemWithTitle:BCTr(@"Solo el puerto virtual")];
    for (NSDictionary *s in BCControlSurface.sources) { [_device addItemWithTitle:s[@"name"]]; [ids addObject:s[@"id"]]; }
    if ([m[@"device"] intValue] && ![ids containsObject:m[@"device"]]) { [_device addItemWithTitle:BCTr(@"Mando desconectado")]; [ids addObject:m[@"device"]]; }
    _deviceIds = ids; [_device selectItemAtIndex:MAX(0, (NSInteger)[ids indexOfObject:m[@"device"] ?: @0])];
    [_channel selectItemAtIndex:MAX(0, MIN(15, [m[@"channel"] intValue] - 1))];
    [_table reloadData];
}
- (void)setMidiStatus:(NSString *)status { _midiStatus.stringValue = status ?: @""; }
- (void)midiChanged:(id)s {
    NSMutableDictionary *m = [self midi];
    m[@"enabled"] = @(_midiOn.state == NSControlStateValueOn);
    NSInteger i = _device.indexOfSelectedItem; m[@"device"] = i >= 0 && i < (NSInteger)_deviceIds.count ? _deviceIds[i] : @0;
    m[@"channel"] = @(_channel.indexOfSelectedItem + 1);
    if (_changed) _changed(); [_table reloadData];
}
// ¿Esa nota la usa ya la mesa de vídeo en el mismo dispositivo y canal?
- (NSString *)videoActionForNote:(NSNumber *)note {
    NSDictionary *g = MREngine.generalSettings, *m = [self midi];
    if (![g[@"midiEnabled"] boolValue] || ![m[@"enabled"] boolValue] || !note) return nil;
    BOOL sameDevice = [g[@"midiDevice"] intValue] == [m[@"device"] intValue] && [m[@"device"] intValue] != 0;
    if (!sameDevice || [g[@"midiChannel"] intValue] != [m[@"channel"] intValue]) return nil;
    for (NSString *a in g[@"midiNotes"]) if ([g[@"midiNotes"][a] isEqual:note]) return a;
    return nil;
}
- (NSString *)videoActionForKey:(NSString *)k {
    if (!k.length) return nil; NSDictionary *sh = MREngine.generalSettings[@"shortcuts"];
    for (NSString *a in sh) if ([sh[a] isEqual:k]) return a;
    return nil;
}
#pragma mark Tabla
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _rows.count; }
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    NSTextField *f = [t makeViewWithIdentifier:col.identifier owner:self];
    if (!f) { f = [NSTextField labelWithString:@""]; f.identifier = col.identifier; f.lineBreakMode = NSLineBreakByTruncatingTail; }
    NSString *a = _rows[row]; BOOL cont = [_continuous containsObject:a];
    f.textColor = NSColor.labelColor; f.font = [NSFont systemFontOfSize:12];
    if ([col.identifier isEqual:@"accion"]) { f.stringValue = cont ? [BCActionTitle(a) stringByAppendingString:@"  (fader)"] : BCActionTitle(a); f.font = [NSFont systemFontOfSize:12 weight:[a hasPrefix:@"A ·"] || [a hasPrefix:@"B ·"] ? NSFontWeightSemibold : NSFontWeightRegular];
        if ([a hasPrefix:@"A ·"]) f.textColor = BCLitYellow(); else if ([a hasPrefix:@"B ·"]) f.textColor = [NSColor colorWithSRGBRed:.10 green:.89 blue:1 alpha:1]; }
    else if ([col.identifier isEqual:@"tecla"]) { f.stringValue = cont ? @"—" : BCShortcutLabel([self keys][a] ?: @""); f.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightMedium]; }
    else if ([col.identifier isEqual:@"midi"]) {
        NSNumber *n = [self midiDict:@"notes"][a], *c = [self midiDict:@"ccs"][a];
        f.stringValue = [_learning isEqual:a] ? BCTr(@"… toca el mando") : n ? [NSString stringWithFormat:BCTr(@"Nota %@"), n] : c ? [NSString stringWithFormat:@"CC %@", c] : @"";
        if ([_learning isEqual:a]) f.textColor = BCLitBlue();
    } else {
        NSString *vk = cont ? nil : [self videoActionForKey:[self keys][a]], *vn = [self videoActionForNote:[self midiDict:@"notes"][a]];
        if (vn) { f.stringValue = [NSString stringWithFormat:BCTr(@"⚠︎ choca con «%@» de la mesa"), BCActionTitle(vn)]; f.textColor = BCLitRed(); }
        else if (vk) { f.stringValue = [NSString stringWithFormat:BCTr(@"En la mesa es «%@» (no se pisan)"), BCActionTitle(vk)]; f.textColor = [NSColor colorWithWhite:1 alpha:.4]; f.font = [NSFont systemFontOfSize:11]; }
        else f.stringValue = @"";
    }
    return f;
}
- (NSString *)selectedAction { NSInteger r = _table.selectedRow; return r >= 0 && r < (NSInteger)_rows.count ? _rows[r] : nil; }
- (BOOL)capturing { return _monitor != nil; }
- (void)stopCapture { if (_monitor) [NSEvent removeMonitor:_monitor]; _monitor = nil; _keyBtn.forceLit = NO; _keyBtn.needsDisplay = YES; }
- (void)assignKey:(id)s {
    NSString *a = [self selectedAction]; if (!a || [_continuous containsObject:a]) { NSBeep(); _info.stringValue = BCTr(@"Elige primero una acción de botón (los faders solo van por MIDI)."); return; }
    [self stopCapture]; _keyBtn.forceLit = YES; _keyBtn.needsDisplay = YES;
    _info.stringValue = [NSString stringWithFormat:BCTr(@"Pulsa la tecla para «%@»… (⌫ quita la tecla · Esc cancela)"), BCActionTitle(a)];
    __weak BCDJMapWindow *ws = self;
    _monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        BCDJMapWindow *me = ws; if (!me || e.window != me.window) return e;
        [me stopCapture];
        if (e.keyCode == 53) { me->_info.stringValue = BCTr(@"Cancelado."); return nil; }
        NSMutableDictionary *keys = [me keys];
        if (e.keyCode == 51) { [keys removeObjectForKey:a]; me->_info.stringValue = [NSString stringWithFormat:BCTr(@"«%@» sin tecla."), BCActionTitle(a)]; }
        else {
            NSString *sc = BCEventShortcut(e);
            if (!sc) { NSBeep(); me->_info.stringValue = BCTr(@"Esa tecla no se puede usar (está reservada por macOS)."); return nil; }
            NSString *prev = [keys allKeysForObject:sc].firstObject;
            if (prev && ![prev isEqual:a]) [keys removeObjectForKey:prev];
            keys[a] = sc;
            me->_info.stringValue = prev && ![prev isEqual:a] ? [NSString stringWithFormat:BCTr(@"«%@» → %@ (se la he quitado a «%@»)."), BCActionTitle(a), sc, BCActionTitle(prev)] : [NSString stringWithFormat:@"«%@» → %@.", BCActionTitle(a), sc];
        }
        if (me->_changed) me->_changed(); [me->_table reloadData];
        return nil;
    }];
}
- (void)learn:(id)s {
    NSString *a = [self selectedAction]; if (!a) { NSBeep(); _info.stringValue = BCTr(@"Elige primero una acción."); return; }
    if (![[self midi][@"enabled"] boolValue]) { _midiOn.state = NSControlStateValueOn; [self midiChanged:nil]; }
    _learning = a; _learnBtn.forceLit = YES; _learnBtn.needsDisplay = YES;
    _info.stringValue = [NSString stringWithFormat:BCTr(@"Toca en el mando el botón%@ para «%@»…"), [_continuous containsObject:a] ? BCTr(@" o mueve el fader") : @"", BCActionTitle(a)];
    [_table reloadData];
}
- (void)endLearn { _learning = nil; _learnBtn.forceLit = NO; _learnBtn.needsDisplay = YES; [_table reloadData]; }
- (BOOL)learnNote:(UInt8)note {
    if (!_learning) return NO;
    NSString *a = _learning;
    if ([_continuous containsObject:a]) { _info.stringValue = BCTr(@"Para un fader mueve el fader (CC), no un botón."); return YES; }
    NSString *v = [self videoActionForNote:@(note)];
    if (v) { NSBeep(); _info.stringValue = [NSString stringWithFormat:BCTr(@"La nota %d ya es «%@» de la mesa de vídeo en este mando y canal. Elige otro botón u otro canal."), note, v]; return YES; }
    NSMutableDictionary *notes = [self midiDict:@"notes"];
    NSString *prev = [notes allKeysForObject:@(note)].firstObject; if (prev) [notes removeObjectForKey:prev];
    notes[a] = @(note); [[self midiDict:@"ccs"] removeObjectForKey:a];
    _info.stringValue = [NSString stringWithFormat:BCTr(@"«%@» → nota %d%@."), BCActionTitle(a), note, prev && ![prev isEqual:a] ? [NSString stringWithFormat:BCTr(@" (quitada de «%@»)"), BCActionTitle(prev)] : @""];
    [self endLearn]; if (_changed) _changed(); return YES;
}
- (BOOL)learnCC:(UInt8)number {
    if (!_learning) return NO;
    NSString *a = _learning;
    NSMutableDictionary *ccs = [self midiDict:@"ccs"];
    NSString *prev = [ccs allKeysForObject:@(number)].firstObject; if (prev) [ccs removeObjectForKey:prev];
    ccs[a] = @(number); [[self midiDict:@"notes"] removeObjectForKey:a];
    _info.stringValue = [NSString stringWithFormat:BCTr(@"«%@» → CC %d."), BCActionTitle(a), number];
    [self endLearn]; if (_changed) _changed(); return YES;
}
- (void)clear:(id)s {
    NSString *a = [self selectedAction]; if (!a) { NSBeep(); return; }
    [[self keys] removeObjectForKey:a]; [[self midiDict:@"notes"] removeObjectForKey:a]; [[self midiDict:@"ccs"] removeObjectForKey:a];
    _info.stringValue = [NSString stringWithFormat:BCTr(@"«%@» sin tecla ni MIDI."), BCActionTitle(a)];
    if (_changed) _changed(); [_table reloadData];
}
- (void)restore:(id)s {
    _map[@"keys"] = [NSMutableDictionary dictionaryWithDictionary:_defaults];
    _info.stringValue = BCTr(@"Teclas por defecto restauradas (el MIDI no se toca).");
    if (_changed) _changed(); [_table reloadData];
}
- (void)windowWillClose:(NSNotification *)n { [self stopCapture]; [self endLearn]; }
@end

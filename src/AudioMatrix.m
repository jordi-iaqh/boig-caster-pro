#import "BCLanguage.h"
#import "AudioMatrix.h"
#import "BusOutputs.h"

@interface BCRouteButton : NSButton
@property(nonatomic,weak) MRInput *input;
@end
@implementation BCRouteButton
@end

@interface BCAudioMatrix () <NSTableViewDataSource,NSTableViewDelegate>
@end

@implementation BCAudioMatrix {
    NSTableView *_table;
    NSArray<MRInput *> *_inputs;
    NSArray *_state;
    NSTextField *_note;
}
- (instancetype)init {
    NSWindow *w=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,1040,380)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable|NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    if (!(self=[super initWithWindow:w])) return nil;
    w.title=BCTr(@"Gestor de buses y canales de audio");w.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    w.releasedWhenClosed=NO;w.contentMinSize=NSMakeSize(1000,240);
    // Ventana de herramienta: siempre delante de la mesa y del panel de la entrada (también flotante).
    w.level=NSFloatingWindowLevel; w.hidesOnDeactivate=YES; w.collectionBehavior=NSWindowCollectionBehaviorFullScreenAuxiliary;
    [w center];[w setFrameAutosaveName:@"BoigAudioBusManager"];
    _table=[NSTableView new];_table.usesAlternatingRowBackgroundColors=YES;_table.rowHeight=34;
    _table.intercellSpacing=NSMakeSize(2,2);
    _table.columnAutoresizingStyle=NSTableViewFirstColumnOnlyAutoresizingStyle;
    _table.allowsColumnReordering=NO;_table.selectionHighlightStyle=NSTableViewSelectionHighlightStyleNone;
    NSArray *titles=@[@"Entrada",@"L → L",@"R → L",@"L → R",@"R → R",@"Master",@"Bus A",@"Bus B",@"Bus C",@"Bus D",@"Bus E",@"Auriculares"];
    for (NSInteger i=0;i<titles.count;i++) {
        NSTableColumn *col=[[NSTableColumn alloc] initWithIdentifier:[@(i) stringValue]];
        col.title=BCTr(titles[i]);col.width=i?(i==11?84:64):230;col.minWidth=i?(i==11?78:54):145;
        [_table addTableColumn:col];
    }
    _table.delegate=self;_table.dataSource=self;
    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(12,56,1016,312)];
    scroll.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;scroll.hasVerticalScroller=YES;scroll.hasHorizontalScroller=YES;
    scroll.documentView=_table;[w.contentView addSubview:scroll];
    _note=[NSTextField wrappingLabelWithString:@""];
    _note.frame=NSMakeRect(16,6,1008,43);_note.autoresizingMask=NSViewWidthSizable;
    _note.textColor=NSColor.secondaryLabelColor;[w.contentView addSubview:_note];
    [self refresh];return self;
}
- (void)refresh {
    NSMutableArray *inputs=[NSMutableArray array],*state=[NSMutableArray array];
    for(MRInput *i in MREngine.shared.inputs) if(i.volmeter) {
        [inputs addObject:i];
        [state addObject:@[i,i.title,@(BCChannelMask(i.audioSource)),@(i.buses&63),@(i.monitorWhenIdle)]];
    }
    if([state isEqual:_state]) return;
    _inputs=inputs.copy; _state=state.copy; [_table reloadData];
    _note.stringValue=inputs.count?BCTr(@"Las flechas conectan un canal de origen con un canal de salida. Dos canales en una salida se mezclan al 50 %.\nEl mapeo se aplica también a la ISO de esa entrada. Master, A–E y Auriculares eligen a qué mezclas va cada entrada."):BCTr(@"Añade una cámara con audio, un micrófono, un vídeo o un invitado para asignar sus canales.");
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return _inputs.count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    NSInteger n=col.identifier.integerValue;
    MRInput *i=_inputs[row];
    if(!n) {
        NSTextField *label=[NSTextField labelWithString:[NSString stringWithFormat:@"%ld   %@",(long)i.number,i.title]];
        label.lineBreakMode=NSLineBreakByTruncatingTail;return label;
    }
    BCRouteButton *b=[BCRouteButton checkboxWithTitle:@"" target:self action:@selector(route:)];
    b.input=i;b.tag=n;b.state=n<5?(([_state[row][2] unsignedIntegerValue]>>(n-1))&1):n<11?(([_state[row][3] unsignedIntValue]>>(n-5))&1):[_state[row][4] boolValue];
    b.toolTip=[NSString stringWithFormat:@"%@ · %@",i.title,col.title];[b setAccessibilityLabel:b.toolTip];
    NSView *cell=[[NSView alloc] initWithFrame:NSMakeRect(0,0,col.width,34)];
    [b sizeToFit];b.frameOrigin=NSMakePoint((col.width-b.frame.size.width)/2,(34-b.frame.size.height)/2);
    b.autoresizingMask=NSViewMinXMargin|NSViewMaxXMargin|NSViewMinYMargin|NSViewMaxYMargin;
    [cell addSubview:b];return cell;
}
- (void)route:(BCRouteButton *)b {
    MRInput *i=b.input;if(!i || ![MREngine.shared.inputs containsObject:i]) { [self refresh];return; }
    BOOL on=b.state==NSControlStateValueOn;
    if(b.tag<5) {
        NSUInteger bit=1u<<(b.tag-1),mask=BCChannelMask(i.audioSource);
        if(!BCSetChannelMask(i.audioSource,on?(mask|bit):(mask&~bit))) { _state=nil; [self refresh]; _note.stringValue=BCTr(@"No se pudo aplicar el mapeo de canales.");return; }
    } else if(b.tag==11) {
        i.monitorWhenIdle=on; [MREngine.shared refreshMonitoring];
    } else {
        [i setBus:b.tag-5 on:on]; [MREngine.shared updateMixersFor:i];
        if(b.tag>7) [NSNotificationCenter.defaultCenter postNotificationName:@"BCAudioBusesChanged" object:nil];
    }
    [self refresh];
}
@end

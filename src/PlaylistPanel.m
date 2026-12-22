#import "BCLanguage.h"
#import "PlaylistPanel.h"
@interface BCPlaylistPanel () <NSTableViewDataSource,NSTableViewDelegate>
@end
@implementation BCPlaylistPanel {
    NSPopUpButton *_sources;
    NSTableView *_table;
    NSScrollView *_scroll;
    NSArray<MRInput *> *_lists;
    NSArray *_names,*_files;
    MRInput *_selected;
    NSInteger _current;
    NSTextField *_empty;
    NSButton *_play,*_pause,*_repeat,*_edit,*_create;
}
- (BOOL)isFlipped{return YES;}
- (instancetype)initWithFrame:(NSRect)frame {
    if(!(self=[super initWithFrame:frame]))return nil;
    _sources=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];_sources.target=self;_sources.action=@selector(selectList:);[self addSubview:_sources];
    _table=[NSTableView new];_table.headerView=nil;_table.rowHeight=29;_table.usesAlternatingRowBackgroundColors=YES;
    _table.delegate=self;_table.dataSource=self;_table.target=self;_table.doubleAction=@selector(play:);
    NSTableColumn *column=[[NSTableColumn alloc] initWithIdentifier:@"clip"];[_table addTableColumn:column];_table.columnAutoresizingStyle=NSTableViewLastColumnOnlyAutoresizingStyle;
    _scroll=[NSScrollView new];_scroll.hasVerticalScroller=YES;_scroll.documentView=_table;[self addSubview:_scroll];
    _empty=[NSTextField wrappingLabelWithString:BCTr(@"Crea una lista para preparar tus vídeos en orden de emisión.")];_empty.textColor=NSColor.secondaryLabelColor;[self addSubview:_empty];
    _create=[self button:BCTr(@"Nueva lista…") action:@selector(create:)];_edit=[self button:BCTr(@"Editar…") action:@selector(edit:)];
    _play=[self button:BCTr(@"▶ Reproducir clip") action:@selector(play:)];_pause=[self button:BCTr(@"Pausar") action:@selector(pause:)];
    _repeat=[NSButton checkboxWithTitle:BCTr(@"Repetir") target:self action:@selector(repeat:)];[self addSubview:_repeat];[self refresh];return self;
}
- (NSButton *)button:(NSString *)t action:(SEL)a {NSButton *b=[NSButton buttonWithTitle:t target:self action:a];[self addSubview:b];return b;}
- (void)layout {
    [super layout];CGFloat w=self.bounds.size.width,h=self.bounds.size.height;
    _sources.frame=NSMakeRect(4,4,MAX(60,w-199),27);_edit.frame=NSMakeRect(w-190,3,77,29);_create.frame=NSMakeRect(w-113,3,110,29);
    _scroll.frame=NSMakeRect(6,39,w-12,MAX(1,h-79));_empty.frame=NSMakeRect(18,53,w-36,46);
    _play.frame=NSMakeRect(3,h-35,135,29);_pause.frame=NSMakeRect(141,h-35,100,29);_repeat.frame=NSMakeRect(251,h-33,90,25);
}
- (void)refresh {
    NSMutableArray *lists=[NSMutableArray new],*names=[NSMutableArray new];MREngine *e=MREngine.shared;
    for(MRInput *i in e.inputs)if(i.listFiles.count){[lists addObject:i];[names addObject:[NSString stringWithFormat:@"%ld · %@",(long)i.number,i.title]];}
    if(![_lists isEqual:lists] || ![_names isEqual:names]){
        _lists=lists;_names=names;[_sources removeAllItems];[_sources addItemsWithTitles:names];
        if(![_lists containsObject:_selected])_selected=_lists.firstObject;
        if(_selected)[_sources selectItemAtIndex:[_lists indexOfObjectIdenticalTo:_selected]];
    }
    NSArray *files=_selected.listFiles ?: @[];
    if(![_files isEqual:files] || _current!=(NSInteger)_selected.listIndex){
        NSInteger selected=_table.selectedRow;_files=files;_current=_selected.listIndex;[_table reloadData];
        if(files.count)[_table selectRowIndexes:[NSIndexSet indexSetWithIndex:selected>=0 && selected<(NSInteger)files.count?selected:_current] byExtendingSelection:NO];
    }
    _empty.hidden=files.count>0;_scroll.hidden=!files.count;_edit.enabled=_selected!=nil;
    _play.enabled=_pause.enabled=_repeat.enabled=files.count>0;_repeat.state=_selected && [e isLoop:_selected];
    BOOL playing=_selected && obs_source_media_get_state(_selected.source)==OBS_MEDIA_STATE_PLAYING;
    _pause.title=playing?BCTr(@"Pausar"):BCTr(@"Continuar");
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t{return _files.count;}
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    NSTextField *f=[t makeViewWithIdentifier:@"filename" owner:self];if(!f){f=[NSTextField labelWithString:@""];f.identifier=@"filename";f.lineBreakMode=NSLineBreakByTruncatingMiddle;}
    f.stringValue=[NSString stringWithFormat:@"%@   %02ld    %@",row==_current?@"▶":@"  ",(long)row+1,[_files[row] lastPathComponent]];
    f.toolTip=_files[row];f.textColor=row==_current?NSColor.systemTealColor:NSColor.labelColor;return f;
}
- (void)selectList:(id)sender {NSInteger n=_sources.indexOfSelectedItem;if(n<0||n>=(NSInteger)_lists.count)return;_selected=_lists[n];_files=nil;[self refresh];}
- (void)play:(id)sender {if(_selected && _table.selectedRow>=0)[MREngine.shared playListItem:_table.selectedRow input:_selected];[self refresh];}
- (void)pause:(id)sender {if(_selected)[MREngine.shared mediaPlayPause:_selected];[self refresh];}
- (void)repeat:(id)sender {if(_selected)[MREngine.shared setLoop:_repeat.state==NSControlStateValueOn input:_selected];}
- (void)edit:(id)sender {if(_selected && self.editInput)self.editInput(_selected);}
- (void)create:(id)sender {
    NSOpenPanel *p=NSOpenPanel.openPanel;p.allowsMultipleSelection=YES;p.allowedFileTypes=@[@"mov",@"mp4",@"m4v",@"mkv",@"webm",@"avi",@"ts",@"mxf",@"mp3",@"wav",@"m4a",@"flac"];
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result){
        if(result!=NSModalResponseOK || !p.URLs.count)return;MREngine *e=MREngine.shared;
        self->_selected=[e addInputKind:MRInputKindVideoFile title:[NSString stringWithFormat:BCTr(@"Lista %ld"),(long)e.availableInputNumber] settings:@{@"mesaList":[p.URLs valueForKey:@"path"]}];
        if(self.changedInputs)self.changedInputs();[self refresh];
    }];
}
@end

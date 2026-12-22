- (NSButton *)chapterAction:(NSString *)title x:(CGFloat)x width:(CGFloat)w selector:(SEL)action {
    NSButton *button=[NSButton buttonWithTitle:title target:self action:action];
    button.frame=NSMakeRect(x,13,w,34);[chapterPanel.contentView addSubview:button];return button;
}
- (void)buildChapters {
    chapterPanel=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,668,405) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    chapterPanel.title=BCTr(@"Capítulos de YouTube");chapterPanel.releasedWhenClosed=NO;
    NSView *v=chapterPanel.contentView;
    chapterScope=[NSSegmentedControl segmentedControlWithLabels:@[BCTr(@"Grabación completa"),BCTr(@"Selección editada")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(planChapters:)];
    chapterScope.frame=NSMakeRect(14,356,638,32);[v addSubview:chapterScope];
    NSScrollView *scroll=[[NSScrollView alloc]initWithFrame:NSMakeRect(16,108,636,240)];
    scroll.hasVerticalScroller=YES;scroll.borderType=NSBezelBorder;
    chapterText=[[NSTextView alloc]initWithFrame:scroll.contentView.bounds];
    chapterText.richText=NO;chapterText.allowsUndo=YES;chapterText.verticallyResizable=YES;
    chapterText.autoresizingMask=NSViewWidthSizable;chapterText.textContainer.widthTracksTextView=YES;
    chapterText.textContainerInset=NSMakeSize(7,8);chapterText.font=[NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightRegular];
    [chapterText setAccessibilityLabel:BCTr(@"Tiempos y títulos de los capítulos")];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(chaptersEdited:) name:NSTextDidChangeNotification object:chapterText];
    scroll.documentView=chapterText;[v addSubview:scroll];
    chapterHint=[NSTextField wrappingLabelWithString:@""];chapterHint.frame=NSMakeRect(18,51,632,49);[v addSubview:chapterHint];
    [self chapterAction:BCTr(@"Cerrar") x:10 width:102 selector:@selector(closeChapters:)];
    [self chapterAction:BCTr(@"Regenerar") x:117 width:140 selector:@selector(resetChapters:)];
    chapterSave=[self chapterAction:BCTr(@"Guardar TXT…") x:267 width:155 selector:@selector(saveChapters:)];
    chapterCopy=[self chapterAction:BCTr(@"Copiar para YouTube") x:429 width:226 selector:@selector(copyChapters:)];
}
- (void)openChapters:(id)sender {
    if(isLive() || busy || !self.textRows.count || transcriptPanel.attachedSheet)return;
    [transcriptPanel makeFirstResponder:nil];
    if(!chapterPanel)[self buildChapters];
    NSIndexSet *set=paragraphs.selectedRowIndexes;
    [chapterScope setEnabled:set.count && set.lastIndex<self.textRows.count && set.lastIndex-set.firstIndex+1==set.count forSegment:1];
    chapterScope.selectedSegment=0;
    [transcriptPanel beginSheet:chapterPanel completionHandler:nil];[self planChapters:nil];
}
- (void)closeChapters:(id)sender {
    chapterRevision++;chapterKey=nil;
    if(chapterPanel && transcriptPanel.attachedSheet==chapterPanel)[transcriptPanel endSheet:chapterPanel];
}
- (void)planChapters:(id)sender {
    NSUInteger revision=++chapterRevision;
    NSArray *rows=self.textRows.copy,*files=lanes[self.textKey],*marksCopy=markers.copy;
    if(!files.count || !rows.count || busy || isLive()){[self closeChapters:nil];return;}
    double origin=[files.firstObject[@"start"] doubleValue];
    double duration=[files.lastObject[@"start"] doubleValue]+[files.lastObject[@"duration"] doubleValue]-origin;
    NSArray *parts=@[@{@"inicio":@0,@"fin":@(duration)}];
    if(chapterScope.selectedSegment==1){
        NSIndexSet *set=paragraphs.selectedRowIndexes;
        if(!set.count || set.lastIndex>=rows.count)return;
        origin=[rows[set.firstIndex][@"start"] doubleValue];
        parts=[self keptRanges:set];
        duration=[self editedTime:DBL_MAX parts:parts];
        rows=[rows subarrayWithRange:NSMakeRange(set.firstIndex,set.count)];
    }
    chapterDuration=duration;
    chapterKey=[self draftKey:chapterScope.selectedSegment origin:origin ranges:parts];
    chapterText.editable=chapterCopy.enabled=chapterSave.enabled=NO;
    chapterText.string=@"";[chapterText.undoManager removeAllActions];
    chapterHint.stringValue=BCTr(@"Preparando capítulos…");
    NSString *draft=chapterDrafts[chapterKey];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        NSString *plan=draft?:[self outputChapters:[self outputRows:rows origin:origin ranges:parts] markers:marksCopy origin:origin ranges:parts duration:duration];
        dispatch_async(dispatch_get_main_queue(),^{
            if(revision!=self->chapterRevision)return;
            self->chapterText.string=plan;
            self->chapterText.editable=duration>=30;
            [self validateChapters];
        });
    });
}
- (void)validateChapters {
    BOOL valid=BCChapterValid(chapterText.string,chapterDuration);
    chapterCopy.enabled=chapterSave.enabled=valid;
    if(chapterDuration<30)chapterHint.stringValue=BCTr(@"Se necesitan al menos 30 segundos. Elige una selección más larga o la grabación completa.");
    else chapterHint.stringValue=valid?BCTr(@"Revisa y edita los tiempos y títulos antes de copiar. Los tiempos empiezan al inicio del vídeo elegido."):BCTr(@"Empieza en 00:00. Añade al menos tres líneas con tiempo y título en orden, con un mínimo de 10 s por capítulo, incluido el último.");
}
- (void)chaptersEdited:(id)sender {
    if(!chapterKey || !chapterText.editable)return;
    chapterDrafts[chapterKey]=chapterText.string.copy;[self validateChapters];[self projectChanged];
}
- (void)resetChapters:(id)sender {
    if(!chapterKey)return;
    if(chapterDrafts[chapterKey]){
        NSAlert *alert=[NSAlert new];alert.messageText=BCTr(@"¿Reemplazar los capítulos editados por una nueva propuesta?");
        [alert addButtonWithTitle:BCTr(@"Cancelar")];[alert addButtonWithTitle:BCTr(@"Regenerar")];
        if([alert runModal]!=NSAlertSecondButtonReturn || !chapterKey)return;
        [chapterDrafts removeObjectForKey:chapterKey];[self projectChanged];
    }
    [self planChapters:nil];
}
- (void)copyChapters:(id)sender {
    if(!chapterKey || !BCChapterValid(chapterText.string,chapterDuration) || isLive())return;
    NSPasteboard *board=NSPasteboard.generalPasteboard;
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
    if(getenv("QA_CHAPTERS"))board=[NSPasteboard pasteboardWithName:@"BoigChaptersIsolatedQA"];
#endif
    [board clearContents];
    chapterHint.stringValue=[board setString:chapterText.string forType:NSPasteboardTypeString]?BCTr(@"Capítulos copiados. Pégalos en la descripción de YouTube."):BCTr(@"No se pudo copiar el texto.");
}
- (void)saveChapters:(id)sender {
    if(!chapterKey || !BCChapterValid(chapterText.string,chapterDuration) || isLive())return;
    NSSavePanel *p=NSSavePanel.savePanel;p.allowedContentTypes=@[UTTypePlainText];
    p.nameFieldStringValue=BCTr(@"Capítulos de YouTube.txt");
    if([p runModal]!=NSModalResponseOK || !chapterKey || isLive())return;
    NSError *error=nil;
    if(![chapterText.string writeToURL:p.URL atomically:YES encoding:NSUTF8StringEncoding error:&error])chapterHint.stringValue=error.localizedDescription;
    else chapterHint.stringValue=p.URL.lastPathComponent;
}

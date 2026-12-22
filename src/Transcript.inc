// Source rows use session time. Documents and captions use the chosen output timeline.
- (NSString *)textKey {
    NSInteger i=sources.indexOfSelectedItem;
    return i>=0 && i<keys.count?keys[i]:@"";
}
- (NSMutableArray *)textRows { return transcripts[[self textKey]]; }
- (NSButton *)textButton:(NSString *)title x:(CGFloat)x y:(CGFloat)y width:(CGFloat)w action:(SEL)action {
    NSButton *b=[NSButton buttonWithTitle:title target:self action:action];
    b.frame=NSMakeRect(x,y,w,34);[transcriptPanel.contentView addSubview:b];return b;
}
- (void)scanMoments {
    NSUInteger revision=++momentRevision;
    NSArray *rows=self.textRows.copy;
    [momentMenu removeAllItems];momentMenu.enabled=NO;
    if(!rows.count){[momentMenu addItemWithTitle:BCTr(@"Sin transcripción")];return;}
    [momentMenu addItemWithTitle:BCTr(@"Buscando momentos…")];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        NSArray *picks=BCMoments(rows);
        dispatch_async(dispatch_get_main_queue(),^{
            if(revision!=self->momentRevision || ![self->lastTranscriptKey isEqual:self.textKey])return;
            NSPopUpButton *menu=self->momentMenu;
            [menu removeAllItems];
            [menu addItemWithTitle:picks.count?BCTr(@"Elige un momento para revisarlo…"):BCTr(@"Sin sugerencias claras. Selecciona el texto manualmente.")];
            NSArray *reasons=@[@"",BCTr(@"Pregunta"),BCTr(@"Problema"),BCTr(@"Consejo"),BCTr(@"Ejemplo"),BCTr(@"Resultado")];
            for(NSDictionary *pick in picks){
                double a=[pick[@"start"] doubleValue],d=[pick[@"end"] doubleValue]-a;
                NSString *title=pick[@"title"];
                if(title.length>48)title=[[title substringToIndex:NSMaxRange([title rangeOfComposedCharacterSequenceAtIndex:47])] stringByAppendingString:@"…"];
                [menu addItemWithTitle:[NSString stringWithFormat:BCTr(@"%ld · %@ · %.1f s · %@ · %@"),(long)menu.numberOfItems,clockText(a),d,reasons[[pick[@"signal"] integerValue]],title]];
                menu.lastItem.representedObject=pick;
                menu.lastItem.toolTip=pick[@"title"];
            }
            [self textControls];
        });
    });
}
- (void)chooseMoment:(id)sender {
    if(busy || isLive())return;
    NSDictionary *pick=momentMenu.selectedItem.representedObject;
    if(!pick)return;
    NSUInteger a=[pick[@"first"] unsignedIntegerValue],b=[pick[@"last"] unsignedIntegerValue];
    if(b<a || b>=self.textRows.count)return;
    [paragraphs selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(a,b-a+1)] byExtendingSelection:NO];
    [paragraphs scrollRowToVisible:a];[self refreshSelection];
}

- (void)buildTranscript {
    transcriptPanel=[[NSPanel alloc]initWithContentRect:NSMakeRect(0,0,716,556) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    transcriptPanel.delegate=self;transcriptPanel.releasedWhenClosed=NO;
    transcriptPanel.appearance=panel.appearance;[transcriptPanel center];
    NSView *v=transcriptPanel.contentView;
    NSTextField *label=[NSTextField labelWithString:BCTr(@"Momentos destacados")];
    label.frame=NSMakeRect(18,509,174,22);[v addSubview:label];
    momentMenu=[[NSPopUpButton alloc]initWithFrame:NSMakeRect(192,506,300,30) pullsDown:NO];
    momentMenu.target=self;momentMenu.action=@selector(chooseMoment:);
    [momentMenu setAccessibilityLabel:label.stringValue];[v addSubview:momentMenu];
    chapterButton=[self textButton:BCTr(@"Capítulos de YouTube…") x:494 y:504 width:209 action:@selector(openChapters:)];
    searchText=[[NSSearchField alloc]initWithFrame:NSMakeRect(18,462,408,30)];
    searchText.placeholderString=BCTr(@"Buscar en la transcripción");[searchText setAccessibilityLabel:searchText.placeholderString];
    searchText.sendsWholeSearchString=YES;searchText.target=self;searchText.action=@selector(findText:);[v addSubview:searchText];
    [self textButton:BCTr(@"Anterior") x:434 y:460 width:130 action:@selector(findText:)].tag=-1;
    [self textButton:BCTr(@"Siguiente") x:566 y:460 width:134 action:@selector(findText:)];
    NSScrollView *scroll=[[NSScrollView alloc]initWithFrame:NSMakeRect(18,188,680,261)];
    scroll.hasVerticalScroller=YES;scroll.borderType=NSBezelBorder;
    paragraphs=[[NSTableView alloc]initWithFrame:scroll.bounds];
    paragraphs.allowsMultipleSelection=YES;paragraphs.rowHeight=30;paragraphs.usesAlternatingRowBackgroundColors=YES;
    NSTableColumn *time=[[NSTableColumn alloc]initWithIdentifier:@"time"];time.title=BCTr(@"Inicio");time.width=115;time.editable=NO;
    NSTableColumn *words=[[NSTableColumn alloc]initWithIdentifier:@"text"];words.title=BCTr(@"Texto · doble clic para corregir");words.width=531;words.editable=YES;
    [paragraphs addTableColumn:time];[paragraphs addTableColumn:words];
    paragraphs.dataSource=self;paragraphs.delegate=self;
    scroll.documentView=paragraphs;[v addSubview:scroll];
    removeTakes=[NSButton checkboxWithTitle:BCTr(@"Quitar tomas falsas y repeticiones") target:self action:@selector(cleanupChanged:)];
    removeTakes.frame=NSMakeRect(20,151,307,30);[v addSubview:removeTakes];
    takeMenu=[[NSPopUpButton alloc]initWithFrame:NSMakeRect(330,151,366,30) pullsDown:NO];
    takeMenu.target=self;takeMenu.action=@selector(reviewTake:);
    takeMenu.toolTip=BCTr(@"Selecciona un corte para alternar entre quitar y conservar. Se mantiene la última toma.");
    [takeMenu setAccessibilityLabel:BCTr(@"Revisar cortes…")];[v addSubview:takeMenu];
    removeFiller=[NSButton checkboxWithTitle:BCTr(@"Quitar muletillas aisladas") target:self action:@selector(cleanupChanged:)];
    removeQuiet=[NSButton checkboxWithTitle:BCTr(@"Acortar silencios de 0,7 s o más") target:self action:@selector(cleanupChanged:)];
    removeFiller.frame=NSMakeRect(20,114,298,30);removeQuiet.frame=NSMakeRect(330,114,366,30);
    [v addSubview:removeFiller];[v addSubview:removeQuiet];
    transcriptInfo=[NSTextField wrappingLabelWithString:@""];transcriptInfo.frame=NSMakeRect(20,66,672,40);[v addSubview:transcriptInfo];
    saveText=[self textButton:BCTr(@"Guardar TXT…") x:12 y:18 width:132 action:@selector(writeText:)];
    saveSRT=[self textButton:BCTr(@"Guardar SRT…") x:144 y:18 width:132 action:@selector(writeText:)];
    abortText=[self textButton:BCTr(@"Cancelar") x:276 y:18 width:102 action:@selector(stop:)];
    playText=[self textButton:BCTr(@"Previsualizar") x:379 y:18 width:145 action:@selector(useText:)];
    applyText=[self textButton:BCTr(@"Usar como clip") x:525 y:18 width:178 action:@selector(useText:)];
}
- (void)textControls {
    if(!transcriptPanel)return;
    BOOL ready=!busy && self.textRows.count;
    chapterButton.enabled=ready;
    searchText.enabled=saveText.enabled=saveSRT.enabled=paragraphs.enabled=ready;
    momentMenu.enabled=ready && momentMenu.numberOfItems>1;
    removeTakes.enabled=ready;
    if(!ready)takeMenu.enabled=NO;
    removeFiller.enabled=removeQuiet.enabled=ready;
    abortText.enabled=transcribing;
    applyText.enabled=playText.enabled=ready && paragraphs.numberOfSelectedRows>0;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t {return self.textRows.count;}
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)col row:(NSInteger)i {
    NSArray *rows=self.textRows;if(i<0 || i>=rows.count)return @"";
    return [col.identifier isEqual:@"time"]?clockText([rows[i][@"start"] doubleValue]):rows[i][@"text"];
}
- (void)tableView:(NSTableView *)t setObjectValue:(id)value forTableColumn:(NSTableColumn *)col row:(NSInteger)i {
    NSMutableArray *rows=self.textRows;
    if(![col.identifier isEqual:@"text"] || i<0 || i>=rows.count || ![value isKindOfClass:NSString.class])return;
    NSString *clean=[[value componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
    if(![clean stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length)return;
    NSMutableDictionary *r=[rows[i] mutableCopy];r[@"text"]=clean;rows[i]=r.copy;takeMatches=nil;[self projectChanged];[self refreshSelection];[self scanMoments];
}
- (void)tableViewSelectionDidChange:(NSNotification *)n { [self refreshSelection];[self projectChanged]; }
- (void)cleanupChanged:(id)sender { [self refreshSelection];[self projectChanged]; }
- (void)reviewTake:(id)sender {
    NSNumber *key=takeMenu.selectedItem.representedObject;
    if(!key)return;
    if([protectedTakes containsObject:key])[protectedTakes removeObject:key];
    else [protectedTakes addObject:key];
    [self cleanupChanged:nil];
}
- (void)refreshTakes:(NSIndexSet *)selection {
    if(!takeMatches)takeMatches=BCTakes(self.textRows);
    [takeMenu removeAllItems];
    [takeMenu addItemWithTitle:BCTr(@"Revisar cortes…")];
    for(NSDictionary *match in takeMatches){
        NSNumber *key=match[@"first"];
        NSUInteger i=key.unsignedIntegerValue,j=[match[@"through"] unsignedIntegerValue];
        if(![selection containsIndexesInRange:NSMakeRange(i,j-i+1)])continue;
        NSDictionary *r=self.textRows[i];
        NSString *verb=[protectedTakes containsObject:key]?BCTr(@"Conservar"):BCTr(@"Quitar");
        NSString *kind=[match[@"cue"] boolValue]?BCTr(@"Toma falsa"):BCTr(@"Repetición");
        [takeMenu addItemWithTitle:[NSString stringWithFormat:BCTr(@"%@ · %@ · %@ · %@"),verb,clockText([r[@"start"] doubleValue]),kind,r[@"text"]]];
        takeMenu.lastItem.representedObject=key;
    }
    NSInteger total=takeMenu.numberOfItems-1;
    [takeMenu itemAtIndex:0].title=total?[NSString stringWithFormat:BCTr(@"Revisar cortes (%ld)…"),(long)total]:BCTr(@"Sin repeticiones en la selección");
    [takeMenu selectItemAtIndex:0];
    takeMenu.enabled=!busy && total && removeTakes.state;
}

- (NSArray *)keptRanges:(NSIndexSet *)set {
    NSArray *rows=self.textRows;
    double a=[rows[set.firstIndex][@"start"] doubleValue],b=[rows[set.lastIndex][@"end"] doubleValue];
    NSMutableArray *drop=[NSMutableArray array],*parts=[NSMutableArray array];
    if(removeTakes.state){
        if(!takeMatches)takeMatches=BCTakes(rows);
        for(NSDictionary *match in takeMatches){
            NSUInteger i=[match[@"first"] unsignedIntegerValue],j=[match[@"next"] unsignedIntegerValue],end=[match[@"through"] unsignedIntegerValue];
            if([protectedTakes containsObject:@(i)] || ![set containsIndexesInRange:NSMakeRange(i,end-i+1)])continue;
            double l=[rows[i][@"start"] doubleValue],h=[rows[j][@"start"] doubleValue];
            if(h-l>.04)[drop addObject:@[@(l),@(h)]];
        }
    }
    if(removeFiller.state)for(NSUInteger i=set.firstIndex;i<=set.lastIndex;i++){
        NSDictionary *r=rows[i];
        if([r[@"filler"] boolValue] && BCIsFiller(r[@"text"]))[drop addObject:@[r[@"start"],r[@"end"]]];
    }
    if(removeQuiet.state)for(NSArray *span in quietBySource[self.textKey]){
        double l=MAX(a,[span[0] doubleValue]),h=MIN(b,[span[1] doubleValue]);
        if(h-l>=.7)[drop addObject:@[@(l+.12),@(h-.12)]];
    }
    [drop sortUsingComparator:^NSComparisonResult(NSArray *x,NSArray *y){return [x[0] compare:y[0]];}];
    double cursor=a;
    for(NSArray *range in drop){
        double stop=[range[0] doubleValue];
        if(stop-cursor>=.04)[parts addObject:@{@"inicio":@(cursor-a),@"fin":@(stop-a)}];
        cursor=MAX(cursor,[range[1] doubleValue]);
    }
    if(b-cursor>=.04)[parts addObject:@{@"inicio":@(cursor-a),@"fin":@(b-a)}];
    return parts.copy;
}
- (double)editedTime:(double)t parts:(NSArray *)parts {
    double sum=0;
    for(NSDictionary *p in parts){
        double a=[p[@"inicio"] doubleValue],b=[p[@"fin"] doubleValue];
        if(t<=a)break;
        sum+=MIN(b,t)-a;
    }
    return sum;
}

- (void)refreshSelection {
    [self textControls];
    NSIndexSet *set=paragraphs.selectedRowIndexes;
    NSArray *rows=self.textRows;
    [self refreshTakes:set];
    if(!set.count || set.lastIndex>=rows.count)return;
    double a=[rows[set.firstIndex][@"start"] doubleValue],b=[rows[set.lastIndex][@"end"] doubleValue];
    if(removeTakes.state || removeQuiet.state || removeFiller.state){
        NSArray *parts=[self keptRanges:set];
        double d=[self editedTime:b-a parts:parts];
        if(!parts.count){applyText.enabled=playText.enabled=NO;transcriptInfo.stringValue=BCTr(@"La selección quedaría vacía. Amplía el tramo o desmarca la limpieza.");return;}
        transcriptInfo.stringValue=[NSString stringWithFormat:BCTr(@"Original %.2f s · Resultado %.2f s · Recorte %.2f s. Desmarca para restaurar."),b-a,d,b-a-d];return;
    }
    transcriptInfo.stringValue=[NSString stringWithFormat:BCTr(@"Selección · %@ — %@ · %.1f s"),clockText(a),clockText(b),b-a];
}
- (void)findText:(NSControl *)sender {
    NSString *q=[searchText.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSArray *rows=self.textRows;NSInteger n=rows.count;
    if(!q.length || !n || q.length>2048)return;
    NSInteger step=sender.tag<0?-1:1;
    NSInteger i=paragraphs.selectedRow<0?(step<0?0:-1):paragraphs.selectedRow;
    for(NSInteger j=0;j<n;j++){
        i=(i+step+n)%n;
        NSString *lineText=rows[i][@"text"];
        NSMutableString *candidate=[lineText mutableCopy];
        NSInteger end=i;
        while(end+1<n && candidate.length<lineText.length+q.length-1)
            [candidate appendFormat:@" %@",rows[++end][@"text"]];
        NSRange found=[candidate rangeOfString:q options:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch];
        if(found.location<lineText.length){
            NSUInteger length=lineText.length;end=i;
            while(length<NSMaxRange(found) && end+1<n)length+=1+[rows[++end][@"text"] length];
            [paragraphs selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(i,end-i+1)] byExtendingSelection:NO];
            [paragraphs scrollRowToVisible:i];[self refreshSelection];return;
        }
    }
    [paragraphs deselectAll:nil];transcriptInfo.stringValue=BCTr(@"Sin coincidencias.");
}
- (NSString *)textDocument:(BOOL)srt {
    NSArray *files=lanes[self.textKey];
    double origin=[files.firstObject[@"start"] doubleValue];
    double end=[files.lastObject[@"start"] doubleValue]+[files.lastObject[@"duration"] doubleValue];
    return [self documentRows:[self outputRows:self.textRows origin:origin ranges:@[@{@"inicio":@0,@"fin":@(end-origin)}]] srt:srt];
}
- (NSString *)documentRows:(NSArray *)rows srt:(BOOL)srt {
    NSMutableString *doc=[NSMutableString string];NSInteger number=0;
    for(NSDictionary *r in rows){
        if(![[r[@"text"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] length])continue;
        NSString *a=clockText([r[@"start"] doubleValue]),*b=clockText([r[@"end"] doubleValue]);
        if(srt)[doc appendFormat:@"%ld\n%@ --> %@\n%@\n\n",(long)++number,[a stringByReplacingOccurrencesOfString:@"." withString:@","],[b stringByReplacingOccurrencesOfString:@"." withString:@","],r[@"text"]];
        else [doc appendFormat:@"[%@] %@\n",a,r[@"text"]];
    }
    return doc;
}
- (void)writeText:(id)sender {
    if(busy || !self.textRows.count || isLive())return;
    [transcriptPanel makeFirstResponder:nil];
    BOOL srt=sender==saveSRT;
    NSString *document=nil;
    NSIndexSet *set=paragraphs.selectedRowIndexes;
    if(set.count && set.lastIndex<self.textRows.count && set.lastIndex-set.firstIndex+1==set.count){
        NSAlert *choice=[NSAlert new];choice.messageText=BCTr(@"¿Qué tiempos quieres guardar?");
        [choice addButtonWithTitle:BCTr(@"Selección editada")];[choice addButtonWithTitle:BCTr(@"Grabación completa")];[choice addButtonWithTitle:BCTr(@"Cancelar")];
        NSInteger result=[choice runModal];
        if(result==NSAlertFirstButtonReturn){
            double origin=[self.textRows[set.firstIndex][@"start"] doubleValue];
            document=[self documentRows:[self outputRows:[self.textRows subarrayWithRange:NSMakeRange(set.firstIndex,set.count)] origin:origin ranges:[self keptRanges:set]] srt:srt];
            if(!document.length){transcriptInfo.stringValue=BCTr(@"No quedan frases en el montaje.");return;}
        }else if(result!=NSAlertSecondButtonReturn)return;
    }
    if(!document)document=[self textDocument:srt];
    NSSavePanel *p=NSSavePanel.savePanel;
    p.nameFieldStringValue=[[[self textKey] stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByAppendingPathExtension:srt?@"srt":@"txt"];
    p.allowedContentTypes=@[[UTType typeWithFilenameExtension:srt?@"srt":@"txt"]?:UTTypePlainText];
    if([p runModal]!=NSModalResponseOK || isLive())return;
    NSError *error=nil;
    if(![document writeToURL:p.URL atomically:YES encoding:NSUTF8StringEncoding error:&error])transcriptInfo.stringValue=error.localizedDescription;
    else transcriptInfo.stringValue=p.URL.lastPathComponent;
}
- (void)useText:(id)sender {
    if(busy || isLive())return;
    [transcriptPanel makeFirstResponder:nil];
    NSIndexSet *set=paragraphs.selectedRowIndexes;
    NSArray *rows=self.textRows;
    [self refreshTakes:set];
    if(!set.count || set.lastIndex>=rows.count)return;
    if(set.lastIndex-set.firstIndex+1!=set.count){
        transcriptInfo.stringValue=BCTr(@"Selecciona frases consecutivas con Mayúsculas.");return;
    }
    double a=[rows[set.firstIndex][@"start"] doubleValue],b=[rows[set.lastIndex][@"end"] doubleValue];
    if(b-a<.04)return;
    NSArray *pieces=[self keptRanges:set];
    if(!pieces.count)return;
    double duration=[self editedTime:b-a parts:pieces];
    [self resetPlayer];[self resetCaptions];
    begin.stringValue=clockText(a);finish.stringValue=clockText(b);
    if(duration<b-a-.0001)cleanParts=pieces;
    if(duration<=90.001){
        captions=[[self outputRows:[rows subarrayWithRange:NSMakeRange(set.firstIndex,set.count)] origin:a ranges:pieces] mutableCopy];
        for(NSDictionary *r in captions)[cue addItemWithTitle:clockText([r[@"start"] doubleValue])];
        captionOn.state=NSControlStateValueOn;[self chooseCue:nil];
    }
    [self projectChanged];[self update];[transcriptPanel orderOut:nil];[panel makeKeyAndOrderFront:nil];
    status.stringValue=duration>90.001?BCTr(@"Tramo cargado sin subtítulos. Para incrustarlos, elige hasta 90 s."):BCTr(@"Tramo cargado. Revisa los cortes antes de exportar.");
    if(sender==playText)[self play:nil];
}
- (void)showTranscript:(id)sender {
    if(isLive() || busy || !self.textKey.length)return;
    if(!transcriptPanel)[self buildTranscript];
    NSString *key=self.textKey;
    transcriptPanel.title=[NSString stringWithFormat:BCTr(@"Transcripción completa · %@"),key];
    BOOL same=self.textRows.count && [lastTranscriptKey isEqual:key];
    lastTranscriptKey=key;
    if(!same){takeMatches=nil;protectedTakes=[NSMutableSet set];removeTakes.state=0;[paragraphs deselectAll:nil];searchText.stringValue=@"";removeQuiet.state=removeFiller.state=NSControlStateValueOff;}
    transcriptInfo.stringValue=@"";
    [paragraphs reloadData];[self textControls];[self refreshTakes:paragraphs.selectedRowIndexes];[self scanMoments];
    [transcriptPanel makeKeyAndOrderFront:nil];
    if(same && paragraphs.numberOfSelectedRows){[self refreshSelection];return;}
    if(self.textRows.count){transcriptInfo.stringValue=BCTr(@"Selecciona una frase o varias seguidas para crear un clip.");return;}
    searchText.stringValue=@"";[paragraphs deselectAll:nil];
    NSArray *files=lanes[key];NSString *base=folder;
    double lo=[files.firstObject[@"start"] doubleValue],hi=[files.lastObject[@"start"] doubleValue]+[files.lastObject[@"duration"] doubleValue];
    if(!isfinite(lo)|| !isfinite(hi)||lo<0||hi<=lo){transcriptInfo.stringValue=BCInvalidClipMedia();return;}
    [self resetPlayer];[self revokeShort];busy=transcribing=YES;NSUInteger token=++serial;
    BCClipSpeech *worker=[BCClipSpeech new];speech=worker;worker.fullText=YES;
    transcriptInfo.stringValue=status.stringValue=BCTr(@"Transcribiendo la fuente completa en este Mac…");[self update];
    watch=[NSTimer scheduledTimerWithTimeInterval:.2 repeats:YES block:^(NSTimer *timer){if(self->isLive())[self stop:nil];}];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{@autoreleasepool{
        NSMutableArray *rows=[NSMutableArray array];
        NSMutableArray *pauses=[NSMutableArray array];
        NSString *failure=nil;
        double cursor=lo,window=60;
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
        if(getenv("QA_TRANSCRIPT_SHORT_WINDOWS"))window=4;
#endif
        while(cursor<hi-.001 && !worker.cancelled){@autoreleasepool{
            double end=MIN(hi,cursor+window);
            if(hi-end<.5)end=hi;
            NSString *reason=nil;
            AVComposition *mix=assemble(@{@"folder":base,@"files":files,@"in":@(cursor),@"out":@(end)},&reason);
            worker.trimAtPause=end<hi;
            NSArray *part=mix?[worker recognize:mix error:&reason]:nil;
            if(!part || worker.processed<=0){failure=reason?:BCInvalidClipMedia();break;}
            for(NSArray *span in worker.quiet){
                double l=cursor+[span[0] doubleValue],h=cursor+MIN(worker.processed,[span[1] doubleValue]);
                if(h<=l)continue;
                if(pauses.count && l<=[pauses.lastObject[1] doubleValue]+.001){l=[pauses.lastObject[0] doubleValue];[pauses removeLastObject];}
                [pauses addObject:@[@(l),@(h)]];
            }
            for(NSDictionary *r in part){
                double a=cursor+[r[@"start"] doubleValue],b=MIN(end,cursor+[r[@"end"] doubleValue]);
                if(b-a>=.001)[rows addObject:@{@"start":@(a),@"end":@(b),@"filler":r[@"filler"]?:@NO,@"text":r[@"text"]}];
            }
            cursor=worker.trimAtPause?MIN(end,cursor+worker.processed):end;
            double progress=(cursor-lo)/(hi-lo);
            dispatch_async(dispatch_get_main_queue(),^{
                if(token==self->serial)self->transcriptInfo.stringValue=self->status.stringValue=[NSString stringWithFormat:BCTr(@"Transcribiendo · %.0f %%"),progress*100];
            });
        }}
        [worker cancel];
        dispatch_async(dispatch_get_main_queue(),^{
            if(token!=self->serial)return;
            self->transcribing=NO;[self stop:nil];
            if(self->isLive())return;
            if(failure || !rows.count){
                self->transcriptInfo.stringValue=self->status.stringValue=failure?:BCTr(@"No se detectó voz. Comprueba el audio.");return;
            }
            self->quietBySource[key]=pauses;self->transcripts[key]=rows;self->takeMatches=nil;[self projectChanged];
            [self->paragraphs reloadData];[self textControls];[self scanMoments];
            self->transcriptInfo.stringValue=self->status.stringValue=BCTr(@"Selecciona una frase o varias seguidas para crear un clip.");
        });
    }});
}

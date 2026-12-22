// Local editor state only. No playback, export destinations or MCP permissions.
static NSString *BCProjectRoot(void){
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Boig Caster Pro/ClipProjects"];
}
static NSString *BCProjectDigest(NSData *data){
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes,(CC_LONG)data.length,hash);
    NSMutableString *hex=[NSMutableString string];
    for(int i=0;i<CC_SHA256_DIGEST_LENGTH;i++)[hex appendFormat:@"%02x",hash[i]];
    return hex;
}
static NSData *BCProjectData(id object){
    return [NSPropertyListSerialization dataWithPropertyList:object format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
}
static NSDictionary *BCProjectRead(NSString *file){
    NSData *blob=[NSData dataWithContentsOfFile:file];
    if(blob.length<=64)return nil;
    NSData *data=[blob subdataWithRange:NSMakeRange(64,blob.length-64)];
    if(![[BCProjectDigest(data) dataUsingEncoding:NSUTF8StringEncoding] isEqual:[blob subdataWithRange:NSMakeRange(0,64)]])return nil;
    id doc=[NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL];
    return [doc isKindOfClass:NSDictionary.class]?doc:nil;
}
static BOOL BCProjectWrite(NSDictionary *doc,NSString *file){
    NSFileManager *fm=NSFileManager.defaultManager;
    if(![fm createDirectoryAtPath:BCProjectRoot() withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:NULL])return NO;
    NSData *data=BCProjectData(doc);
    if(!data)return NO;
    NSMutableData *blob=[[BCProjectDigest(data) dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [blob appendData:data];
    if(BCProjectRead(file)){
        NSData *old=[NSData dataWithContentsOfFile:file];
        if(![old writeToFile:[file stringByAppendingString:@".bak"] atomically:YES])return NO;
    }
    if(![blob writeToFile:file atomically:YES])return NO;
    [doc[@"origin"] writeToFile:[BCProjectRoot() stringByAppendingPathComponent:@"last"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    return YES;
}
- (NSString *)projectIdentifier {
    NSMutableArray *paths=[NSMutableArray arrayWithObject:loaded];
    for(NSString *key in [keys sortedArrayUsingSelector:@selector(compare:)])
        for(NSDictionary *f in lanes[key])[paths addObject:[folder stringByAppendingPathComponent:f[@"file"]]];
    NSMutableArray *identity=[NSMutableArray array];
    for(NSString *path in paths){
        NSDictionary *attributes=[NSFileManager.defaultManager attributesOfItemAtPath:path.stringByResolvingSymlinksInPath error:NULL];
        if(!attributes.fileModificationDate || ![attributes.fileType isEqual:NSFileTypeRegular])return nil;
        [identity addObject:@[path,@(attributes.fileSize),attributes.fileModificationDate]];
    }
    return [BCProjectRoot() stringByAppendingPathComponent:[BCProjectDigest(BCProjectData(identity)) stringByAppendingPathExtension:@"bcproj"]];
}
- (void)projectChanged {
    if(restoring || !projectFile)return;
    dirty=YES;
    panel.subtitle=BCTr(@"Guardando proyecto…");
    if(!projectTimer)projectTimer=[NSTimer scheduledTimerWithTimeInterval:.55 repeats:NO block:^(NSTimer *timer){[self saveProject:NO];}];
}
- (NSDictionary *)projectSnapshot {
    NSMutableDictionary *texts=[NSMutableDictionary dictionary];
    for(NSString *key in transcripts)texts[key]=[transcripts[key] copy];
    NSMutableArray *queue=[NSMutableArray array];
    for(NSDictionary *clip in batch){
        NSMutableDictionary *item=clip.mutableCopy;
        NSString *key=laneName([clip[@"files"] firstObject][@"file"]);
        if(!lanes[key])return nil;
        item[@"source"]=key;[item removeObjectsForKeys:@[@"folder",@"files"]];[queue addObject:item];
    }
    NSMutableArray *selection=[NSMutableArray array];
    [paragraphs.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger i,BOOL *stop){[selection addObject:@(i)];}];
    return @{@"version":@1,@"origin":loaded,@"source":self.textKey,@"marker":@(marks.indexOfSelectedItem),
        @"length":@(lengths.selectedItem.tag),@"begin":begin.stringValue,@"finish":finish.stringValue,
        @"portrait":@(portrait.state),@"x":@(horizontal.doubleValue),@"y":@(vertical.doubleValue),@"zoom":@(zoom.doubleValue),
        @"subtitles":captions.copy?:@[],@"cue":@(cue.indexOfSelectedItem),@"include":@(captionOn.state),
        @"cleanup":cleanParts?:@[],@"faces":facePath?:@[],@"texts":texts,@"youtube":chapterDrafts.copy?:@{},@"quiet":quietBySource.copy,
        @"textSource":lastTranscriptKey?:@"",@"selection":selection,@"trim":@(removeQuiet.state),@"fillers":@(removeFiller.state),@"takes":@(removeTakes.state),@"protected":protectedTakes.allObjects?:@[],
        @"batch":queue};
}
- (BOOL)saveProject:(BOOL)wait {
    [projectTimer invalidate];projectTimer=nil;
    if(dirty && projectFile){
        NSString *file=projectFile;
        NSDictionary *doc=[self projectSnapshot];
        NSUInteger token=++writeRevision;
        dirty=NO;
        dispatch_async(projectIO,^{
            BOOL ok=doc && BCProjectWrite(doc,file);
            self->writeFailed=!ok; // Read synchronously only after draining this queue.
            dispatch_async(dispatch_get_main_queue(),^{
                if(token!=self->writeRevision || self->dirty)return;
                self->dirty=!ok;
                self->panel.subtitle=ok?BCTr(@"Proyecto guardado"):BCTr(@"Error de guardado. Comprueba el espacio disponible.");
            });
        });
    }
    if(wait && projectIO){
        dispatch_sync(projectIO,^{});
        if(writeFailed){dirty=YES;panel.subtitle=BCTr(@"Error de guardado. Comprueba el espacio disponible.");return NO;}
    }
    return YES;
}
- (void)finishProject:(NSNotification *)note {
    [transcriptPanel makeFirstResponder:nil];[panel makeFirstResponder:nil];[self saveProject:YES];
}
- (void)recoverProject {
    projectFile=[self projectIdentifier];
    if(!projectFile){panel.subtitle=BCTr(@"Faltan archivos. Vuelve a abrir la grabación al conectar el disco.");return;}
    NSDictionary *doc=BCProjectRead(projectFile);
    BOOL fallback=!doc;
    if(!doc)doc=BCProjectRead([projectFile stringByAppendingString:@".bak"]);
    if(!doc){
        if([NSFileManager.defaultManager fileExistsAtPath:projectFile]){
            projectFile=nil;panel.subtitle=BCTr(@"Proyecto dañado. Guardado automático desactivado.");
        }else panel.subtitle=BCTr(@"Guardado automático activo");
        return;
    }
    if(![doc[@"version"] isEqual:@1] || ![doc[@"origin"] isEqual:loaded] || !lanes[doc[@"source"]]){
        projectFile=nil;panel.subtitle=BCTr(@"Proyecto incompatible. Guardado automático desactivado.");return;
    }
    [sources selectItemAtIndex:[keys indexOfObject:doc[@"source"]]];
    NSInteger m=[doc[@"marker"] integerValue];
    if(m>=0 && m<markers.count)[marks selectItemAtIndex:m];
    [lengths selectItemWithTag:[doc[@"length"] integerValue]];[self rangeChanged:nil];
    begin.stringValue=doc[@"begin"];finish.stringValue=doc[@"finish"];
    portrait.state=[doc[@"portrait"] integerValue];horizontal.doubleValue=[doc[@"x"] doubleValue];
    vertical.doubleValue=[doc[@"y"] doubleValue];zoom.doubleValue=[doc[@"zoom"] doubleValue];
    if([doc[@"cleanup"] count])cleanParts=doc[@"cleanup"];
    if([doc[@"faces"] count])facePath=doc[@"faces"];
    captions=[doc[@"subtitles"] mutableCopy];
    for(NSDictionary *row in captions)[cue addItemWithTitle:clockText([row[@"start"] doubleValue])];
    NSInteger pos=[doc[@"cue"] integerValue];
    if(pos>=0 && pos<cue.numberOfItems)[cue selectItemAtIndex:pos];
    captionOn.state=[doc[@"include"] integerValue];[self chooseCue:nil];
    if([doc[@"youtube"] isKindOfClass:NSDictionary.class])[chapterDrafts addEntriesFromDictionary:doc[@"youtube"]];
    for(NSString *key in doc[@"texts"])transcripts[key]=[doc[@"texts"][key] mutableCopy];
    quietBySource=[doc[@"quiet"] mutableCopy];
    lastTranscriptKey=doc[@"textSource"];
    if(self.textRows.count && [lastTranscriptKey isEqual:self.textKey]){
        if(!transcriptPanel)[self buildTranscript];
        [paragraphs reloadData];
        removeTakes.state=[doc[@"takes"] integerValue];protectedTakes=[NSMutableSet setWithArray:doc[@"protected"]?:@[]];
        removeQuiet.state=[doc[@"trim"] integerValue];removeFiller.state=[doc[@"fillers"] integerValue];
        NSMutableIndexSet *set=[NSMutableIndexSet indexSet];
        for(NSNumber *i in doc[@"selection"])if(i.unsignedIntegerValue<self.textRows.count)[set addIndex:i.unsignedIntegerValue];
        [paragraphs selectRowIndexes:set byExtendingSelection:NO];
    }
    for(NSDictionary *saved in doc[@"batch"]){
        NSMutableDictionary *c=saved.mutableCopy;
        if(!lanes[c[@"source"]])continue;
        c[@"files"]=lanes[c[@"source"]];c[@"folder"]=folder;[batch addObject:c.copy];
    }
    [self update];
    panel.subtitle=fallback?BCTr(@"Proyecto recuperado de la copia anterior"):BCTr(@"Proyecto recuperado");
    status.stringValue=BCTr(@"Revisa la edición y el lote antes de exportar.");
}

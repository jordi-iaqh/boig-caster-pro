@interface BCVoice (MemoryQA)
- (void)watchdog;
@end
@interface BCAssistant (MemoryQA)
- (void)watchdog;
@end
static BOOL waitForAI(BOOL (^check)(void)) {
    double end=CACurrentMediaTime()+75;
    while(!check() && CACurrentMediaTime()<end) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
    return check();
}
static int memoryQA(NSString *home) {
    if (!getenv("BC_AI_NO_SHARED")) return 170;
    NSUserDefaults *ud=NSUserDefaults.standardUserDefaults;
    NSDictionary *original=[ud volatileDomainForName:NSArgumentDomain];
    void (^setDelay)(NSInteger)=^(NSInteger delay){
        NSMutableDictionary *args=[original mutableCopy];
        args[@"BCAIIdleMinutes"]=@(delay);
        [ud removeVolatileDomainForName:NSArgumentDomain];
        [ud setVolatileDomain:args forName:NSArgumentDomain];
    };
    setDelay(1);
    BCAssistant *a=BCAssistant.shared; BCVoice *v=BCVoice.shared;
    NSData *wav=[NSData dataWithContentsOfFile:[home stringByAppendingPathComponent:@"test.wav"]];
    if(!wav || [a valueForKey:@"ownedServer"] || [v valueForKey:@"ownedServer"])return 171;
    @try {
        [BCAIModels.shared showWindow];
        NSPanel *panel=[BCAIModels.shared valueForKey:@"panel"];
        NSPopUpButton *menu=nil;
        for(NSView *view in panel.contentView.subviews)if([view isKindOfClass:NSPopUpButton.class])menu=(id)view;
        if(menu.numberOfItems!=5 || menu.selectedItem.tag!=1)return 172;
        fprintf(stderr,"MEM %s / %s\n",menu.titleOfSelectedItem.UTF8String,menu.lastItem.title.UTF8String);
        [panel orderOut:nil];
        for(int pass=0;pass<2;pass++){
            __block BOOL done=NO,ok=NO;
            [v transcribeWAV:wav done:^(NSString *t,NSString *e){ok=t.length>0 && !e;done=YES;}];
            if(!waitForAI(^BOOL{return done;}) || !ok)return 173;
            NSTask *voice=[v valueForKey:@"ownedServer"];
            if(!voice.running || [a valueForKey:@"ownedServer"])return 174;
            done=NO;ok=NO;
            [a askSystem:@"Return JSON." user:@"Return the word OK in the field result." schema:@{@"type":@"object",@"properties":@{@"result":@{@"type":@"string"}},@"required":@[@"result"]} keyOrder:nil maxTokens:40 completion:^(NSDictionary *j,NSString *e){ok=j[@"result"]!=nil && !e;done=YES;}];
            if(!waitForAI(^BOOL{return done;}) || !ok)return 175;
            NSTask *llm=[a valueForKey:@"ownedServer"];
            if(!llm.running)return 176;
            setDelay(0);
            for(id x in @[a,v]){[x setValue:@(CACurrentMediaTime()-65) forKey:@"lastUse"];[x watchdog];}
            if(!voice.running || !llm.running)return 177;
            setDelay(1);
            [a setValue:@YES forKey:@"busy"];[a watchdog];[v watchdog];
            if(!llm.running || !waitForAI(^BOOL{return !voice.running;}))return 178;
            [a setValue:@NO forKey:@"busy"];[a watchdog];
            if(!waitForAI(^BOOL{return !llm.running;}))return 179;
            fprintf(stderr,"MEM pass=%d voice=%d llm=%d idle OK\n",pass,voice.processIdentifier,llm.processIdentifier);
        }
        setDelay(0);[BCAIModels prepareIfPinned];
        if(!waitForAI(^BOOL{return [[a valueForKey:@"ownedServer"] isRunning] && [[v valueForKey:@"ownedServer"] isRunning] && ![[a valueForKey:@"preparing"] boolValue] && ![[v valueForKey:@"preparing"] boolValue];}))return 180;
        fprintf(stderr,"MEM preload OK\n");
    } @finally {[a shutdown];[v shutdown];[ud removeVolatileDomainForName:NSArgumentDomain];[ud setVolatileDomain:original forName:NSArgumentDomain];}
    return 0;
}

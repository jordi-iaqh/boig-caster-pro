#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
#define REQUIRE_POD(x) do{if(!(x)){fprintf(stderr,"PODCAST FAIL %d %s\n",__LINE__,status.stringValue.UTF8String);return 170;}}while(0)
+ (int)quickTest {
    [self show];
    return [pod runTest];
}
- (int)runTest {
    MREngine *e=MREngine.shared;
    MRInput *a=e.programInput;
    MRInput *b=[e addInputKind:MRInputKindVideoFile title:@"Second" settings:@{@"local_file":[NSHomeDirectory() stringByAppendingPathComponent:@"signal.mp4"],@"looping":@YES}];
    MRInput *w=[e addInputKind:MRInputKindColour title:@"Wide" settings:@{@"color":@(0xff008888u)}];
    MRInput *viewB=[e addInputKind:MRInputKindColour title:@"Camera B" settings:@{@"color":@(0xff0066ffu)}];
    REQUIRE_POD(a && b && viewB && w && !running && [panel.title isEqual:BCUsesEnglish()?@"Auto Podcast":@"Podcast automático"]);
    [e setMuted:NO input:a];[e setMuted:NO input:b];
    [e setVolume:1 input:a];[e setVolume:1 input:b];
    [e cutTo:w];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.5]];
    [self reload:nil];
    void (^selectInput)(NSPopUpButton *,MRInput *)=^(NSPopUpButton *m,MRInput *v){
        for(NSMenuItem *item in m.itemArray)if(item.representedObject && [self->refs objectForKey:item.representedObject]==v)[m selectItem:item];
    };
    selectInput(mic[0],a);selectInput(mic[1],a);
    selectInput(shot[0],a);selectInput(shot[1],viewB);selectInput(generalShot,w);
    [self arm:start];REQUIRE_POD(!running);
    selectInput(mic[1],b);
    injected=YES;
    __block double t=100;
    void (^feed)(int,float,float)=^(int n,float x,float y){
        testLevels[0]=x;testLevels[1]=y;
        for(int i=0;i<n;i++){t+=.1;[BCPodcast tick:t];}
    };
    [self arm:trial];feed(10,-12,-50);REQUIRE_POD(running && !onAir && shown==0 && e.programInput==w);
    [self arm:start];feed(3,-9,-50);REQUIRE_POD(onAir && e.programInput==w);
    feed(8,-12,-45);REQUIRE_POD(e.programInput==a);
    feed(8,-50,-15);REQUIRE_POD(e.programInput==a);
    feed(16,-50,-15);REQUIRE_POD(e.programInput==viewB);
    feed(24,-19,-17);REQUIRE_POD(e.programInput==w);
    [e setMuted:YES input:b];feed(24,-23,-4);REQUIRE_POD(e.programInput==a);
    feed(28,-70,-70);REQUIRE_POD(e.programInput==a);
    feed(6,-70,-70);REQUIRE_POD(e.programInput==w);
    [e cutTo:w];feed(25,-10,-40);REQUIRE_POD(!running && e.programInput==w);
    [generalShot selectItemAtIndex:0];[self arm:start];feed(10,-18,-50);feed(40,-90,-90);
    REQUIRE_POD(e.programInput==a && onAir);
    [e cutTo:viewB];feed(10,-10,-40);REQUIRE_POD(!running && e.programInput==viewB);
    [self arm:start];[panel close];REQUIRE_POD(!running && !onAir);
    fprintf(stderr,"PODCAST OK %s\n",panel.title.UTF8String);
    return 0;
}
#undef REQUIRE_POD
#endif

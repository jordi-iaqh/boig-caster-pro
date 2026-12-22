#import "../src/RecordingPlan.h"
#import "../src/Portrait.h"
#import <graphics/vec4.h>
#define PLAN_ASSERT(x) do {if(!(x)){fprintf(stderr,"PLAN FAIL %d\n",__LINE__);exit(114);}}while(0)
static uint32_t planPixel(MREngine *e,BOOL program){
    uint32_t pixel=0;
    obs_enter_graphics();
    gs_texrender_t *tr=gs_texrender_create(GS_BGRA,GS_ZS_NONE);
    if(gs_texrender_begin(tr,160,90)){
        struct vec4 bg;vec4_set(&bg,0,0,0,1);
        gs_clear(GS_CLEAR_COLOR,&bg,0,0);gs_ortho(0,1920,0,1080,-100,100);
        if(program)obs_canvas_render(e.programCanvas);else [e renderPreview];
        gs_texrender_end(tr);
        gs_stagesurf_t *st=gs_stagesurface_create(160,90,GS_BGRA);
        gs_stage_texture(st,gs_texrender_get_texture(tr));
        uint8_t *data;uint32_t stride;
        if(gs_stagesurface_map(st,&data,&stride)){
            memcpy(&pixel,data+stride*45+80*4,4);
            gs_stagesurface_unmap(st);
        }
        gs_stagesurface_destroy(st);
    }
    gs_texrender_destroy(tr);obs_leave_graphics();return pixel;
}
static void planSelect(NSPopUpButton *menu,NSInteger n){
    PLAN_ASSERT(menu && menu.enabled);
    [menu selectItemAtIndex:n];[menu sendAction:menu.action to:menu.target];
}
static void planVerify(NSWindowController *controller,MRInput *base,MRInput *clip){
    MREngine *e=MREngine.shared;
    PLAN_ASSERT(![MREngine.generalSettings[@"followOverlays"] boolValue] && !e.compactOverlays);
    NSMutableDictionary *settings=[MREngine.generalSettings mutableCopy];
    settings[@"overlayCount"]=@4;
    PLAN_ASSERT([MREngine saveGeneralSettings:settings]);
    MRInput *layer=[e addInputKind:MRInputKindColour title:@"QA layer" settings:@{@"color":@(0xff0000ff)}];
    MRInput *other=[e addInputKind:MRInputKindColour title:@"QA background" settings:@{@"color":@(0xffff0000)}];
    PLAN_ASSERT(layer && other);
    [e cutTo:base];[e setPreview:other];
    ((void(*)(id,SEL))objc_msgSend)(controller,NSSelectorFromString(@"rebuildInputs"));
    NSArray *tiles=[controller valueForKey:@"tiles"];
    id tile=nil;for(id t in tiles)if([t valueForKey:@"input"]==layer)tile=t;
    NSArray *buttons=[tile valueForKey:@"ovlButtons"];
    PLAN_ASSERT(buttons.count==8 && [buttons[7] isHidden]);
    void (^right)(id,NSEvent *)=[buttons[1] valueForKey:@"rightHandler"];
    void (^left)(id)=[buttons[1] valueForKey:@"handler"];
    PLAN_ASSERT(right && left);
    uint32_t clean=planPixel(e,NO),pgm=planPixel(e,YES);
    right(buttons[1],nil);
    uint32_t drawn=planPixel(e,NO);
    fprintf(stderr,"PIXELS %x %x %x %x\n",clean,drawn,pgm,planPixel(e,YES));
    PLAN_ASSERT(clean && drawn && pgm && clean!=drawn && planPixel(e,YES)==pgm && ![e overlayInput:2]);
    right(buttons[1],nil);
    PLAN_ASSERT(![e previewOverlay:2] && planPixel(e,NO)==clean);
    right(buttons[1],nil);[e cut];
    PLAN_ASSERT([e previewOverlay:2]==layer && ![e overlayInput:2]);
    [e fade];PLAN_ASSERT(![e overlayInput:2]);
    left(buttons[1]);PLAN_ASSERT([e overlayInput:2]==layer);
    ((void(*)(id,SEL))objc_msgSend)(tile,NSSelectorFromString(@"refresh"));
    PLAN_ASSERT([[buttons[1] valueForKey:@"dualTally"] boolValue]);
    left(buttons[1]);PLAN_ASSERT(![e overlayInput:2]);
    settings[@"followOverlays"]=@YES;PLAN_ASSERT([MREngine saveGeneralSettings:settings]);
    [e stageOverlay:8 input:base];PLAN_ASSERT(!e.compactOverlays);
    [e setPreview:other];[e cut];
    PLAN_ASSERT([e overlayInput:2]==layer && [e overlayInput:8]==base && ![e previewOverlay:2] && ![e previewOverlay:8] && !e.compactOverlays);
    [e toggleOverlay:8 input:base];PLAN_ASSERT(e.compactOverlays);
    [e stageOverlay:2 input:layer];[e stageOverlay:3 input:other];
    [e setPreview:base];[e fade];
    PLAN_ASSERT([e overlayInput:2]==layer && [e overlayInput:3]==other && ![e previewOverlay:3]);
    [e toggleOverlay:2 input:layer];[e toggleOverlay:3 input:other];
    [e stageOverlay:7 input:layer];[e removeInput:layer];PLAN_ASSERT(![e previewOverlay:7]);
    settings[@"followOverlays"]=@NO;settings[@"overlayCount"]=@8;
    settings[@"pgmFormat"]=@"H.264 / MP4";settings[@"waveMaster"]=@YES;
    PLAN_ASSERT([MREngine saveGeneralSettings:settings]);
    fprintf(stderr,"OVERLAYS OK\n");
    MRStudioSettings *multi=[[MRStudioSettings alloc] initWithInput:nil page:@"MultiCorder"];
    NSDictionary *fields=[multi valueForKey:@"fields"];
    NSString *prefix=[NSString stringWithFormat:@"iso.%ld.",(long)clip.number];
    MROutputEditor *rec=[[MROutputEditor alloc] initWithIndex:3];
    planSelect(fields[[prefix stringByAppendingString:@"mode"]],1);
    for(int n=1;n<=5;n++){
        planSelect([rec valueForKey:@"plan"],n);
        planSelect(fields[[prefix stringByAppendingString:@"plan"]],n);
        PLAN_ASSERT([[[rec valueForKey:@"format"] selectedItem].representedObject isEqual:BCPlanFormat(n)]);
        NSPopUpButton *fmt=fields[[@"fmt" stringByAppendingString:@(clip.number).stringValue]];
        PLAN_ASSERT([fmt.selectedItem.representedObject isEqual:BCPlanFormat(n)]);
        if(n!=5){
            NSPopUpButton *rate=fields[[prefix stringByAppendingString:@"rate"]],*v=fields[[prefix stringByAppendingString:@"verticalRate"]];
            PLAN_ASSERT([rate.selectedItem.representedObject isEqual:BCPlanRates(NO)[n]]);
            PLAN_ASSERT([v.selectedItem.representedObject isEqual:BCPlanRates(YES)[n]]);
            PLAN_ASSERT([BCRates()[[[rec valueForKey:@"fileRate"] indexOfSelectedItem]] isEqual:BCPlanRates(NO)[n]]);
        }
        fprintf(stderr,"PLAN %d %s\n",n,[BCPlanNames()[n] UTF8String]);
    }
    [e.multicorderInputs removeAllObjects];[e.multicorderInputs addObject:@(clip.number)];
    clip.isoOptions=@{@"mode":@"dual",@"rate":@6000,@"verticalRate":@4000};
    clip.isoFormat=@"H.264 / MP4";
    NSMutableDictionary *r=e.recordSettings.mutableCopy;
    r[@"format"]=clip.isoFormat;r[@"fileKbps"]=@6000;
    PLAN_ASSERT([e saveRecordSettings:r]);
    NSDictionary *estimate=BCStoragePlan(e);
    PLAN_ASSERT([estimate[@"files"] intValue]==3);
    PLAN_ASSERT(fabs([estimate[@"iso"] doubleValue]-5.7096)<.0001);
    PLAN_ASSERT(fabs([estimate[@"pgm"] doubleValue]-2.7864)<.0001);
    NSString *line=BCStorageText(estimate,90,5);
    PLAN_ASSERT([line containsString:@"10 h 00 min"]);
    PLAN_ASSERT([BCStorageText(estimate,4,5) containsString:@"0 h 00 min"]);
    settings[@"pgmFormat"]=@"Desactivado";PLAN_ASSERT([MREngine saveGeneralSettings:settings]);
    PLAN_ASSERT([BCStorageText(BCStoragePlan(e),90,5) containsString:@"REC + ISO"]);
    clip.isoFormat=@"WAV · solo audio";PLAN_ASSERT([BCStoragePlan(e)[@"files"] intValue]==2);
    PLAN_ASSERT(fabs(BCFileGB(@"ProRes 422 LT",0,1080,29.97)-46.9368)<.0001);
    fprintf(stderr,"STORAGE OK %s\n",line.UTF8String);
}
#undef PLAN_ASSERT

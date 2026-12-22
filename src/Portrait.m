#import "Portrait.h"
#import "BCLanguage.h"
NSArray *BCRates(void){return @[@0,@1000,@1500,@2000,@2500,@3000,@4000,@5000,@6000,@8000,@10000,@12000,@15000,@20000,@25000,@35000,@45000,@60000,@80000,@100000];}
NSArray *BCRateNames(void){
    NSMutableArray *a=[NSMutableArray array];
    for(NSNumber *n in BCRates()){
        double r=n.doubleValue/1000,gb=(r+.192)*.45;
        [a addObject:r?[NSString stringWithFormat:BCTr(@"%g Mb/s · %.2f GB/h · %.0f MB/15 min"),r,gb,gb*250]:BCTr(@"Automático")];
    }
    return a;
}
NSArray *BCProfiles(void){return @[@"auto",@"baseline",@"main",@"high"];}
NSArray *BCProfileNames(void){return @[BCTr(@"Automático"),@"Baseline",@"Main",@"High"];}
NSArray *BCModes(void){return @[@"wide",@"dual",@"portrait"];}
BOOL BCVerticalInput(MRInput *i){return i.kind==MRInputKindCamera || i.kind==MRInputKindVideoFile;}
static NSNumber *coord(id n,double def,double max){
    return [n isKindOfClass:NSNumber.class] && isfinite([n doubleValue]) ? @(fmin(max,fmax(max==1?0:1,[n doubleValue]))) : @(def);
}
NSDictionary *BCIsoOptions(NSDictionary *o){
    if(![o isKindOfClass:NSDictionary.class])o=@{};
    return @{@"mode":[BCModes() containsObject:o[@"mode"]]?o[@"mode"]:@"wide",
             @"rate":[BCRates() containsObject:o[@"rate"]]?o[@"rate"]:@0,
             @"verticalRate":[BCRates() containsObject:o[@"verticalRate"]]?o[@"verticalRate"]:@4000,
             @"profile":[BCProfiles() containsObject:o[@"profile"]]?o[@"profile"]:@"auto",
             @"x":coord(o[@"x"],.5,1),@"y":coord(o[@"y"],.5,1),@"zoom":coord(o[@"zoom"],1,3)};
}
static BOOL positionItem(obs_sceneitem_t *item,NSDictionary *o){
    obs_source_t *s=obs_sceneitem_get_source(item);
    double w=obs_source_get_width(s),h=obs_source_get_height(s);
    if(!w||!h)return NO;
    struct obs_transform_info t={0};
    obs_sceneitem_get_info2(item,&t);
    t.bounds_type=OBS_BOUNDS_NONE;t.alignment=OBS_ALIGN_TOP|OBS_ALIGN_LEFT;
    double scale=MAX(1080/w,1920/h)*[o[@"zoom"] doubleValue];
    t.scale.x=t.scale.y=scale;
    t.pos.x=(1080-w*scale)*[o[@"x"] doubleValue];
    t.pos.y=(1920-h*scale)*[o[@"y"] doubleValue];
    obs_sceneitem_set_info2(item,&t);
    return YES;
}
obs_source_t *BCPortraitSource(MRInput *i,NSDictionary *o){
    obs_data_t *d=obs_data_create();
    obs_data_set_bool(d,"custom_size",true);
    obs_data_set_int(d,"cx",1080);obs_data_set_int(d,"cy",1920);
    obs_source_t *scene=obs_source_create_private("scene","ISO 9x16",d);
    obs_data_release(d);
    if(!scene)return NULL;
    obs_source_load(scene);
    obs_sceneitem_t *item=obs_scene_add(obs_scene_from_source(scene),i.source);
    if(!item || !positionItem(item,o)){obs_source_release(scene);return NULL;}
    return scene;
}

@interface BCFraming : NSObject
@end
@implementation BCFraming {
    NSSlider *_x,*_y,*_zoom;
    NSTextField *_status;
    NSButton *_accept;
    MRInput *_input;
    MRVideoView *_view;
    obs_source_t *_scene;
    uint32_t _width,_height;
}
- (NSDictionary *)crop {
    return @{@"x":@(_x.doubleValue),@"y":@(_y.doubleValue),@"zoom":@(_zoom.doubleValue)};
}
- (void)refresh:(id)sender {
    uint32_t w=obs_source_get_width(_input.source), h=obs_source_get_height(_input.source);
    if([sender isKindOfClass:NSTimer.class] && w==_width && h==_height && _scene)return;
    _width=w;_height=h;
    if(!_scene){
        _scene=BCPortraitSource(_input,self.crop);
        if(_scene)[_view setCustomSource:_scene];
    }
    double scale=w&&h?MAX(1080./w,1920./h)*_zoom.doubleValue:0;
    _y.enabled=h*scale>1920.01;_x.enabled=w*scale>1080.01;
    _accept.enabled=_scene && w && h;
    if(!_accept.enabled){_status.stringValue=BCTr(@"Esperando señal…");return;}
    obs_sceneitem_t *item=obs_scene_find_source(obs_scene_from_source(_scene),obs_source_get_name(_input.source));
    if(item)positionItem(item,self.crop);
    _status.stringValue=[NSString stringWithFormat:BCTr(@"Recorte %.0f × %.0f → 1080 × 1920\nZoom %.2f× · %@"),1080/scale,1920/scale,_zoom.doubleValue,scale>1.001?BCTr(@"Ampliado"):BCTr(@"Sin ampliación")];
}
- (void)reset { _x.doubleValue=_y.doubleValue=.5;_zoom.doubleValue=1;[self refresh:nil]; }
- (void)accept { [NSApp stopModalWithCode:NSModalResponseOK]; }
- (void)cancel { [NSApp stopModalWithCode:NSModalResponseCancel]; }
- (NSDictionary *)edit:(MRInput *)i options:(NSDictionary *)options {
    _input=i;
    NSPanel *panel=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,610,510) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    panel.title=[@"MultiCorder · 9:16 · " stringByAppendingString:i.title];
    panel.releasedWhenClosed=NO;panel.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    _view=[[MRVideoView alloc] initWithFrame:NSMakeRect(16,46,252,448)];
    _view.portrait=YES;[_view setCustomSource:NULL];
    [panel.contentView addSubview:_view];
    MRVideoView *reference=[[MRVideoView alloc] initWithFrame:NSMakeRect(284,319,310,174)];
    reference.input=i;reference.mode=MRVideoViewInput;
    [panel.contentView addSubview:reference];
    NSArray *labels=@[BCTr(@"Izquierda ↔ derecha"),BCTr(@"Arriba ↔ abajo"),@"Zoom"];
    NSArray *keys=@[@"x",@"y",@"zoom"];
    for(int j=0;j<3;j++){
        NSTextField *label=[NSTextField labelWithString:labels[j]];
        label.frame=NSMakeRect(285,289-58*j,305,19);[panel.contentView addSubview:label];
        NSSlider *slider=[NSSlider sliderWithValue:[options[keys[j]] doubleValue] minValue:j==2?1:0 maxValue:j==2?3:1 target:self action:@selector(refresh:)];
        slider.continuous=YES;slider.frame=NSMakeRect(284,263-58*j,310,24);
        [panel.contentView addSubview:slider];
        if(j==0)_x=slider;else if(j==1)_y=slider;else _zoom=slider;
    }
    _status=[NSTextField wrappingLabelWithString:@""];
    _status.frame=NSMakeRect(286,89,310,47);[panel.contentView addSubview:_status];
    NSButton *reset=[NSButton buttonWithTitle:BCTr(@"Restablecer") target:self action:@selector(reset)];
    NSButton *cancel=[NSButton buttonWithTitle:BCTr(@"Cancelar") target:self action:@selector(cancel)];
    _accept=[NSButton buttonWithTitle:BCTr(@"Usar encuadre") target:self action:@selector(accept)];
    reset.frame=NSMakeRect(280,55,135,30);cancel.frame=NSMakeRect(319,10,115,32);_accept.frame=NSMakeRect(436,10,163,32);
    cancel.keyEquivalent=@"\033";_accept.keyEquivalent=@"\r";
    for(NSButton *b in @[reset,cancel,_accept])[panel.contentView addSubview:b];
    [panel center];
    [self refresh:nil];
    NSTimer *timer=[NSTimer timerWithTimeInterval:.25 target:self selector:@selector(refresh:) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSModalPanelRunLoopMode];
#ifdef BC_STRESS_TEST
    if([NSProcessInfo.processInfo.environment[@"QA_DUAL"] boolValue]){
        _view.measurePresentation=YES;
        NSTimer *test=[NSTimer timerWithTimeInterval:1.2 repeats:NO block:^(NSTimer *t){
            double x=self->_x.doubleValue; self->_x.doubleValue=1-x;[self refresh:nil];
            self->_x.doubleValue=x;[self refresh:nil];
            fprintf(stderr,"FRAMING %s %s %ld\n",self->_accept.title.UTF8String,self->_status.stringValue.UTF8String,(long)self->_view.previewFrames);
            if(self->_accept.enabled && self->_view.previewFrames>2)[self accept];else [self cancel];
        }];
        [NSRunLoop.mainRunLoop addTimer:test forMode:NSModalPanelRunLoopMode];
    }
#endif
    NSModalResponse result=[NSApp runModalForWindow:panel];
    [timer invalidate];[panel orderOut:nil];
    [_view removeFromSuperview];[reference removeFromSuperview];
    [_view setCustomSource:NULL];obs_source_release(_scene);_scene=NULL;
    [panel close];
    return result==NSModalResponseOK?self.crop:nil;
}
@end
NSDictionary *BCEditPortrait(MRInput *input, NSDictionary *options){
    return [[BCFraming new] edit:input options:BCIsoOptions(options)];
}

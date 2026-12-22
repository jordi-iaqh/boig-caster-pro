#import "BCLanguage.h"
#import "Grade.h"

@interface BCWheel : NSControl
@property NSPoint balance;
@end
@implementation BCWheel
+ (NSImage *)disc {
    static NSImage *disc;static dispatch_once_t once;
    dispatch_once(&once,^{
        int size=160;
        NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:size pixelsHigh:size bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:size*4 bitsPerPixel:32];
        unsigned char *pixels=rep.bitmapData;
        for(int y=0;y<size;y++) for(int x=0;x<size;x++){
            double dx=(x+.5)/80-1,dy=1-(y+.5)/80,r=hypot(dx,dy),h=atan2(dy,dx)/(2*M_PI);
            double angle=(h<0?h+1:h)*6,sat=MIN(1,r),alpha=MIN(1,MAX(0,(1-r)*80));
            unsigned char *dst=pixels+(y*size+x)*4;
            for(int ch=0;ch<3;ch++){
                double triangle=fabs(fmod(angle+6-2*ch,6)-3)-1;
                dst[ch]=lround(232*alpha*(1-sat+sat*fmax(0,fmin(1,triangle))));
            }
            dst[3]=lround(255*alpha);
        }
        disc=[[NSImage alloc] initWithSize:NSMakeSize(size,size)];[disc addRepresentation:rep];
    });return disc;
}
- (BOOL)isFlipped{return NO;}
- (void)drawRect:(NSRect)dirty {
    NSRect rect=NSInsetRect(self.bounds,6,6);[BCWheel.disc drawInRect:rect];
    NSPoint center=NSMakePoint(NSMidX(rect),NSMidY(rect));
    NSBezierPath *axes=[NSBezierPath new];[axes moveToPoint:NSMakePoint(NSMinX(rect),center.y)];[axes lineToPoint:NSMakePoint(NSMaxX(rect),center.y)];
    [axes moveToPoint:NSMakePoint(center.x,NSMinY(rect))];[axes lineToPoint:NSMakePoint(center.x,NSMaxY(rect))];[[NSColor colorWithWhite:.2 alpha:.5] setStroke];[axes stroke];
    NSPoint p=NSMakePoint(center.x+_balance.x*rect.size.width/2,center.y+_balance.y*rect.size.height/2);
    NSBezierPath *ring=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x-5,p.y-5,10,10)];
    [NSColor.blackColor setStroke];ring.lineWidth=4;[ring stroke];[NSColor.whiteColor setStroke];ring.lineWidth=2;[ring stroke];
}
- (void)mouseDragged:(NSEvent *)e {
    NSPoint p=[self convertPoint:e.locationInWindow fromView:nil];double r=self.bounds.size.width/2-6;
    double x=(p.x-NSMidX(self.bounds))/r,y=(p.y-NSMidY(self.bounds))/r,n=MAX(1,hypot(x,y));
    self.balance=NSMakePoint(x/n,y/n); self.needsDisplay=YES;[self sendAction:self.action to:self.target];
}
- (void)mouseDown:(NSEvent *)e { [self mouseDragged:e]; }
@end

@implementation BCGradePanel {
    MRInput *_input;
    NSMutableDictionary *_controls;
    NSTextField *_percent,*_status;
    NSPopUpButton *_stack;
    NSButton *_remove,*_earlier,*_later;
    NSSlider *_amount;
    NSButton *_enable;
}
- (BOOL)isFlipped{return YES;}
- (NSTextField *)label:(NSString *)title frame:(NSRect)frame {
    NSTextField *f=[NSTextField labelWithString:title];f.frame=frame;f.lineBreakMode=NSLineBreakByTruncatingMiddle;[self addSubview:f];return f;
}
- (NSButton *)button:(NSString *)title action:(SEL)action frame:(NSRect)frame {
    NSButton *b=[NSButton buttonWithTitle:title target:self action:action];b.frame=frame;[self addSubview:b];return b;
}
- (instancetype)initWithInput:(MRInput *)input {
    if(!(self=[super initWithFrame:NSMakeRect(10,48,523,460)]))return nil;
    _input=input;_controls=[NSMutableDictionary new];
    MRVideoView *preview=[[MRVideoView alloc] initWithFrame:NSMakeRect(4,4,201,113)];preview.mode=MRVideoViewInput;preview.input=input;[self addSubview:preview];
    [self label:BCTr(@"LUT de la entrada · orden de aplicación") frame:NSMakeRect(218,0,305,20)].font=[NSFont boldSystemFontOfSize:14];
    _stack=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(216,23,302,26) pullsDown:NO];
    _stack.target=self;_stack.action=@selector(syncCube);[self addSubview:_stack];
    [self button:BCTr(@"Añadir .cube…") action:@selector(choose:) frame:NSMakeRect(215,51,133,28)];
    _remove=[self button:BCTr(@"Quitar") action:@selector(remove:) frame:NSMakeRect(350,51,78,28)];
    _earlier=[self button:@"↑" action:@selector(move:) frame:NSMakeRect(430,51,40,28)];_earlier.tag=-1;_earlier.toolTip=BCTr(@"Aplicar antes");
    _later=[self button:@"↓" action:@selector(move:) frame:NSMakeRect(472,51,40,28)];_later.tag=1;_later.toolTip=BCTr(@"Aplicar después");
    _enable=[NSButton checkboxWithTitle:BCTr(@"Activar LUT seleccionada") target:self action:@selector(enable:)];_enable.frame=NSMakeRect(220,87,285,22);[self addSubview:_enable];
    [self label:BCTr(@"Intensidad") frame:NSMakeRect(6,132,90,20)];
    _amount=[NSSlider sliderWithValue:1 minValue:0 maxValue:1 target:self action:@selector(amount:)];_amount.frame=NSMakeRect(96,131,348,23);[self addSubview:_amount];
    _percent=[self label:@"" frame:NSMakeRect(450,132,68,22)];
    obs_source_t *wheel=obs_source_get_filter_by_name(input.source,"BC boig_wheels");
    obs_data_t *s=wheel?obs_source_get_settings(wheel):NULL;
    NSArray *bands=@[@"lift",@"gamma",@"gain"],*names=@[BCTr(@"Lift · Sombras"),BCTr(@"Gamma · Medios"),BCTr(@"Gain · Luces")];
    for(NSInteger n=0;n<3;n++){
        NSString *band=bands[n];CGFloat x=n*172;
        NSTextField *title=[self label:names[n] frame:NSMakeRect(x,173,165,22)];title.alignment=NSTextAlignmentCenter;title.font=[NSFont boldSystemFontOfSize:13];
        BCWheel *w=[[BCWheel alloc] initWithFrame:NSMakeRect(x+16,195,137,137)];w.target=self;w.action=@selector(bandChanged:);w.identifier=band;w.toolTip=names[n];[self addSubview:w];_controls[band]=w;
        NSString *l=[band stringByAppendingString:@"L"];NSSlider *level=[NSSlider sliderWithValue:s?obs_data_get_double(s,l.UTF8String):0 minValue:-1 maxValue:1 target:self action:@selector(bandChanged:)];
        level.identifier=l;level.frame=NSMakeRect(x+12,337,145,22);level.toolTip=BCTr(@"Luminancia");[self addSubview:level];_controls[l]=level;
        if(s)w.balance=NSMakePoint(obs_data_get_double(s,[band stringByAppendingString:@"X"].UTF8String),obs_data_get_double(s,[band stringByAppendingString:@"Y"].UTF8String));
    }
    obs_data_release(s);obs_source_release(wheel);
    [self label:BCTr(@"Arrastra el punto para ajustar el color. Los deslizadores cambian la luminancia.") frame:NSMakeRect(6,372,515,20)].font=[NSFont systemFontOfSize:12];
    [self button:BCTr(@"Centrar las tres ruedas") action:@selector(reset:) frame:NSMakeRect(0,397,195,28)];
    _status=[self label:@"" frame:NSMakeRect(3,430,516,28)];[self syncCube];return self;
}
- (obs_source_t *)selectedFilter {
    NSString *key=_stack.selectedItem.representedObject;
    return key ? obs_source_get_filter_by_name(_input.source,key.UTF8String) : NULL;
}
- (void)selectCube:(NSString *)selected {
    NSArray *keys=BCCubeNames(_input);
    [_stack removeAllItems];
    for(NSString *key in keys) {
        obs_source_t *f=obs_source_get_filter_by_name(_input.source,key.UTF8String);
        obs_data_t *s=obs_source_get_settings(f);NSString *path=@(obs_data_get_string(s,"image_path"));
        NSString *house=BCHouseLUTName(key);
        [_stack addItemWithTitle:[NSString stringWithFormat:@"%ld · %@%@",(long)_stack.numberOfItems+1,house ? BCTr(house) : path.lastPathComponent,obs_source_enabled(f)?@"":BCTr(@"  (apagada)")]];
        _stack.lastItem.representedObject=key;_stack.lastItem.toolTip=path;
        obs_data_release(s);obs_source_release(f);
    }
    if(!keys.count)[_stack addItemWithTitle:BCTr(@"Ninguna LUT")];
    NSInteger index=selected?[keys indexOfObject:selected]:NSNotFound;
    [_stack selectItemAtIndex:index==NSNotFound?0:index];
    obs_source_t *f=[self selectedFilter];obs_data_t *s=f?obs_source_get_settings(f):NULL;
    _enable.enabled=_stack.enabled=_amount.enabled=f!=NULL;
    _remove.enabled=f!=NULL && !BCHouseLUTName(_stack.selectedItem.representedObject);
    _remove.toolTip=_remove.enabled?nil:BCTr(@"Sombra y Retoque están siempre en la entrada: actívalas o apágalas con la casilla.");
    _enable.state=f && obs_source_enabled(f);
    _earlier.enabled=_stack.indexOfSelectedItem>0;
    _later.enabled=_stack.indexOfSelectedItem+1<(NSInteger)keys.count;
    _amount.doubleValue=s?obs_data_get_double(s,"amount"):1;
    _percent.stringValue=f?[NSString stringWithFormat:@"%.0f %%",100*_amount.doubleValue]:@"";
    obs_data_release(s);obs_source_release(f);
}
- (void)syncCube { [self selectCube:_stack.selectedItem.representedObject]; }
- (void)choose:(id)sender {
    NSOpenPanel *p=NSOpenPanel.openPanel;p.allowedFileTypes=@[@"cube"];
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r){
        if(r!=NSModalResponseOK)return;
        NSString *reason=nil,*key=BCAppendCube(self->_input,p.URL.path,&reason);
        self->_status.stringValue=reason ?: @"";self->_status.toolTip=reason;
        if(key)[self selectCube:key];
    }];
}
- (void)move:(NSButton *)button {
    NSInteger next=_stack.indexOfSelectedItem+button.tag;
    if(next<0 || next>=_stack.numberOfItems)return;
    obs_source_t *f=[self selectedFilter],*other=obs_source_get_filter_by_name(_input.source,[[_stack itemAtIndex:next].representedObject UTF8String]);
    if(f && other)obs_source_filter_set_index(_input.source,f,obs_source_filter_get_index(_input.source,other));
    obs_source_release(f);obs_source_release(other);[self syncCube];
}
- (void)remove:(id)sender {
    obs_source_t *f=[self selectedFilter];if(f)obs_source_filter_remove(_input.source,f);
    obs_source_release(f);[self syncCube];
}
- (void)enable:(id)sender {
    obs_source_t *f=[self selectedFilter];if(f)obs_source_set_enabled(f,_enable.state==NSControlStateValueOn);obs_source_release(f);
    [self syncCube];
}
- (void)amount:(id)sender {
    obs_source_t *f=[self selectedFilter];if(!f)return;
    obs_data_t *s=obs_data_create();obs_data_set_double(s,"amount",_amount.doubleValue);obs_source_update(f,s);
    _percent.stringValue=[NSString stringWithFormat:@"%.0f %%",100*_amount.doubleValue];
    obs_data_release(s);obs_source_release(f);
}
- (void)reset:(id)sender {
    for(NSString *b in @[@"lift",@"gamma",@"gain"]){BCWheel *w=_controls[b];w.balance=NSZeroPoint;w.needsDisplay=YES;[_controls[[b stringByAppendingString:@"L"]] setDoubleValue:0];}
    obs_source_t *f=obs_source_get_filter_by_name(_input.source,"BC boig_wheels");if(f)obs_source_filter_remove(_input.source,f);obs_source_release(f);
}
- (void)bandChanged:(id)sender {
    obs_data_t *s=obs_data_create();
    for(NSString *b in @[@"lift",@"gamma",@"gain"]){BCWheel *w=_controls[b];NSString *l=[b stringByAppendingString:@"L"];
        obs_data_set_double(s,[b stringByAppendingString:@"X"].UTF8String,w.balance.x);
        obs_data_set_double(s,[b stringByAppendingString:@"Y"].UTF8String,w.balance.y);obs_data_set_double(s,l.UTF8String,[_controls[l] doubleValue]);}
    obs_source_t *f=obs_source_get_filter_by_name(_input.source,"BC boig_wheels");if(f)obs_source_update(f,s);
    else {f=obs_source_create_private("boig_wheels","BC boig_wheels",s);if(f)obs_source_filter_add(_input.source,f);}
    obs_data_release(s);obs_source_release(f);
}
@end

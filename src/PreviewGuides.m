#import "BCLanguage.h"
#import "PreviewGuides.h"
#import <QuartzCore/QuartzCore.h>

@interface BCGuideView : NSView
@property BOOL thirds, safe;
@end
@implementation BCGuideView
- (NSView *)hitTest:(NSPoint)point {return nil;}
- (void)drawRect:(NSRect)dirty {
    NSRect b=self.bounds;
    CGFloat w=MIN(NSWidth(b),NSHeight(b)*16/9),h=w*9/16;
    NSRect r=NSMakeRect(NSMidX(b)-w/2,NSMidY(b)-h/2,w,h);
    NSBezierPath *path=[NSBezierPath bezierPath];
    if(self.thirds)for(int n=1;n<3;n++) {
        CGFloat x=r.origin.x+w*n/3,y=r.origin.y+h*n/3;
        [path moveToPoint:NSMakePoint(x,NSMinY(r))];[path lineToPoint:NSMakePoint(x,NSMaxY(r))];
        [path moveToPoint:NSMakePoint(NSMinX(r),y)];[path lineToPoint:NSMakePoint(NSMaxX(r),y)];
    }
    if(self.safe)for(int n=1;n<=2;n++) [path appendBezierPathWithRect:NSInsetRect(r,w*.05*n,h*.05*n)];
    [[NSColor colorWithWhite:0 alpha:.7] setStroke];path.lineWidth=2.5;[path stroke];
    [[NSColor colorWithWhite:1 alpha:.9] setStroke];path.lineWidth=1;[path stroke];
}
@end
@implementation BCPreviewMonitor {
    BCGuideView *_guides;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if((self=[super initWithFrame:frame])){
        _guides=[[BCGuideView alloc] initWithFrame:self.bounds];_guides.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
        _guides.wantsLayer=YES;[_guides.layer setZPosition:10];[self addSubview:_guides];
        _guides.thirds=[NSUserDefaults.standardUserDefaults boolForKey:@"BCPreviewThirds"];
        _guides.safe=[NSUserDefaults.standardUserDefaults boolForKey:@"BCPreviewSafe"];
    }
    return self;
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSMenu *menu=[NSMenu new];
    for(NSString *title in @[BCTr(@"Regla de los tercios"),BCTr(@"Áreas seguras · acción y títulos")]){
        NSMenuItem *item=[menu addItemWithTitle:title action:@selector(changeGuide:) keyEquivalent:@""];
        item.tag=menu.numberOfItems;item.target=self;item.state=(item.tag==1?_guides.thirds:_guides.safe);
    }
    return menu;
}
- (void)changeGuide:(NSMenuItem *)item {
    if(item.tag==1){_guides.thirds=!_guides.thirds;[NSUserDefaults.standardUserDefaults setBool:_guides.thirds forKey:@"BCPreviewThirds"];}
    else{_guides.safe=!_guides.safe;[NSUserDefaults.standardUserDefaults setBool:_guides.safe forKey:@"BCPreviewSafe"];}
    _guides.needsDisplay=YES;
}
@end

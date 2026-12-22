#import "StopConfirmation.h"
#import "BCLanguage.h"
@interface RecorderStub : NSObject
@property BOOL closingRecording, recording, multicorderActive, multiOwnsProgram;
@property NSUInteger recordingGeneration, stops;
@end
@implementation RecorderStub
- (void)finishCaptureInBackground:(BOOL)multi {self.stops=multi?2:1;}
- (void)stopRecording {self.stops=1;}
- (void)stopMultiCorder {self.stops=2;}
@end
static NSButton *button(NSView *v, NSString *title){
    if([v isKindOfClass:NSButton.class] && [[(NSButton*)v title] isEqual:title])return (id)v;
    for(NSView *child in v.subviews){ NSButton *b=button(child,title); if(b)return b; }
    return nil;
}
static void pump(void){[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.35]];}
int main(){@autoreleasepool{
    [NSApplication sharedApplication];
    NSWindow *w=[[NSWindow alloc] initWithContentRect:NSMakeRect(-5000,0,500,400) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    [w orderBack:nil];
    RecorderStub *e=[RecorderStub new]; e.recording=YES; e.multicorderActive=YES;
    for(int i=0;i<6;i++){
        BOOL multi=i>=2; e.multiOwnsProgram=i>=4; e.stops=0;
        if(e.multiOwnsProgram)assert(!BCRequestRecordingStop(w,(id)e,NO));
        assert(BCRequestRecordingStop(w,(id)e,multi));pump();
        assert(!BCRequestRecordingStop(w,(id)e,multi));
        NSWindow *sheet=w.attachedSheet;
        NSButton *keep=button(sheet.contentView,BCTr(@"Seguir grabando"));
        NSButton *stop=button(sheet.contentView,multi?BCTr(@"Detener MultiCorder"):BCTr(@"Detener grabación"));
        NSLog(@"%d %@ %@ default=%d",i,keep.title,stop.title,sheet.defaultButtonCell==keep.cell);
        assert(keep && stop && sheet.defaultButtonCell==keep.cell && !stop.keyEquivalent.length);
        if(i==4)e.recordingGeneration++;
        if(i==0 || i==2)[NSApp sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:sheet.windowNumber context:nil characters:(i==0?@"\033":@"\r") charactersIgnoringModifiers:(i==0?@"\033":@"\r") isARepeat:NO keyCode:i==0?53:36]];
        else [stop performClick:nil];
        pump();assert(!w.attachedSheet && e.stops==(i%2?(multi?2:1):0));
    }
    printf("OK\n");
}}

#import <Cocoa/Cocoa.h>
@class MREngine;
// Main thread. YES means the request was presented, not that recording stopped.
BOOL BCRequestRecordingStop(NSWindow *window, MREngine *engine, BOOL multi);

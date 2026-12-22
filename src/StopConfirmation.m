#import "StopConfirmation.h"
#import "Engine.h"
#import "BCLanguage.h"

BOOL BCRequestRecordingStop(NSWindow *window, MREngine *e, BOOL multi)
{
    if (e.closingRecording || !NSThread.isMainThread || !window || window.attachedSheet) return NO;
    BOOL owns = e.multiOwnsProgram, rec = e.recording, mc = e.multicorderActive;
    if (multi ? !mc : (!rec || owns)) return NO;
    NSUInteger generation = e.recordingGeneration;
    NSAlert *alert = [NSAlert new];
    alert.messageText = multi ? BCTr(@"¿Quieres detener MultiCorder?") : BCTr(@"¿Quieres detener la grabación de Programa?");
    if (multi && owns)
        alert.informativeText = BCTr(@"También se detendrá la grabación de Programa.");
    else if (multi && rec)
        alert.informativeText = BCTr(@"Programa seguirá grabando.");
    else if (!multi && mc)
        alert.informativeText = BCTr(@"MultiCorder seguirá grabando.");
    else
        alert.informativeText = BCTr(@"Se cerrarán los archivos de la grabación actual.");
    NSButton *keep = [alert addButtonWithTitle:BCTr(@"Seguir grabando")];
    NSButton *stop = [alert addButtonWithTitle:multi ? BCTr(@"Detener MultiCorder") : BCTr(@"Detener grabación")];
    stop.hasDestructiveAction = YES;
    id monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        if (event.window == alert.window && (event.keyCode == 53 || event.keyCode == 36 || event.keyCode == 76)) {
            [keep performClick:nil];
            return nil;
        }
        return event;
    }];
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
        [NSEvent removeMonitor:monitor];
        // Ignore stale requests after a restart, failure or ownership change.
        if (response != NSAlertSecondButtonReturn || generation != e.recordingGeneration ||
            owns != e.multiOwnsProgram || rec != e.recording || mc != e.multicorderActive) return;
        [e finishCaptureInBackground:multi];
    }];
    stop.keyEquivalent = @"";
    alert.window.defaultButtonCell = keep.cell;
    return YES;
}

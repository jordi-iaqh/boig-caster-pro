#import "BCLanguage.h"
#import "ControlSurface.h"
#import <CoreMIDI/CoreMIDI.h>

@implementation BCControlSurface {
    MIDIClientRef _client;
    MIDIEndpointRef _destination, _feedback, _connected;
    MIDIPortRef _input;
    NSDictionary *_config, *_previous;
    NSString *_status;
}
+ (NSArray *)actions {
    return @[@"Cut",@"Fade",@"Merge",@"FTB",@"Preview anterior",@"Preview siguiente",@"Record",@"MultiCorder",
             @"Overlay 1",@"Overlay 2",@"Overlay 3",@"Overlay 4",@"Overlay 5",@"Overlay 6",@"Overlay 7",@"Overlay 8",@"Quick Play",@"Slide",@"Swipe",@"Luma Wipe",@"Stinger 1",@"Stinger 2"];
}
+ (NSArray *)sources {
    NSMutableArray *result=[NSMutableArray array];
    for(ItemCount n=0;n<MIDIGetNumberOfSources();n++) {
        MIDIEndpointRef ep=MIDIGetSource(n); CFStringRef label=NULL; SInt32 uid=0;
        if(MIDIObjectGetIntegerProperty(ep,kMIDIPropertyUniqueID,&uid)!=noErr) continue;
        MIDIObjectGetStringProperty(ep,kMIDIPropertyDisplayName,&label);
        NSString *name=CFBridgingRelease(label);
        if(name.length && ![name containsString:@"Boig Caster Pro · Tally"]) [result addObject:@{@"name":name,@"id":@(uid)}];
    }
    return result;
}
- (NSString *)status { return _status ?: BCTr(@"Desactivado"); }
- (void)close {
    if(_client) MIDIClientDispose(_client);
    _client=0; _destination=0; _feedback=0; _input=0; _connected=0; _previous=nil;
}
- (void)dealloc { [self close]; }
- (void)connectSource {
    if(!_input) return;
    if(_connected) MIDIPortDisconnectSource(_input,_connected); _connected=0;
    SInt32 uid=[_config[@"midiDevice"] intValue]; _status=BCTr(@"Puerto virtual activo");
    if(!uid) return;
    MIDIObjectRef source=0; MIDIObjectType type;
    if(MIDIObjectFindByUniqueID(uid,&source,&type)==noErr && type==kMIDIObjectType_Source && source!=_feedback &&
       MIDIPortConnectSource(_input,source,NULL)==noErr) { _connected=source; _status=BCTr(@"Dispositivo y puerto virtual activos"); }
    else _status=BCTr(@"Dispositivo ausente · puerto virtual activo");
}
- (void)receiveNote:(UInt8)note channel:(UInt8)channel {
    if(!_client || channel+1 != [_config[@"midiChannel"] intValue]) return;
    NSString *action=[_config[@"midiNotes"] allKeysForObject:@(note)].firstObject;
    if(action && self.perform) self.perform(action);
}
- (void)configure:(NSDictionary *)settings {
    if(_config==settings) return;
    NSDictionary *old=_config; _config=settings;
    if(![settings[@"midiEnabled"] boolValue]) { if(_client) [self close]; _status=BCTr(@"Desactivado"); return; }
    if(_client) {
        if(![old[@"midiDevice"] isEqual:settings[@"midiDevice"]]) [self connectSource];
        if(![old[@"midiNotes"] isEqual:settings[@"midiNotes"]] || ![old[@"midiChannel"] isEqual:settings[@"midiChannel"]]) _previous=nil;
        return;
    }
    __weak BCControlSurface *weakSelf=self;
    MIDIReadBlock read=^(const MIDIPacketList *list,void *src) {
        const MIDIPacket *p=&list->packet[0];
        for(UInt32 i=0;i<list->numPackets;i++,p=MIDIPacketNext(p)) {
            UInt8 status=0,bytes[2]={0}; int used=0;
            for(UInt16 j=0;j<p->length;j++) {
                UInt8 b=p->data[j]; if(b>=0xf8) continue;
                if(b&0x80) { status=b<0xf0?b:0; used=0; continue; }
                if(!status) continue;
                bytes[used++]=b; int length=((status&0xe0)==0xc0)?1:2;
                if(used<length) continue; used=0;
                if((status&0xf0)==0x90 && bytes[1]) {
                    UInt8 note=bytes[0],ch=status&15;
                    dispatch_async(dispatch_get_main_queue(),^{ [weakSelf receiveNote:note channel:ch]; });
                }
            }
        }
    };
    OSStatus err=MIDIClientCreateWithBlock(CFSTR("Boig Caster Pro"),&_client,^(const MIDINotification *notification) {
        if(notification->messageID==kMIDIMsgSetupChanged) dispatch_async(dispatch_get_main_queue(),^{[weakSelf connectSource];});
    });
    if(!err) err=MIDIDestinationCreateWithBlock(_client,CFSTR("Boig Caster Pro · Control"),&_destination,read);
    if(!err) err=MIDISourceCreate(_client,CFSTR("Boig Caster Pro · Tally"),&_feedback);
    if(!err) err=MIDIInputPortCreateWithBlock(_client,CFSTR("Mando"),&_input,read);
    if(err) { [self close]; _status=[NSString stringWithFormat:BCTr(@"CoreMIDI no pudo abrir el puerto (%d)"),(int)err]; return; }
    [self connectSource];
}
- (void)sendFeedback:(NSDictionary *)states {
    if(!_feedback || [_previous isEqual:states]) return;
    NSDictionary *notes=_config[@"midiNotes"]; UInt8 channel=[_config[@"midiChannel"] intValue]-1;
    for(NSString *action in states) {
        NSNumber *note=notes[action]; if(!note || note.intValue<0 || [_previous[action] isEqual:states[action]]) continue;
        UInt8 message[]={0x90|channel,note.intValue,[states[action] boolValue]?127:0};
        MIDIPacketList list; MIDIPacket *packet=MIDIPacketListInit(&list);
        MIDIPacketListAdd(&list,sizeof(list),packet,0,3,message); MIDIReceived(_feedback,&list);
    }
    _previous=states.copy;
}
@end

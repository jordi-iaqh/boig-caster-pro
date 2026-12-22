#import "BCLanguage.h"
#import "GuestInput.h"
#import "ReturnFeed.h"
#import "Engine.h"
#import <obs.h>
#import <util/platform.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <fcntl.h>
#include <unistd.h>
#include <pthread.h>

// One unguessable loopback URL belongs to one guest. The hosted iframe keeps
// its real origin; only decoded video crosses the page's message channel.
@interface BCGuestHost:NSObject
@property(readonly) NSString *localURL;
@property(readonly) NSUInteger received;
@property(strong) BCReturnConsumer *consumer; // retorno: audio que se emite al invitado
@property(atomic) BOOL sendsVideo;            // retorno: también la imagen del Programa
- (instancetype)initWithURL:(NSString *)url;
- (instancetype)initWithURL:(NSString *)url page:(NSString *)page script:(NSString *)script;
- (NSData *)frameAt:(uint64_t)now;
- (void)close;
@end

static BOOL sendAll(int fd,const void *bytes,size_t size){
    while(size){ssize_t n=send(fd,bytes,size,0);if(n<0 && errno==EINTR)continue;if(n<=0)return NO;bytes=(const char *)bytes+n;size-=n;}return YES;
}
static void reply(int fd,int status,NSString *type,NSData *body){
    NSString *header=[NSString stringWithFormat:@"HTTP/1.1 %d %@\r\nContent-Type: %@\r\nContent-Length: %lu\r\nCache-Control: no-store\r\nReferrer-Policy: origin\r\nX-Content-Type-Options: nosniff\r\nConnection: keep-alive\r\n\r\n",status,status==200?@"OK":@"Error",type,(unsigned long)body.length];
    if(sendAll(fd,header.UTF8String,strlen(header.UTF8String)) && body.length)sendAll(fd,body.bytes,body.length);
}
@implementation BCGuestHost {
    int _listener; dispatch_source_t _accept;NSMutableSet<NSNumber *> *_clients;
    NSString *_prefix,*_viewer,*_origin;NSData *_html;
    NSMutableArray<NSData *> *_frames;uint64_t _clock;double _startPTS,_lastPTS;NSUInteger _bytes,_discarded;
    BOOL _closed;
}
- (instancetype)initWithURL:(NSString *)url { return [self initWithURL:url page:@"GuestHost" script:@"GuestFrames"]; }
- (instancetype)initWithURL:(NSString *)url page:(NSString *)page script:(NSString *)scriptName {
    if(!(self=[super init]))return nil;
    _listener=-1;_clients=[NSMutableSet new];_frames=[NSMutableArray new];
    NSBundle *bundle=NSBundle.mainBundle;
    _html=[NSData dataWithContentsOfFile:[bundle pathForResource:page ofType:@"html"]];
    NSString *js=[NSString stringWithContentsOfFile:[bundle pathForResource:scriptName ofType:@"js"] encoding:NSUTF8StringEncoding error:nil];
    if(!js || !_html)return nil;
    NSURLComponents *parts=[NSURLComponents componentsWithString:url];
    // Preserve the original escaping of room IDs, passwords and other viewer options.
    NSCharacterSet *safe=[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~"];
    NSString *script=[[[js stringByAddingPercentEncodingWithAllowedCharacters:safe] dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
    parts.percentEncodedQuery=[NSString stringWithFormat:@"%@&base64js=%@",parts.percentEncodedQuery ?: @"",[script stringByAddingPercentEncodingWithAllowedCharacters:safe]];
    _viewer=parts.string;
    _listener=socket(AF_INET,SOCK_STREAM,0);if(_listener<0)return nil;
    fcntl(_listener,F_SETFD,FD_CLOEXEC);
    struct sockaddr_in addr={.sin_len=sizeof(addr),.sin_family=AF_INET,.sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
    if(bind(_listener,(struct sockaddr *)&addr,sizeof(addr)) || listen(_listener,8))return nil;
    socklen_t len=sizeof(addr);if(getsockname(_listener,(void *)&addr,&len))return nil;
    fcntl(_listener,F_SETFL,fcntl(_listener,F_GETFL)|O_NONBLOCK);
    _prefix=[NSString stringWithFormat:@"/%@/",NSUUID.UUID.UUIDString];
    _origin=[NSString stringWithFormat:@"http://127.0.0.1:%u",ntohs(addr.sin_port)];
    _localURL=[_origin stringByAppendingString:_prefix];
    int server=_listener;
    _accept=dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,server,0,dispatch_queue_create("boig.guest.accept",DISPATCH_QUEUE_SERIAL));
    __weak BCGuestHost *weak=self;
    dispatch_source_set_event_handler(_accept,^{[weak acceptClients];});
    dispatch_source_set_cancel_handler(_accept,^{close(server);});dispatch_resume(_accept);
    return self;
}
- (void)acceptClients {
    for(;;){
        int fd=accept(_listener,NULL,NULL);if(fd<0)break;
        @synchronized(_clients){if(_closed || _clients.count>=8){close(fd);continue;}[_clients addObject:@(fd)];}
        fcntl(fd,F_SETFL,fcntl(fd,F_GETFL)&~O_NONBLOCK);fcntl(fd,F_SETFD,FD_CLOEXEC);
        int yes=1;setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes));
        struct timeval timeout={5,0};setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof(timeout));
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{[self serve:fd];@synchronized(self->_clients){[self->_clients removeObject:@(fd)];close(fd);}});
    }
}
- (void)serve:(int)fd {
    NSMutableData *pending=[NSMutableData data];uint8_t buf[8192];
    NSData *separator=[@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    while(YES)@autoreleasepool{
        NSRange end=[pending rangeOfData:separator options:0 range:NSMakeRange(0,pending.length)];
        while(end.location==NSNotFound){
            if(pending.length>=16384)return;
            ssize_t n=recv(fd,buf,sizeof(buf),0);if(n<=0)return;[pending appendBytes:buf length:n];
            end=[pending rangeOfData:separator options:0 range:NSMakeRange(0,pending.length)];
        }
        NSString *header=[[NSString alloc] initWithData:[pending subdataWithRange:NSMakeRange(0,end.location)] encoding:NSISOLatin1StringEncoding];
        NSArray *lines=[header componentsSeparatedByString:@"\r\n"],*request=[lines.firstObject componentsSeparatedByString:@" "];
        if(request.count!=3 || ![request[1] hasPrefix:_prefix])return;
        NSString *route=[request[1] substringFromIndex:_prefix.length];
        [pending replaceBytesInRange:NSMakeRange(0,NSMaxRange(end)) withBytes:NULL length:0];
        if([request[0] isEqual:@"GET"] && !route.length){reply(fd,200,@"text/html; charset=utf-8",_html);continue;}
        if([request[0] isEqual:@"GET"] && [route isEqual:@"viewer"]){reply(fd,200,@"text/plain; charset=utf-8",[_viewer dataUsingEncoding:NSUTF8StringEncoding]);continue;}
        if([request[0] isEqual:@"GET"] && [route isEqual:@"audio"] && self.consumer){ // flujo continuo de PCM
            NSString *h=@"HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n";
            if(!sendAll(fd,h.UTF8String,h.length))return;
            BCReturnConsumer *c=self.consumer;
            while(!_closed && self.consumer==c){
                NSData *pcm=[c waitForAudio:1];
                if(pcm.length && !sendAll(fd,pcm.bytes,pcm.length))return;
            }
            return;
        }
        if([request[0] isEqual:@"GET"] && [route isEqual:@"video"] && self.consumer && self.sendsVideo){ // JPEG del Programa: [longitud uint32][jpeg]...
            NSString *h=@"HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n";
            if(!sendAll(fd,h.UTF8String,h.length))return;
            BCProgramFeed *feed=BCProgramFeed.shared;[feed addViewer];uint64_t seq=0;
            while(!_closed && self.sendsVideo){
                NSData *jpeg=[feed waitForFrameAfter:&seq timeout:1];if(!jpeg)continue;
                uint32_t len=(uint32_t)jpeg.length;
                if(!sendAll(fd,&len,4) || !sendAll(fd,jpeg.bytes,jpeg.length))break;
            }
            [feed removeViewer];return;
        }
        if(![request[0] isEqual:@"POST"] || ![route isEqual:@"frame"])return;
        long long size=0;NSString *origin=nil;
        for(NSString *line in lines){
            NSRange colon=[line rangeOfString:@":"];if(colon.location==NSNotFound)continue;
            NSString *key=[[line substringToIndex:colon.location] lowercaseString],*v=[[line substringFromIndex:NSMaxRange(colon)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if([key isEqual:@"content-length"])size=v.longLongValue;if([key isEqual:@"origin"])origin=v;
        }
        if(![origin isEqual:_origin] || size<28 || size>3840*2160*4+24)return;
        NSMutableData *body=[NSMutableData dataWithLength:(NSUInteger)size];
        NSUInteger pos=MIN(pending.length,(NSUInteger)size);if(pos)memcpy(body.mutableBytes,pending.bytes,pos);
        [pending replaceBytesInRange:NSMakeRange(0,pos) withBytes:NULL length:0];
        while(pos<(NSUInteger)size){ssize_t n=recv(fd,(char *)body.mutableBytes+pos,size-pos,0);if(n<=0)return;pos+=n;}
        if(![self enqueue:body])return;reply(fd,200,@"text/plain",nil);
    }
}
- (BOOL)enqueue:(NSData *)frame {
    const uint32_t *p=frame.bytes;double ts;memcpy(&ts,(const uint8_t *)p+8,8);
    if(!p[0]||p[0]>3840||!p[1]||p[1]>2160||p[4]!=4*p[0]||frame.length!=24+(size_t)p[4]*p[1]||!isfinite(ts))return NO;
    @synchronized(_frames){
        if(!_clock || ts<_lastPTS || ts-_lastPTS>1000000){
            [_frames removeAllObjects];_bytes=0;_startPTS=ts;_clock=os_gettime_ns()+100000000;
        }
        _lastPTS=ts;
        while(_frames.count && (_frames.count>=18 || _bytes+frame.length>96*1024*1024)){
            _bytes-=_frames.firstObject.length;[_frames removeObjectAtIndex:0];_discarded++;
        }
        [_frames addObject:frame];_bytes+=frame.length;_received++;
        if(_received==1 || _received%900==0)
            blog(LOG_INFO,"Guest decoded frames: %lu, size: %ux%u, native drops: %lu, bridge drops: %u",(unsigned long)_received,p[0],p[1],(unsigned long)_discarded,p[5]);
    }
    return YES;
}
- (NSData *)frameAt:(uint64_t)now {
    @synchronized(_frames){
        NSData *next=_frames.firstObject;if(!next)return nil;
        double pts;memcpy(&pts,(const char *)next.bytes+8,8);
        if((double)now<(double)_clock+(pts-_startPTS)*1000.)return nil;
        [_frames removeObjectAtIndex:0];_bytes-=next.length;return next;
    }
}
- (void)close {
    @synchronized(_clients){if(_closed)return;_closed=YES;for(NSNumber *fd in _clients)shutdown(fd.intValue,SHUT_RDWR);}
    if(_accept){dispatch_source_cancel(_accept);_accept=nil;}else if(_listener>=0){close(_listener);}
    _listener=-1;
    if(_received)blog(LOG_INFO,"Guest decoded video: %lu frames, %lu queue drops",(unsigned long)_received,(unsigned long)_discarded);
}
- (void)dealloc{[self close];}
@end

BOOL BCIsDirectGuest(NSDictionary *settings){
    NSURLComponents *url=[NSURLComponents componentsWithString:settings[@"url"] ?: @""];
    if(![url.scheme.lowercaseString isEqual:@"https"] && ![url.scheme.lowercaseString isEqual:@"http"])return NO;
    NSSet *keys=[NSSet setWithArray:[url.queryItems valueForKey:@"name"] ?: @[]];
    return ([settings[@"mesaVideoCall"] boolValue] || MRIsGuestHost(url.host)) &&
       [keys containsObject:@"view"] && ![keys intersectsSet:[NSSet setWithArray:@[@"push",@"js",@"base64js",@"b64js",@"jsbase64",@"jsb64"]]];
}

// Enlace del emisor de retorno: misma sala, ID propio (ret+invitado), sin recibir a nadie.
static NSString *returnURL(NSString *receiver,BOOL video){
    NSURLComponents *u=[NSURLComponents componentsWithString:receiver];
    NSString *host=u.host.lowercaseString;
    if(!MRIsGuestHost(host))return nil;
    NSString *room=nil,*view=nil;NSMutableArray *items=[NSMutableArray array];
    for(NSURLQueryItem *q in u.queryItems){
        NSString *n=q.name.lowercaseString;
        if([n isEqual:@"room"] || [n isEqual:@"r"]){room=q.value;[items addObject:q];}
        else if([n isEqual:@"view"])view=[[q.value componentsSeparatedByString:@","].firstObject ?: @"" copy];
        else if([@[@"password",@"pass",@"pw",@"p",@"hash"] containsObject:n] && q.value.length)[items addObject:q];
    }
    if(!room.length || !view.length)return nil;
    NSString *id=[@"ret" stringByAppendingString:MRNinjaStreamID(view)];
    if(id.length>48)id=[id substringToIndex:48];
    [items addObject:[NSURLQueryItem queryItemWithName:@"push" value:id]];
    for(NSString *flag in @[@"webcam",@"noaudio",@"novideo",@"cleanoutput"])[items addObject:[NSURLQueryItem queryItemWithName:flag value:nil]];
    [items addObject:[NSURLQueryItem queryItemWithName:@"videodevice" value:video?@"1":@"0"]];
    if(video)[items addObject:[NSURLQueryItem queryItemWithName:@"maxframerate" value:@"15"]];
    [items addObject:[NSURLQueryItem queryItemWithName:@"audiodevice" value:@"1"]];
    [items addObject:[NSURLQueryItem queryItemWithName:@"label" value:BCTr(@"Realización")]];
    NSURLComponents *out=[NSURLComponents new];out.scheme=@"https";out.host=u.host;out.path=u.path.length?u.path:@"/";out.queryItems=items;
    return out.string;
}

typedef struct {
    obs_source_t *parent,*browser,*sender;
    void *host,*key,*senderHost,*senderKey;
    gs_texture_t *texture;
    uint32_t width,height,pixelWidth,pixelHeight;
    uint64_t lastFrame;
} BCGuest;
static void guestAudio(void *ptr,obs_source_t *source,const struct audio_data *data,bool muted){
    BCGuest *g=ptr;
    struct obs_source_audio out={.frames=data->frames,.samples_per_sec=48000,.format=AUDIO_FORMAT_FLOAT_PLANAR,
        .speakers=SPEAKERS_STEREO,.timestamp=data->timestamp+100000000};
    out.data[0]=data->data[0];out.data[1]=data->data[1] ?: data->data[0];
    if(out.data[0])obs_source_output_audio(g->parent,&out);
}
// Opción sí/no: puede llegar como booleano o como número (1/0) si se guardó desde un NSNumber.
static BOOL guestFlag(obs_data_t *s,const char *name,BOOL def){
    obs_data_item_t *it=obs_data_item_byname(s,name);if(!it)return def;
    BOOL v=def;
    if(obs_data_item_has_user_value(it)){
        enum obs_data_number_type nt;
        switch(obs_data_item_gettype(it)){
            case OBS_DATA_BOOLEAN:v=obs_data_item_get_bool(it);break;
            case OBS_DATA_NUMBER:nt=obs_data_item_numtype(it);v=nt==OBS_DATA_NUM_DOUBLE?obs_data_item_get_double(it)!=0:obs_data_item_get_int(it)!=0;break;
            default:break;
        }
    }
    obs_data_item_release(&it);return v;
}
static void guestUpdate(void *ptr,obs_data_t *settings){
    BCGuest *g=ptr;NSString *url=@(obs_data_get_string(settings,"url"));
    g->width=MAX(1,obs_data_get_int(settings,"width"));g->height=MAX(1,obs_data_get_int(settings,"height"));
    if(![url isEqual:(__bridge NSString *)g->key]){
        BCGuestHost *old=CFBridgingRelease(g->host);g->host=NULL;[old close];
        if(g->key)CFRelease(g->key);g->key=(void *)CFBridgingRetain(url);g->lastFrame=0;
        BCGuestHost *host=[[BCGuestHost alloc] initWithURL:url];g->host=(void *)CFBridgingRetain(host);
    }
    BCGuestHost *host=(__bridge BCGuestHost *)g->host;
    obs_data_t *child=obs_data_create();obs_data_apply(child,settings);
    obs_data_set_string(child,"url",(host.localURL ?: url).UTF8String);
    obs_data_set_bool(child,"reroute_audio",true);obs_data_set_bool(child,"shutdown",false);
    if(!g->browser){
        g->browser=obs_source_create_private("browser_source","Receptor WebRTC",child);
        if(g->browser){
            obs_source_set_audio_mixers(g->browser,0);
            obs_source_add_audio_capture_callback(g->browser,guestAudio,g);
            obs_source_inc_showing(g->browser);obs_source_inc_active(g->browser);
        }
    }else obs_source_update(g->browser,child);
    obs_data_release(child);
    // Retorno (mix-minus) activado por defecto en cada invitado.
    BOOL wantReturn=guestFlag(settings,"mesaReturnFeed",YES);
    BOOL wantVideo=guestFlag(settings,"mesaReturnVideo",YES);
    NSString *ret=wantReturn?returnURL(url,wantVideo):nil;
    if(![ret isEqual:(__bridge NSString *)g->senderKey] && (ret || g->senderKey)){
        if(g->sender){obs_source_dec_active(g->sender);obs_source_dec_showing(g->sender);obs_source_release(g->sender);g->sender=NULL;}
        BCGuestHost *old=CFBridgingRelease(g->senderHost);g->senderHost=NULL;
        if(old){[BCReturnMixer.shared removeConsumer:old.consumer];old.consumer=nil;[old close];}
        if(g->senderKey)CFRelease(g->senderKey);g->senderKey=ret?(void *)CFBridgingRetain(ret):NULL;
        if(ret){
            BCGuestHost *sh=[[BCGuestHost alloc] initWithURL:ret page:@"ReturnHost" script:@"ReturnAudio"];
            if(sh){
                sh.consumer=[BCReturnMixer.shared addConsumerExcluding:g->parent];sh.sendsVideo=wantVideo;
                g->senderHost=(void *)CFBridgingRetain(sh);
                obs_data_t *bs=obs_data_create();
                obs_data_set_string(bs,"url",sh.localURL.UTF8String);
                obs_data_set_int(bs,"width",320);obs_data_set_int(bs,"height",180);obs_data_set_int(bs,"fps",15);obs_data_set_bool(bs,"fps_custom",true);
                obs_data_set_bool(bs,"reroute_audio",true);obs_data_set_bool(bs,"shutdown",false);
                g->sender=obs_source_create_private("browser_source","Retorno al invitado",bs);
                obs_data_release(bs);
                if(g->sender){obs_source_set_audio_mixers(g->sender,0);obs_source_set_muted(g->sender,true);
                    obs_source_inc_showing(g->sender);obs_source_inc_active(g->sender);}
                blog(LOG_INFO,"Retorno al invitado activo (Master menos su propia señal%s)",wantVideo?" + imagen del Programa":"");
            }
        }
    }
}
static void *guestCreate(obs_data_t *s,obs_source_t *src){
    BCGuest *g=calloc(1,sizeof(*g));if(!g)return NULL;g->parent=src;guestUpdate(g,s);return g;
}
static void guestDestroy(void *ptr){
    BCGuest *g=ptr;if(!g)return;
    if(g->browser){obs_source_remove_audio_capture_callback(g->browser,guestAudio,g);
        obs_source_dec_active(g->browser);obs_source_dec_showing(g->browser);obs_source_release(g->browser);}
    BCGuestHost *host=CFBridgingRelease(g->host);[host close];if(g->key)CFRelease(g->key);
    if(g->sender){obs_source_dec_active(g->sender);obs_source_dec_showing(g->sender);obs_source_release(g->sender);}
    BCGuestHost *sh=CFBridgingRelease(g->senderHost);
    if(sh){[BCReturnMixer.shared removeConsumer:sh.consumer];sh.consumer=nil;[sh close];}
    if(g->senderKey)CFRelease(g->senderKey);
    obs_enter_graphics();gs_texture_destroy(g->texture);obs_leave_graphics();free(g);
}
static void guestTick(void *ptr,float seconds){
    BCGuest *g=ptr;uint64_t now=os_gettime_ns();
    NSData *frame=[(__bridge BCGuestHost *)g->host frameAt:now];if(!frame)return;
    const uint32_t *p=frame.bytes;const uint8_t *rgba=(const uint8_t *)p+24;
    obs_enter_graphics();
    if(!g->texture || p[0]!=g->pixelWidth || p[1]!=g->pixelHeight){
        gs_texture_destroy(g->texture);g->texture=gs_texture_create(p[0],p[1],GS_RGBA,1,NULL,GS_DYNAMIC);
        g->pixelWidth=p[0];g->pixelHeight=p[1];
    }
    if(g->texture){gs_texture_set_image(g->texture,rgba,p[4],false);g->lastFrame=now;}
    obs_leave_graphics();
}
static void guestRender(void *ptr,gs_effect_t *unused){
    BCGuest *g=ptr;
    if(!g->texture || os_gettime_ns()-g->lastFrame>600000000){
        if(g->browser)obs_source_video_render(g->browser);return;
    }
    double factor=fmin((double)g->width/g->pixelWidth,(double)g->height/g->pixelHeight);
    uint32_t w=MAX(1,lround(g->pixelWidth*factor)),h=MAX(1,lround(g->pixelHeight*factor));
    gs_effect_t *effect=obs_get_base_effect(OBS_EFFECT_DEFAULT);
    while(gs_effect_loop(effect,"Draw"))obs_source_draw(g->texture,(int)(g->width-w)/2,(int)(g->height-h)/2,w,h,false);
}
static const char *guestName(void *unused){return "Boig Call";}
static uint32_t guestWidth(void *ptr){return ((BCGuest *)ptr)->width;}
static uint32_t guestHeight(void *ptr){return ((BCGuest *)ptr)->height;}
void BCRegisterGuestInput(void){
    struct obs_source_info info={.id="boig_vdo_guest",.type=OBS_SOURCE_TYPE_INPUT,
        .output_flags=OBS_SOURCE_VIDEO|OBS_SOURCE_AUDIO|OBS_SOURCE_CUSTOM_DRAW,
        .get_name=guestName,.create=guestCreate,.destroy=guestDestroy,.update=guestUpdate,.get_width=guestWidth,
        .get_height=guestHeight,.video_tick=guestTick,.video_render=guestRender};
    obs_register_source(&info);
}

#pragma mark Boig Call: enlaces

// Enlaces nuevos: dominio propio. Los derivados de un enlace guardado van al MISMO dominio que ese enlace
// (un invitado antiguo de vdo.ninja sigue en vdo.ninja: cada dominio usa su propio servidor de conexión).
static NSURL *ninjaURLOn(NSString *host,NSArray<NSURLQueryItem *> *items){
    if(!host.length || [host.lowercaseString isEqual:MRGuestHost])return MRGuestURL(items);
    NSURLComponents *c=[NSURLComponents new];c.scheme=@"https";c.host=host;c.path=@"/";c.queryItems=items;return c.URL;
}
static NSURL *ninjaURL(NSArray<NSURLQueryItem *> *items){return ninjaURLOn(nil,items);}
static NSURLQueryItem *qi(NSString *n,NSString *v){return [NSURLQueryItem queryItemWithName:n value:v];}
static NSString *directorLinkOn(NSString *host,NSString *room,NSString *password){
    NSMutableArray *items=[NSMutableArray arrayWithObject:qi(@"director",room)];
    if(password.length)[items addObject:qi(@"password",password)];
    return ninjaURLOn(host,items).absoluteString;
}
static NSString *directorLink(NSString *room,NSString *password){return directorLinkOn(nil,room,password);}
NSDictionary<NSString *,NSString *> *BCCallMakeLinks(NSString *room,NSString *password,NSString *guestID,NSString *label,NSDictionary *o){
    if(!room.length || !guestID.length)return @{};
    NSMutableArray *invite=[NSMutableArray arrayWithObject:qi(@"room",room)];
    if(password.length)[invite addObject:qi(@"password",password)];
    // El invitado solo carga su retorno (Programa + Master menos su voz), no al resto de la sala.
    [invite addObjectsFromArray:@[qi(@"push",guestID),qi(@"view",[@"ret" stringByAppendingString:MRNinjaStreamID(guestID)]),qi(@"label",label.length?label:BCTr(@"Invitado")),
                                  qi(@"quality",[o[@"quality"] description] ?: @"1")]];
    if(![o[@"screenshare"] isEqual:@NO]){
        // Pantalla como flujo aparte con ID fijo: la mesa la recibe en su propia entrada.
        [invite addObjectsFromArray:@[qi(@"screensharebutton",nil),qi(@"screensharetype",@"2"),qi(@"screenshareid",[MRNinjaStreamID(guestID) stringByAppendingString:@"ss"]),
                                      qi(@"screensharequality",[o[@"quality"] integerValue]==2?@"1":@"0")]];
    }
    if([o[@"record"] boolValue])[invite addObject:qi(@"record",nil)];
    if([o[@"proaudio"] boolValue])[invite addObject:qi(@"proaudio",nil)];
    NSString *extra=[o[@"extra"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(extra.length){
        NSURLComponents *x=[NSURLComponents new];x.percentEncodedQuery=[extra stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"?&"]];
        for(NSURLQueryItem *q in x.queryItems) if(q.name.length && ![@[@"room",@"push",@"password",@"view"] containsObject:q.name.lowercaseString])[invite addObject:q];
    }
    NSMutableArray *recv=[NSMutableArray arrayWithObject:qi(@"room",room)];
    if(password.length)[recv addObject:qi(@"password",password)];
    [recv addObjectsFromArray:@[qi(@"view",MRNinjaStreamID(guestID)),qi(@"solo",nil),qi(@"cleanoutput",nil)]];
    if([o[@"proaudio"] boolValue])[recv addObject:qi(@"proaudio",nil)];
    if([o[@"bitrate"] integerValue]>0)[recv addObject:qi(@"videobitrate",[o[@"bitrate"] description])];
    return @{@"invite":ninjaURL(invite).absoluteString,@"director":directorLink(room,password),@"receiver":ninjaURL(recv).absoluteString,@"room":room};
}
NSDictionary<NSString *,NSString *> *BCCallLinks(NSDictionary *settings){
    NSString *receiver=settings[@"url"];NSURLComponents *u=[NSURLComponents componentsWithString:receiver ?: @""];
    NSString *room=nil,*password=nil,*view=nil;
    for(NSURLQueryItem *q in u.queryItems){
        NSString *n=q.name.lowercaseString;
        if([n isEqual:@"room"] || [n isEqual:@"r"])room=q.value;
        else if([@[@"password",@"pass",@"pw",@"p"] containsObject:n])password=q.value;
        else if([n isEqual:@"view"])view=[q.value componentsSeparatedByString:@","].firstObject;
    }
    NSMutableDictionary *out=[NSMutableDictionary dictionary];
    if(receiver.length)out[@"receiver"]=receiver;
    NSString *host=MRIsGuestHost(u.host)?u.host:nil;
    if(room.length){out[@"room"]=room;out[@"director"]=[settings[@"mesaDirector"] length]?settings[@"mesaDirector"]:directorLinkOn(host,room,password);}
    if(room.length && view.length){ // recepción de la pantalla compartida
        NSString *screen=nil;
        for(NSURLQueryItem *q in [NSURLComponents componentsWithString:settings[@"mesaInvite"] ?: @""].queryItems)
            if([@[@"screenshareid",@"ssid"] containsObject:q.name.lowercaseString] && q.value.length)screen=q.value;
        // Sin invitación guardada: vale tanto el enlace original (ID:s) como el regenerado (IDss).
        if(!screen)screen=[NSString stringWithFormat:@"%@:s,%@ss",view,MRNinjaStreamID(view)];
        NSMutableArray *items=[NSMutableArray arrayWithObject:qi(@"room",room)];
        if(password.length)[items addObject:qi(@"password",password)];
        [items addObjectsFromArray:@[qi(@"view",screen),qi(@"solo",nil),qi(@"cleanoutput",nil)]];
        out[@"screen"]=ninjaURLOn(host,items).absoluteString;
    }
    if([settings[@"mesaInvite"] length])out[@"invite"]=settings[@"mesaInvite"];
    else if(room.length && view.length){
        NSString *inv=BCCallMakeLinks(room,password,view,@"Invitado",@{})[@"invite"];
        if(host && inv){NSURLComponents *c=[NSURLComponents componentsWithString:inv];c.host=host;inv=c.string;}
        out[@"invite"]=inv;
    }
    return out;
}

NSDictionary *BCCallNewGuestSettings(NSString *label)
{
    NSString *(^token)(NSString *) = ^NSString *(NSString *prefix) {
        NSString *u = [NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""];
        return [prefix stringByAppendingString:[u substringToIndex:20].lowercaseString];
    };
    NSDictionary *links = BCCallMakeLinks(token(@"bc"), @"", token(@"g"), label.length ? label : @"Invitado",
                                          @{@"quality":@1, @"record":@NO, @"screenshare":@NO, @"proaudio":@NO, @"bitrate":@0, @"extra":@""});
    if (![links[@"receiver"] length] || ![links[@"invite"] length]) return nil;
    return @{@"mesaVideoCall":@YES, @"mesaReturnVideo":@YES, @"url":links[@"receiver"], @"mesaInvite":links[@"invite"], @"mesaDirector":links[@"director"] ?: @"",
             @"width":@1920, @"height":@1080};
}

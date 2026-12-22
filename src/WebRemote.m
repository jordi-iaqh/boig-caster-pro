#import "BCLanguage.h"
#import "WebRemote.h"
#import "ReturnFeed.h"
#import <Network/Network.h>
#import <Security/Security.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>

@implementation BCWebRemote {
    nw_listener_t _listener;
    NSMutableSet *_clients;
    NSString *_secret, *_viewSecret, *_binding, *_address, *_status, *_ip, *_interface;
    NSDictionary *_settings;
    NSString *_codeView, *_codeControl; NSInteger _badCodes; CFAbsoluteTime _pairBlocked;
    BOOL _watching; CFTimeInterval _lastFrame; NSInteger _waiting;   // imagen de Programa: solo se genera mientras alguien la pide
    uint32_t _network, _mask;
}
+ (instancetype)shared { static BCWebRemote *instance; static dispatch_once_t once; dispatch_once(&once,^{instance=[self new];}); return instance; }
+ (NSArray *)interfaces {
    NSMutableArray *result=[NSMutableArray arrayWithObject:@{@"id":@"lo0",@"address":@"127.0.0.1",@"mask":@(0xff000000u),@"name":BCTr(@"Sólo este Mac")}];
    struct ifaddrs *list=NULL; if(getifaddrs(&list)) return result;
    for(struct ifaddrs *i=list;i;i=i->ifa_next) {
        if(!i->ifa_addr || i->ifa_addr->sa_family!=AF_INET || !i->ifa_netmask || !(i->ifa_flags&IFF_UP) || (i->ifa_flags&(IFF_LOOPBACK|IFF_POINTOPOINT))) continue;
        struct sockaddr_in *a=(void *)i->ifa_addr;
        uint32_t ip=ntohl(a->sin_addr.s_addr);
        if((ip>>24)!=10 && (ip>>20)!=0xac1 && (ip>>16)!=0xc0a8 && (ip>>16)!=0xa9fe) continue;
        char addr[INET_ADDRSTRLEN]; inet_ntop(AF_INET,&a->sin_addr,addr,sizeof(addr));
        NSString *name=@(i->ifa_name),*address=@(addr);
        [result addObject:@{@"id":name,@"name":[NSString stringWithFormat:BCTr(@"Red local · %@ · %@"),name,address],
                            @"address":address,@"mask":@(ntohl(((struct sockaddr_in *)i->ifa_netmask)->sin_addr.s_addr))}];
    }
    freeifaddrs(list); return result;
}
- (NSString *)status { return _status ?: BCTr(@"Desactivado"); }
- (NSString *)address { return _address ?: @""; }
- (NSString *)invitation { return _address && _secret ? [NSString stringWithFormat:@"%@/#%@",_address,_secret] : nil; }
- (NSString *)viewInvitation { return _address && _viewSecret ? [NSString stringWithFormat:@"%@/#%@",_address,_viewSecret] : nil; }
- (BOOL)addressIsCurrent {
    if(!_listener) return YES;
    for(NSDictionary *d in self.class.interfaces) if([d[@"id"] isEqual:_interface]) return [d[@"address"] isEqual:_ip];
    return NO;
}
- (void)restart { NSDictionary *s=_settings; _binding=nil; if(s) [self configure:s]; }
static NSString *newSecret(void) {
    unsigned char bytes[24];
    if(SecRandomCopyBytes(kSecRandomDefault,sizeof(bytes),bytes)!=errSecSuccess) return nil;
    return [[[[NSData dataWithBytes:bytes length:sizeof(bytes)] base64EncodedStringWithOptions:0] stringByReplacingOccurrencesOfString:@"+" withString:@"-"] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
}
- (void)rotateKey {
    NSString *control=newSecret(),*view=newSecret();
    if(!control || !view) { [self stop]; _status=BCTr(@"No se pudo crear el enlace de acceso."); return; }
    _secret=control; _viewSecret=view; [self newCodes];
}
- (void)newCodes {
    uint32_t a=arc4random_uniform(1000000),b; do b=arc4random_uniform(1000000); while(b==a);
    _codeView=[NSString stringWithFormat:@"%06u",a]; _codeControl=[NSString stringWithFormat:@"%06u",b]; _badCodes=0;
}
- (void)setPairing:(BOOL)on { if(on && !_pairing)[self newCodes]; _pairing=on; }
- (NSString *)viewCode { return _address && _pairing ? _codeView : nil; }
- (NSString *)controlCode { return _address && _pairing ? _codeControl : nil; }
// Cambia el código de 6 cifras por la clave larga. A los 5 fallos se bloquea un minuto y los códigos cambian.
- (void)pair:(NSData *)body client:(nw_connection_t)c {
    if(CFAbsoluteTimeGetCurrent()<_pairBlocked){[self error:429 client:c];return;}
    id d=[NSJSONSerialization JSONObjectWithData:body options:0 error:nil]; NSString *code=[d isKindOfClass:NSDictionary.class]?d[@"code"]:nil;
    NSString *key=nil;
    if(_pairing && _secret && [code isKindOfClass:NSString.class]) key=[code isEqual:_codeControl]?_secret:[code isEqual:_codeView]?_viewSecret:nil;
    if(key){_badCodes=0;[self reply:200 type:@"application/json" data:[NSJSONSerialization dataWithJSONObject:@{@"key":key} options:0 error:nil] client:c];return;}
    if(_pairing && ++_badCodes>=5){_pairBlocked=CFAbsoluteTimeGetCurrent()+60;[self newCodes];[NSNotificationCenter.defaultCenter postNotificationName:@"BCWebRemoteChanged" object:nil];}
    [self error:403 client:c];
}
- (void)stop {
    if(_listener) nw_listener_cancel(_listener); _listener=nil;
    for(nw_connection_t c in _clients.copy) nw_connection_cancel(c);
    [_clients removeAllObjects]; _address=nil; _secret=nil; _viewSecret=nil; _ip=nil; _status=BCTr(@"Desactivado"); [NSNotificationCenter.defaultCenter postNotificationName:@"BCWebRemoteChanged" object:nil];
}
- (void)configure:(NSDictionary *)settings {
    _settings=settings;
    BOOL enabled=[settings[@"webEnabled"] boolValue]; NSInteger port=[settings[@"webPort"] integerValue] ?: 8088;
    NSString *interface=settings[@"webInterface"] ?: @"lo0";
    NSString *binding=enabled?[NSString stringWithFormat:@"%@/%ld",interface,(long)port]:@"";
    if([binding isEqual:_binding] && (!enabled || _listener)) return;
    [self stop]; _binding=binding; if(!enabled) return;
    NSDictionary *device=nil;
    for(NSDictionary *d in self.class.interfaces) if([interface isEqual:d[@"id"]]) {device=d;break;}
    if(!device || port<1024 || port>65535) { _status=BCTr(@"Revisa la interfaz de red y el puerto."); return; }
    NSString *ip=device[@"address"]; _mask=[device[@"mask"] unsignedIntValue]; _network=ntohl(inet_addr(ip.UTF8String))&_mask;
    _ip=ip; _interface=interface;
    [self rotateKey]; if(!_secret) return;
    nw_parameters_t p=nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL,NW_PARAMETERS_DEFAULT_CONFIGURATION);
    nw_parameters_set_local_endpoint(p,nw_endpoint_create_host(ip.UTF8String,[@(port) stringValue].UTF8String));
    nw_listener_t listener=nw_listener_create(p); if(!listener){_status=BCTr(@"No se pudo crear el servidor.");return;}
    _clients=[NSMutableSet new]; _listener=listener; _status=BCTr(@"Iniciando…");
    nw_listener_set_queue(listener,dispatch_get_main_queue());
    __weak BCWebRemote *weakSelf=self; __weak nw_listener_t weakListener=listener;
    nw_listener_set_state_changed_handler(listener,^(nw_listener_state_t state,nw_error_t error){
        BCWebRemote *me=weakSelf; if(!me || !weakListener || me->_listener!=weakListener) return;
        if(state==nw_listener_state_ready){me->_address=[NSString stringWithFormat:@"http://%@:%ld",ip,(long)port];me->_status=BCTr(@"Escuchando");}
        if(state==nw_listener_state_failed){[me stop];me->_status=BCTr(@"No se pudo abrir la dirección. Comprueba el puerto y pulsa Reintentar.");}
        [NSNotificationCenter.defaultCenter postNotificationName:@"BCWebRemoteChanged" object:nil];
    });
    nw_listener_set_new_connection_handler(listener,^(nw_connection_t c){ BCWebRemote *me=weakSelf; if(!me || me->_listener!=weakListener) nw_connection_cancel(c); else [me accept:c]; });
    nw_listener_start(listener);
}
- (void)accept:(nw_connection_t)c {
    nw_endpoint_t ep=nw_connection_copy_endpoint(c); const struct sockaddr *addr=nw_endpoint_get_address(ep);
    struct sockaddr_in fallback={.sin_family=AF_INET};
    if(!addr && nw_endpoint_get_type(ep)==nw_endpoint_type_host){const char *name=nw_endpoint_get_hostname(ep);if(name && inet_pton(AF_INET,name,&fallback.sin_addr)==1)addr=(struct sockaddr *)&fallback;}
    if(!addr || addr->sa_family!=AF_INET || (ntohl(((const struct sockaddr_in *)addr)->sin_addr.s_addr)&_mask)!=_network || _clients.count>=64){nw_connection_cancel(c);return;}
    [_clients addObject:c]; nw_connection_set_queue(c,dispatch_get_main_queue()); nw_connection_start(c);
    __weak nw_connection_t weak=c;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC),dispatch_get_main_queue(),^{ nw_connection_t client=weak; if(client && [self->_clients containsObject:client]) [self finish:client]; });
    [self receive:c bytes:[NSMutableData new]];
}
- (void)finish:(nw_connection_t)c { [_clients removeObject:c]; nw_connection_cancel(c); }
- (void)reply:(NSInteger)code type:(NSString *)type data:(NSData *)body client:(nw_connection_t)c { [self reply:code type:type extra:@"" data:body client:c]; }
- (void)reply:(NSInteger)code type:(NSString *)type extra:(NSString *)extra data:(NSData *)body client:(nw_connection_t)c {
    NSString *status=@{@200:@"OK",@204:@"No Content",@429:@"Too Many Requests",@503:@"Service Unavailable",@400:@"Bad Request",@401:@"Unauthorized",@403:@"Forbidden",@404:@"Not Found",@409:@"Conflict",@413:@"Payload Too Large"}[@(code)] ?: @"Error";
    NSString *headers=[NSString stringWithFormat:@"HTTP/1.1 %ld %@\r\nContent-Type: %@\r\nContent-Length: %lu\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nContent-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' blob:; frame-ancestors 'none'; base-uri 'none'\r\n%@Connection: close\r\n\r\n",(long)code,status,type,(unsigned long)body.length,extra];
    NSMutableData *packet=[[headers dataUsingEncoding:NSUTF8StringEncoding] mutableCopy]; if(body) [packet appendData:body];
    dispatch_data_t out=dispatch_data_create(packet.bytes,packet.length,dispatch_get_main_queue(),^{(void)packet;});
    nw_connection_send(c,out,NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT,true,^(nw_error_t err){[self finish:c];});
}
- (void)error:(NSInteger)status client:(nw_connection_t)c { [self reply:status type:@"text/plain" data:nil client:c]; }
- (void)receive:(nw_connection_t)c bytes:(NSMutableData *)bytes {
    nw_connection_receive(c,1,8192,^(dispatch_data_t data,nw_content_context_t context,bool complete,nw_error_t error){
        if(![self->_clients containsObject:c]) return;
        if(error || !data){[self finish:c];return;}
        dispatch_data_apply(data,^bool(dispatch_data_t r,size_t off,const void *ptr,size_t size){[bytes appendBytes:ptr length:size];return true;});
        if(bytes.length>24576){[self error:413 client:c];return;}
        NSRange split=[bytes rangeOfData:[@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding] options:0 range:NSMakeRange(0,bytes.length)];
        if(split.location==NSNotFound){if(complete || bytes.length>8192) [self error:400 client:c]; else [self receive:c bytes:bytes];return;}
        NSString *head=[[NSString alloc] initWithData:[bytes subdataWithRange:NSMakeRange(0,split.location)] encoding:NSASCIIStringEncoding];
        NSArray *lines=[head componentsSeparatedByString:@"\r\n"]; NSArray *route=[lines.firstObject componentsSeparatedByString:@" "];
        if(route.count!=3){[self error:400 client:c];return;}
        NSMutableDictionary *headers=[NSMutableDictionary new];
        for(NSUInteger i=1;i<lines.count;i++){NSString *line=lines[i]; NSRange sep=[line rangeOfString:@":"];
            if(sep.location==NSNotFound){[self error:400 client:c];return;}
            NSString *key=[[line substringToIndex:sep.location] lowercaseString]; if(headers[key]){[self error:400 client:c];return;}
            headers[key]=[[line substringFromIndex:NSMaxRange(sep)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];}
        NSString *len=headers[@"content-length"] ?: @"0";
        if(headers[@"transfer-encoding"] || !len.length || len.length>5 || [len rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location!=NSNotFound || len.integerValue>16384){[self error:400 client:c];return;}
        NSUInteger offset=NSMaxRange(split),needed=offset+len.integerValue;
        if(bytes.length<needed){if(complete) [self error:400 client:c]; else [self receive:c bytes:bytes];return;}
        if(bytes.length!=needed){[self error:400 client:c];return;}
        [self serve:route headers:headers body:[bytes subdataWithRange:NSMakeRange(offset,len.integerValue)] client:c];
    });
}
// Un fotograma JPEG más nuevo que `seq`. El navegador pide el siguiente al recibir este: con mala wifi baja el ritmo, no se acumula retraso.
- (void)frameAfter:(NSInteger)seq client:(nw_connection_t)c {
    if(_waiting>=16){[self error:503 client:c];return;}
    _lastFrame=CFAbsoluteTimeGetCurrent();
    if(!_watching){_watching=YES;[BCProgramFeed.shared addViewer];[self checkWatching];}
    _waiting++;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        uint64_t n=(uint64_t)seq; NSData *jpeg=[BCProgramFeed.shared waitForFrameAfter:&n timeout:2];
        dispatch_async(dispatch_get_main_queue(),^{
            self->_waiting--;
            if(!jpeg && self->_watching){[BCProgramFeed.shared removeViewer];[BCProgramFeed.shared addViewer];}   // el motor pudo reiniciarse: se vuelve a enganchar
            if(![self->_clients containsObject:c]) return;
            if(jpeg) [self reply:200 type:@"image/jpeg" extra:[NSString stringWithFormat:@"X-Seq: %llu\r\n",n] data:jpeg client:c]; else [self error:204 client:c];
        });
    });
}
- (void)checkWatching {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if(CFAbsoluteTimeGetCurrent()-self->_lastFrame<5 || self->_waiting>0){[self checkWatching];return;}
        self->_watching=NO;[BCProgramFeed.shared removeViewer];
    });
}
- (void)serve:(NSArray *)route headers:(NSDictionary *)headers body:(NSData *)body client:(nw_connection_t)c {
    NSString *path=route[1]; BOOL get=[route[0] isEqual:@"GET"];
    if(get && ([path isEqual:@"/"] || [path isEqual:@"/control.js"])) {
        NSString *ext=[path isEqual:@"/"]?@"html":@"js"; NSURL *file=[NSBundle.mainBundle URLForResource:@"control" withExtension:ext];
        NSData *data=file?[NSData dataWithContentsOfURL:file]:nil;
        [self reply:data?200:404 type:[ext isEqual:@"js"]?@"text/javascript; charset=utf-8":@"text/html; charset=utf-8" data:data client:c];return;
    }
    if([route[0] isEqual:@"POST"] && [path isEqual:@"/api/pair"]){
        if(headers[@"origin"] && ![headers[@"origin"] isEqual:self.address]){[self error:403 client:c];return;}
        [self pair:body client:c];return;
    }
    NSString *auth=headers[@"authorization"] ?: @"";
    BOOL control=_secret && [auth isEqual:[@"Bearer " stringByAppendingString:_secret]];
    BOOL view=_viewSecret && [auth isEqual:[@"Bearer " stringByAppendingString:_viewSecret]];
    if(!control && !view){[self error:401 client:c];return;}
    NSURLComponents *url=[NSURLComponents componentsWithString:[@"http://x" stringByAppendingString:path]]; path=url.path ?: @"";
    NSInteger known=-1; for(NSURLQueryItem *q in url.queryItems) if([q.name isEqual:@"n"]) known=q.value.integerValue;
    if(get && [path isEqual:@"/api/state"] && self.snapshot){
        NSMutableDictionary *s=[self.snapshot() mutableCopy]; s[@"control"]=@(control);
        if(!control) s=[@{@"control":@NO,@"record":s[@"record"] ?: @NO,@"iso":s[@"iso"] ?: @NO,@"prompter":s[@"prompter"] ?: @NO} mutableCopy];   // solo lo justo para el aviso de REC
        [self reply:200 type:@"application/json" data:[NSJSONSerialization dataWithJSONObject:s options:0 error:nil] client:c];return;
    }
    if(get && [path isEqual:@"/api/prompter"] && self.prompter){[self reply:200 type:@"application/json" data:[NSJSONSerialization dataWithJSONObject:self.prompter(known) options:0 error:nil] client:c];return;}
    if(get && [path isEqual:@"/api/frame"]){[self frameAfter:MAX(0,known) client:c];return;}
    if(!control){[self error:403 client:c];return;}   // el enlace «solo ver» no puede mandar nada
    if([route[0] isEqual:@"POST"] && [path isEqual:@"/api/action"]) {
        if(headers[@"origin"] && ![headers[@"origin"] isEqual:self.address]){[self error:403 client:c];return;}
        id event=[NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
        BOOL ok=[event isKindOfClass:NSDictionary.class] && self.command && self.command(event);
        [self reply:ok?200:409 type:@"application/json" data:[(ok?@"true":@"false") dataUsingEncoding:NSUTF8StringEncoding] client:c];return;
    }
    [self error:404 client:c];
}
@end

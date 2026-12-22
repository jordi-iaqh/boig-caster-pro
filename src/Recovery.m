#import "BCLanguage.h"
#import "Recovery.h"
#import <CommonCrypto/CommonDigest.h>
#include <sys/file.h>
#include <fcntl.h>
#include <unistd.h>

@implementation BCRecovery {
    MREngine *_engine;
    NSString *_current,*_previous,*_legacy,*_status;
    NSDictionary *_layout;
    int _lock;
    BOOL _failed,_protect;
}
- (instancetype)initWithEngine:(MREngine *)engine {
    if(!(self=[super init]))return nil;
    _engine=engine;_lock=-1;
    NSString *dir=[engine.supportDir stringByAppendingPathComponent:@"Recuperacion"];
    _current=[dir stringByAppendingPathComponent:@"actual.mesapreset"];
    _previous=[dir stringByAppendingPathComponent:@"anterior.mesapreset"];
    _legacy=[engine.supportDir stringByAppendingPathComponent:@"autosave.mesapreset"];
    BOOL created=[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    if(created)_lock=open([dir stringByAppendingPathComponent:@"sesion.lock"].fileSystemRepresentation,O_CREAT|O_RDWR|O_CLOEXEC,0600);
    if(_lock<0 || flock(_lock,LOCK_EX|LOCK_NB)!=0){
        if(_lock>=0){close(_lock);_lock=-1;}
        _failed=YES;_status=BCTr(@"Autoguardado inactivo · carpeta ocupada o inaccesible");
    }else _status=BCTr(@"Pendiente del primer autoguardado");
    return self;
}
- (void)dealloc {if(_lock>=0)close(_lock);}
- (void)allowNewSession { _protect=NO; }
static NSString *digest(NSDictionary *preset){
    NSData *bytes=[NSJSONSerialization dataWithJSONObject:preset options:NSJSONWritingSortedKeys error:nil];
    if(!bytes)return nil;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];CC_SHA256(bytes.bytes,(CC_LONG)bytes.length,hash);
    return [[NSData dataWithBytes:hash length:sizeof(hash)] base64EncodedStringWithOptions:0];
}
static NSDictionary *verified(NSData *bytes){
    if(!bytes)return nil;
    id object=[NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
    if(![object isKindOfClass:NSDictionary.class] || ![object[@"format"] isEqual:@"mesa-realizacion-preset"] || ![object[@"inputs"] isKindOfClass:NSArray.class])return nil;
    NSMutableDictionary *snapshot=[object mutableCopy];NSString *expected=snapshot[@"recoveryDigest"];
    [snapshot removeObjectForKey:@"recoveryDigest"];
    return expected && [expected isEqual:digest(snapshot)]?snapshot:nil;
}
- (void)restore {
    if(!_engine.started)return;
    BOOL found=NO;
    for(NSString *path in @[_current,_previous,_legacy]){
        if(![NSFileManager.defaultManager fileExistsAtPath:path])continue;
        found=YES;
        NSDictionary *s=nil;
        if(![path isEqual:_legacy]){
            s=verified([NSData dataWithContentsOfFile:path]);if(!s)continue;
        }
        if(!s){
            NSData *data=[NSData dataWithContentsOfFile:path];
            if(data)s=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        }
        if(![s isKindOfClass:NSDictionary.class] || ![s[@"inputs"] isKindOfClass:NSArray.class])continue;
        BOOL readable=YES;
        for(id input in s[@"inputs"]){
            if(![input isKindOfClass:NSDictionary.class] || ![input[@"kind"] isKindOfClass:NSString.class] || ![input[@"title"] isKindOfClass:NSString.class] || ![input[@"obs_settings"] isKindOfClass:NSString.class]){readable=NO;break;}
        }
        if(!readable)continue;
        if([_engine loadPresetFrom:path]){
            if(_engine.inputs.count!=[s[@"inputs"] count]){
                _protect=YES;_failed=YES;_status=BCTr(@"Restauración parcial · copia original protegida");return;
            }
            _layout=[s[@"workspace"] isKindOfClass:NSDictionary.class]?s[@"workspace"]:nil;
            if(_lock>=0) _status=[path isEqual:_previous]?BCTr(@"Sesión restaurada desde la copia anterior"):
                [path isEqual:_legacy]?BCTr(@"Sesión recuperada de la versión anterior"):BCTr(@"Sesión restaurada");
            return;
        }
    }
    if(found){_protect=YES;_failed=YES;_status=BCTr(@"Copia ilegible · abre un preset o crea uno nuevo");}
}
- (BOOL)saveLayout:(NSDictionary *)layout {
    if(_lock<0 || _protect || !_engine.started)return NO;
    NSMutableDictionary *snapshot=[[_engine presetForPath:_current] mutableCopy];
    if(!snapshot){_failed=YES;_status=BCTr(@"Fallo al preparar el autoguardado");return NO;}
    snapshot[@"workspace"]=layout;
    NSString *hash=digest(snapshot);
    NSData *old=[NSData dataWithContentsOfFile:_current];NSDictionary *known=verified(old);
    BOOL ok=hash!=nil;
    if(ok && ![known isEqual:snapshot]){
        // Finish the previous generation before replacing the current one. Both renames are atomic.
        if(known)ok=[old writeToFile:_previous options:NSDataWritingAtomic error:nil];
        snapshot[@"recoveryDigest"]=hash;
        NSData *bytes=ok?[NSJSONSerialization dataWithJSONObject:snapshot options:NSJSONWritingSortedKeys error:nil]:nil;
        ok=bytes && [bytes writeToFile:_current options:NSDataWritingAtomic error:nil];
    }
    _failed=!ok;
    if(ok){
        NSDateFormatter *time=[NSDateFormatter new];time.dateFormat=@"HH:mm:ss";
        _status=[BCTr(@"Sesión protegida · ") stringByAppendingString:[time stringFromDate:NSDate.date]];
    }else _status=BCTr(@"Fallo de autoguardado · comprueba el disco");
    return ok;
}
@end

#import "LoadAlerts.h"
#import "BCLanguage.h"

@implementation BCLoadAlerts {
    double _since[4],_until[4],_dropUntil;
    NSUInteger _generation;
    NSInteger _drops;
}
+ (instancetype)shared {
    static BCLoadAlerts *a;static dispatch_once_t once;
    dispatch_once(&once,^{a=[BCLoadAlerts new];});return a;
}
// Ignore short spikes and keep a warning visible across brief dips.
- (BOOL)sustained:(int)i high:(BOOL)high time:(double)t {
    if(!high)_since[i]=0;
    else if(!_since[i])_since[i]=t;
    else if(t-_since[i]>=3)_until[i]=t+2;
    return t<_until[i];
}
- (void)update:(BCLoadSample)s encoder:(NSString *)message advice:(NSString *)advice {
    BOOL cpu=[self sustained:0 high:s.cpu>=80 time:s.now];
    BOOL gpu=[self sustained:1 high:s.gpu>=85 time:s.now];
    BOOL ram=[self sustained:2 high:s.memory time:s.now];
    BOOL late=[self sustained:3 high:s.render time:s.now];
    if(!s.active || s.generation!=_generation || s.drops<_drops){_dropUntil=0;_drops=0;}
    if(s.active && s.drops>_drops)_dropUntil=s.now+6;
    _generation=s.generation;_drops=s.active?s.drops:0;
    NSMutableArray *lines=[NSMutableArray array];
    if(s.failed)[lines addObject:BCTr(@"Fallo de grabación. Comprueba los archivos y el disco antes de reiniciar REC.")];
    if(s.stalled && s.active)[lines addObject:BCTr(@"La grabación no avanza. Comprueba el disco y su conexión sin desconectarlo.")];
    if(s.freeGB>=0 && s.freeGB<=s.reserve && (s.reserve>0 || s.freeGB==0))
        [lines addObject:[NSString stringWithFormat:BCTr(@"Disco · %.1f GB libres. Evita nuevas grabaciones y revisa el destino."),s.freeGB]];
    if(s.encoder>=2 && message.length)[lines addObject:message];
    if(s.now<_dropUntil)[lines addObject:[NSString stringWithFormat:BCTr(@"REC · Fotogramas perdidos en la sesión: %ld. Revisa disco y codificación."),(long)s.drops]];
    if(s.hot)[lines addObject:BCTr(@"Temperatura alta. Mejora la ventilación y pausa tareas ajenas al directo.")];
    _critical=lines.count>0;
    if(s.encoder==1 && message.length)[lines addObject:message];
    if(s.encoder && advice.length)[lines addObject:advice];
    if(ram)[lines addObject:BCTr(@"Presión de memoria. Cierra apps y pestañas que no estés usando.")];
    if(late && s.render)[lines addObject:BCTr(@"Render retrasado. Evita añadir efectos y vídeos simultáneos.")];
    if(gpu && s.gpu>=0)[lines addObject:BCTr(@"Carga gráfica alta. Pausa previsualizaciones y efectos que no estén en uso.")];
    if(cpu)[lines addObject:s.appCPU<s.cpu*.5 ?
        BCTr(@"CPU alta fuera de Pro. Pausa otras exportaciones o procesos intensivos.") :
        s.multi ? BCTr(@"CPU alta. Evita añadir más cámaras a MultiCorder.") :
        BCTr(@"CPU alta. Pausa vídeos fuera de uso y evita añadir salidas.")];
    _first=lines.firstObject;
    _details=lines.count?[lines componentsJoinedByString:@"\n"]:nil;
}
@end

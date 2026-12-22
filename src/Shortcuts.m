#import "Shortcuts.h"
#import "BCLanguage.h"

static NSDictionary *keyNames(void) {
    static NSDictionary *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{@"izquierda":@"left", @"derecha":@"right", @"arriba":@"up", @"abajo":@"down",
                  @"espacio":@"space", @"intro":@"return", @"inicio":@"home", @"fin":@"end",
                  @"págarriba":@"pageup", @"págabajo":@"pagedown", @"más":@"plus",
                  @"numintro":@"numenter", @"nummás":@"numplus"};
    });
    return names;
}

NSString *BCShortcutLabel(NSString *key) {
    if (!BCUsesEnglish() || !key.length) return key;
    NSMutableArray *parts = [[key componentsSeparatedByString:@"+"] mutableCopy];
    NSString *localized = keyNames()[parts.lastObject];
    if (!localized) return key;
    parts[parts.count-1] = localized;
    return [parts componentsJoinedByString:@"+"];
}

#import "ControlSurface.h"
static NSDictionary *legacyFixedKeys(void) {
    NSMutableDictionary *d=[@{@"Cut (alternativo)":@"espacio",@"Fade (alternativo)":@"intro",@"Fade (teclado numérico)":@"numintro"} mutableCopy];
    for(int i=1;i<=9;i++) d[[NSString stringWithFormat:@"Entrada %d a Preview",i]]=@(i).stringValue;
    return d;
}
// Entradas con atajo propio (como vMix: cada entrada puede tener sus teclas).
static const int kKeyInputs = 12;
// Acciones de teclado además de las de la botonera/MIDI.
NSArray<NSString *> *BCMarkerActions(void) {
    return @[@"Marcar buena toma",@"Marcar error",@"Marcar repetición",@"Marcar Short",@"Marcar capítulo",@"Marcar nota",@"Short · últimos 15 s",@"Short · últimos 30 s",@"Short · últimos 60 s"];
}
static NSDictionary *markerKeys(void) {
    NSMutableDictionary *d=[NSMutableDictionary dictionary];
    int i=1;
    for(NSString *action in BCMarkerActions())d[action]=[NSString stringWithFormat:@"ctrl+shift+%d",i++];
    return d;
}
static NSArray<NSString *> *extraActions(void) {
    NSMutableArray *a=[@[@"Audio de la entrada en Preview",@"Audio de la entrada en Programa",@"Master de la entrada en Preview",@"Master de la entrada en Programa",
                         @"Reproducir/Pausa en Preview",@"Reproducir/Pausa en Programa",@"Reiniciar clip en Preview",@"Reiniciar clip en Programa",@"Stop en Preview",@"Loop en Preview",
                         @"STREAM 1",@"STREAM 2",@"STREAM 3",@"Mostrar/ocultar mezclador de audio",@"Diapositiva siguiente",@"Diapositiva anterior"] mutableCopy];
    for(int i=1;i<=kKeyInputs;i++){
        [a addObject:[NSString stringWithFormat:@"Audio entrada %d",i]];
        [a addObject:[NSString stringWithFormat:@"Master entrada %d",i]];
        [a addObject:[NSString stringWithFormat:@"Entrada %d a Programa",i]];
    }
    for(int i=10;i<=kKeyInputs;i++)[a addObject:[NSString stringWithFormat:@"Entrada %d a Preview",i]];
    [a addObjectsFromArray:BCMarkerActions()];
    return a;
}
NSArray<NSString *> *BCKeyboardActions(void) {
    NSArray *legacy=[legacyFixedKeys().allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    return [[BCControlSurface.actions arrayByAddingObjectsFromArray:legacy] arrayByAddingObjectsFromArray:extraActions()];
}
NSDictionary *BCMigrateKeys(NSDictionary *keys) {
    NSMutableDictionary *result=[keys mutableCopy] ?: [NSMutableDictionary new];
    for(NSString *action in keys) {
        NSString *canonical=BCShortcut(keys[action]);
        if(canonical) result[action]=canonical;
    }
    NSMutableDictionary *legacy=legacyFixedKeys().mutableCopy;
    [legacy addEntriesFromDictionary:markerKeys()];
    for(NSString *action in legacy) if(!result[action])
        result[action]=[result.allValues containsObject:legacy[action]] ? @"" : legacy[action];
    return result;
}
NSDictionary *BCDefaultKeys(void) {
    NSMutableDictionary *d=[@{@"Cut":@"c",@"Fade":@"f",@"Merge":@"m",@"FTB":@"b",@"Preview anterior":@"izquierda",@"Preview siguiente":@"derecha",@"Record":@"shift+r",@"MultiCorder":@"shift+i",@"Diapositiva siguiente":@"págabajo",@"Diapositiva anterior":@"págarriba"} mutableCopy];
    for(int i=1;i<=8;i++) d[[NSString stringWithFormat:@"Overlay %d",i]]=[NSString stringWithFormat:@"alt+%d",i];
    [d addEntriesFromDictionary:@{@"Quick Play":@"p",@"Slide":@"s",@"Swipe":@"w",@"Luma Wipe":@"l",@"Stinger 1":@"shift+1",@"Stinger 2":@"shift+2"}];
    [d addEntriesFromDictionary:legacyFixedKeys()];
    [d addEntriesFromDictionary:markerKeys()];
    return d;
}
NSString *BCShortcut(NSString *text) {
    if(![text isKindOfClass:NSString.class]) return nil;
    NSArray *parts=[[[text lowercaseString] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] componentsSeparatedByString:@"+"];
    NSString *base=parts.lastObject;
    if (BCUsesEnglish() && base.length > 1) base = [keyNames() allKeysForObject:base].firstObject ?: base;
    NSMutableSet *mods=[NSMutableSet new];
    for(NSUInteger i=0;i+1<parts.count;i++) {
        if(![@[@"shift",@"ctrl",@"alt",@"cmd"] containsObject:parts[i]] || [mods containsObject:parts[i]]) return nil;
        [mods addObject:parts[i]];
    }
    BOOL printable=base.length==1 && ![NSCharacterSet.controlCharacterSet characterIsMember:[base characterAtIndex:0]] && ![base isEqual:@" "];
    BOOL function=NO;
    for(int i=1;i<=20;i++) if([base isEqual:[NSString stringWithFormat:@"f%d",i]]) function=YES;
    NSArray *special=@[@"izquierda",@"derecha",@"arriba",@"abajo",@"espacio",@"intro",@"tab",@"inicio",@"fin",@"págarriba",@"págabajo",@"más",
                       @"num0",@"num1",@"num2",@"num3",@"num4",@"num5",@"num6",@"num7",@"num8",@"num9",@"numintro",@"nummás",@"num-",@"num*",@"num/",@"num.",@"num="];
    if(!printable && !function && ![special containsObject:base]) return nil;
    if([mods containsObject:@"cmd"] && [@[@"q",@"w",@",",@"o",@"s",@"h",@"m",@"a",@"c",@"v",@"x",@"z",@"tab"] containsObject:base])return nil;
    NSMutableArray *out=[NSMutableArray new];
    for(NSString *mod in @[@"cmd",@"ctrl",@"alt",@"shift"]) if([mods containsObject:mod]) [out addObject:mod];
    [out addObject:base]; return [out componentsJoinedByString:@"+"];
}
NSString *BCEventShortcut(NSEvent *event) {
    NSDictionary *pad=@{@82:@"num0",@83:@"num1",@84:@"num2",@85:@"num3",@86:@"num4",@87:@"num5",@88:@"num6",@89:@"num7",@91:@"num8",@92:@"num9",@76:@"numintro",@69:@"nummás",@78:@"num-",@67:@"num*",@75:@"num/",@65:@"num.",@81:@"num="};
    NSString *c=pad[@(event.keyCode)] ?: [event charactersByApplyingModifiers:0];
    if(!c.length)return nil;
    if(c.length==1){
        unichar u=[c characterAtIndex:0];
        if(u>=NSF1FunctionKey && u<=NSF20FunctionKey)c=[NSString stringWithFormat:@"f%d",u-NSF1FunctionKey+1];
        else c=@{@(NSLeftArrowFunctionKey):@"izquierda",@(NSRightArrowFunctionKey):@"derecha",@(NSUpArrowFunctionKey):@"arriba",@(NSDownArrowFunctionKey):@"abajo",
                 @(NSHomeFunctionKey):@"inicio",@(NSEndFunctionKey):@"fin",@(NSPageUpFunctionKey):@"págarriba",@(NSPageDownFunctionKey):@"págabajo",
                 @32:@"espacio",@13:@"intro",@9:@"tab",@43:@"más"}[@(u)] ?: c;
    }
    NSMutableArray *parts=[NSMutableArray new];
    if(event.modifierFlags & NSEventModifierFlagCommand) [parts addObject:@"cmd"];
    if(event.modifierFlags & NSEventModifierFlagControl) [parts addObject:@"ctrl"];
    if(event.modifierFlags & NSEventModifierFlagOption) [parts addObject:@"alt"];
    if(event.modifierFlags & NSEventModifierFlagShift) [parts addObject:@"shift"];
    [parts addObject:c]; return BCShortcut([parts componentsJoinedByString:@"+"]);
}

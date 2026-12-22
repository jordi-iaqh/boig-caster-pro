#import "BCLanguage.h"
// Asistente Boig. Ver AssistantPanel.h.
#import "AssistantPanel.h"
#import <AVFoundation/AVFoundation.h>
#import "Assistant.h"
#import "AIModels.h"
#import "Voice.h"
#import "Engine.h"
#import "Compositions.h"
#import "SystemStats.h"
#import "BusOutputs.h"
#import "TitleDesigner.h"
#import "GuestInput.h"

#pragma mark Lo que ve la IA

static NSString *plain(NSString *s) { return [s stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch locale:nil].lowercaseString; }

static NSString *kindWord(MRInput *i) {
    if (BCCompositionInfo(i)) return @"composición";
    if (i.kind == MRInputKindTitle) return [i.settingsSnapshot[@"bcMotion"] length] ? @"rótulo animado" : @"texto";
    if (i.kind == MRInputKindBrowser) return [i.categoryName isEqual:@"Invitados"] ? @"invitado (videollamada)" : @"web";
    switch (i.kind) {
        case MRInputKindCamera: return @"cámara"; case MRInputKindVideoFile: return @"vídeo"; case MRInputKindImage: return @"imagen";
        case MRInputKindColour: return @"color"; case MRInputKindScreen: return @"captura de pantalla"; case MRInputKindAudio: return @"audio";
        case MRInputKindSRT: return @"SRT"; default: return @"otro";
    }
}
static NSString *colourName(uint32_t abgr) {
    CGFloat r = (abgr & 0xFF) / 255.0, g = ((abgr >> 8) & 0xFF) / 255.0, b = ((abgr >> 16) & 0xFF) / 255.0, h, sat, bri, a;
    [[NSColor colorWithSRGBRed:r green:g blue:b alpha:1] getHue:&h saturation:&sat brightness:&bri alpha:&a];
    NSString *hex = [NSString stringWithFormat:@"#%02X%02X%02X", (int)(r * 255), (int)(g * 255), (int)(b * 255)];
    if (bri < .12) return [hex stringByAppendingString:@" negro"];
    if (sat < .12) return [hex stringByAppendingString:bri > .9 ? @" blanco" : @" gris"];
    NSArray *names = @[@[@15, @"rojo"], @[@40, @"naranja"], @[@65, @"amarillo"], @[@160, @"verde"], @[@195, @"turquesa"], @[@250, @"azul"], @[@290, @"violeta"], @[@330, @"rosa"], @[@361, @"rojo"]];
    for (NSArray *n in names) if (h * 360 < [n[0] doubleValue]) return [NSString stringWithFormat:@"%@ %@%@", hex, n[1], bri < .45 ? @" oscuro" : @""];
    return hex;
}
static NSString *sourceHint(MRInput *i) {
    NSDictionary *s = i.settingsSnapshot;
    if (i.kind == MRInputKindColour && s[@"color"]) return colourName([s[@"color"] unsignedIntValue]);
    if (i.listFiles.count > 1) return [NSString stringWithFormat:BCTr(@"lista de %lu vídeos"), (unsigned long)i.listFiles.count];
    for (NSString *k in @[@"local_file", @"file"]) if ([s[k] length]) return [s[k] lastPathComponent];
    if ([s[@"bcMotion"] length]) return [[s[@"bcMotion"] lastPathComponent] stringByDeletingPathExtension];
    if ([s[@"url"] length]) return [NSURL URLWithString:s[@"url"]].host ?: @"";
    if ([s[@"text"] length]) { NSString *t = [s[@"text"] stringByReplacingOccurrencesOfString:@"\n" withString:@" "]; return t.length > 30 ? [[t substringToIndex:30] stringByAppendingString:@"…"] : t; }
    if ([s[@"device_name"] length]) return s[@"device_name"];
    return @"";
}
static NSString *busList(MRInput *i) {
    NSMutableArray *b = [NSMutableArray array];
    for (NSUInteger k = 0; k < 6; k++) if ([i onBus:k]) [b addObject:k ? BCBusOutputs.busLetters[k] : @"Master"];
    return b.count ? [b componentsJoinedByString:@"+"] : @"ningún bus";
}
static NSString *inputsContext(void) {
    MREngine *e = MREngine.shared;
    if (!e.inputs.count) return @"ENTRADAS: ninguna todavía.";
    NSMutableString *s = [NSMutableString stringWithString:@"ENTRADAS ([número] «nombre» — tipo (origen) · categoría · estado):\n"];
    for (MRInput *i in e.inputs) {
        NSMutableArray *st = [NSMutableArray array];
        if (e.programInput == i) [st addObject:@"en Programa"]; else if (e.previewInput == i) [st addObject:@"en Previo"];
        for (int c = 1; c <= 8; c++) if ([e overlayInput:c] == i) [st addObject:[NSString stringWithFormat:@"en overlay %d", c]];
        if ([i.settingsSnapshot[@"mesaCollapsed"] boolValue]) [st addObject:@"plegada"];
        if (i.volmeter) [st addObject:[e isMuted:i] ? [NSString stringWithFormat:@"audio apagado (%@)", busList(i)] : [NSString stringWithFormat:@"audio %.0f%% a %@", [e volumeOf:i] * 100, busList(i)]];
        else [st addObject:@"sin audio"];
        NSString *hint = sourceHint(i);
        [s appendFormat:@"[%ld] «%@» — %@%@ · %@%@\n", (long)i.number, i.title, kindWord(i), hint.length ? [NSString stringWithFormat:@" (%@)", hint] : @"",
            i.categoryName, st.count ? [@" · " stringByAppendingString:[st componentsJoinedByString:@", "]] : @""];
    }
    return s;
}

// Mbps aproximados a 1080p 30 fps.
static double formatMbps(NSString *format, BOOL high) {
    NSDictionary *m = @{@"ProRes 422 Proxy": @45, @"ProRes 422 LT": @102, @"ProRes 422": @147, @"ProRes 422 HQ": @220, };
    return [m[format] doubleValue] ?: 147;
}
static double fpsValue(void) { return [[MREngine.generalSettings[@"fps"] description] stringByReplacingOccurrencesOfString:@"," withString:@"."].doubleValue ?: 30; }

NSString *BCConfigurationSummary(void) {
    MREngine *e = MREngine.shared; NSDictionary *g = MREngine.generalSettings, *r = e.recordSettings;
    BCSystemStats *st = BCSystemStats.shared;
    NSMutableString *s = [NSMutableString string];
    [s appendFormat:@"Producción: %@p a %@ fps, escalado %@, autoguardado cada %@ s, pausa de vídeos tras la transición: %@.\n",
        g[@"height"], g[@"fps"], g[@"scaling"], g[@"autosave"], [g[@"pauseAfterTransition"] boolValue] ? @"sí" : @"no"];
    NSString *format = [MREngine.fileFormats containsObject:r[@"format"]] ? r[@"format"] : @"ProRes 422";
    BOOL uhd = [r[@"resolution"] intValue] == 2160 || [g[@"height"] intValue] >= 2160;
    double mbps = formatMbps(format, [r[@"quality"] isEqual:@"Alta"]) * fpsValue() / 30 * (uhd ? 4 : 1);
    if([format hasSuffix:@"/ MP4"] || [r[@"format"] isEqual:@"MP4"]){
        format=[r[@"format"] isEqual:@"MP4"]?@"H.264 / MP4":format;
        BOOL high=[r[@"quality"] isEqual:@"Alta"], upscale=uhd && [g[@"height"] intValue]<2160;
        mbps=([r[@"fileKbps"] intValue]/1000. ?: (upscale?(high?80:45):(high?20:10)))+.192;
    }
    [s appendFormat:@"Grabación de Programa: %@, calidad %@, %@p, audio del bus %@, carpeta «%@», cortes cada %@ min (0 = sin cortes). Ocupa unos %.2f GB por hora.\n",
        format, r[@"quality"], r[@"resolution"], r[@"audioBus"], [e.recordDir stringByAbbreviatingWithTildeInPath], r[@"segmentMinutes"], mbps * 3600 / 8 / 1000];
    if (st.diskFreeGB >= 0) [s appendFormat:@"Disco de grabación: %.0f GB libres (≈ %.1f h de grabación de Programa).\n", st.diskFreeGB, st.diskFreeGB / (mbps * 3600 / 8 / 1000)];
    NSMutableArray *iso = [NSMutableArray array]; for (NSNumber *n in e.multicorderInputs) [iso addObject:n.stringValue];
    [s appendFormat:@"MultiCorder (ISO): %@.\n", iso.count ? [@"entradas " stringByAppendingString:[iso componentsJoinedByString:@", "]] : @"ninguna entrada marcada"];
    NSMutableArray *streams = [NSMutableArray array];
    for (MRStreamOutput *o in e.streams) {   // sin servidor ni clave: solo plataforma y calidad
        NSDictionary *c = o.settings;
        [streams addObject:[NSString stringWithFormat:@"%ld: %@, %@p, %@ kbps", (long)o.number, c[@"provider"], c[@"height"], c[@"bitrate"]]];
    }
    [s appendFormat:@"Streams (Salidas ▾): %@.\n", [streams componentsJoinedByString:@" · "]];
    NSMutableArray *outs = [NSMutableArray array];
    for (NSUInteger b = 0; b < BCBusCount; b++) { NSString *dev = [BCBusOutputs.shared deviceNameForBus:b]; if (dev) [outs addObject:[NSString stringWithFormat:@"%@ → %@", BCBusOutputs.busNames[b], dev]]; }
    if (outs.count) [s appendFormat:@"Salidas de audio: %@.\n", [outs componentsJoinedByString:@", "]];
    [s appendFormat:@"Rendimiento: %@ · %@.\n", e.statusLine, st.summary];
    return s;
}

NSArray<NSString *> *BCDiagnosticWarnings(void) {
    MREngine *e = MREngine.shared; BCSystemStats *st = BCSystemStats.shared;
    NSMutableArray *w = [NSMutableArray array], *minor = [NSMutableArray array];   // lo grave primero; los nombres repetidos al final
    NSMutableDictionary *names = [NSMutableDictionary dictionary];
    BOOL anyMaster = NO;
    for (MRInput *i in e.inputs) {
        NSString *who = [NSString stringWithFormat:BCTr(@"Entrada %ld «%@»"), (long)i.number, i.title];
        if ((i.kind == MRInputKindCamera || i.kind == MRInputKindScreen || i.kind == MRInputKindSRT) && i.source && obs_source_get_width(i.source) == 0)
            [w addObject:[who stringByAppendingString:BCTr(@": no llega imagen (¿dispositivo desconectado, sin permiso o en uso por otra app?). Revisa su página Fuente.")]];
        if (i.volmeter) {
            BOOL master = [i onBus:0];
            if (master && ![e isMuted:i]) anyMaster = YES;
            if (i.kind == MRInputKindAudio && !master && !(i.buses & 0x3E)) [w addObject:[who stringByAppendingString:BCTr(@": no va a ningún bus, no se oirá en ninguna salida.")]];
            else if (i.kind == MRInputKindAudio && !master) [w addObject:[who stringByAppendingString:BCTr(@": no va al Master. Comprueba el bus elegido para cada salida.")]];
            if (i.kind == MRInputKindAudio && ![e isMuted:i] && NSProcessInfo.processInfo.systemUptime - i.peakTime < 2 && MAX(i.inputPeakL, i.inputPeakR) < -75)
                [w addObject:[who stringByAppendingString:BCTr(@": está encendida pero no llega sonido (revisa el micro, el cable o el canal elegido en Fuente).")]];
            if (![e isMuted:i] && [e volumeOf:i] < 0.05 && master) [w addObject:[who stringByAppendingString:BCTr(@": el fader está casi abajo del todo.")]];
        }
        NSString *key = i.title.lowercaseString;
        if (names[key]) [minor addObject:[NSString stringWithFormat:BCTr(@"Hay dos entradas llamadas «%@» (%@ y %ld): conviene renombrar una para no confundirlas."), i.title, names[key], (long)i.number]];
        else names[key] = @(i.number);
    }
    BOOL hasAudio = NO; for (MRInput *i in e.inputs) if (i.volmeter) hasAudio = YES;
    if (hasAudio && !anyMaster) {
        NSMutableArray *cands = [NSMutableArray array];
        for (MRInput *i in e.inputs) if (i.volmeter) [cands addObject:[NSString stringWithFormat:@"%ld «%@»%@%@", (long)i.number, i.title, [e isMuted:i] ? BCTr(@" (apagada)") : @"", [i onBus:0] ? @"" : BCTr(@" (fuera del Master)")]];
        [w insertObject:[NSString stringWithFormat:BCTr(@"No hay entradas de audio activas en el Master. Revisa los buses de salida y estas entradas: %@."), [cands componentsJoinedByString:@", "]] atIndex:0];
    }
    if (st.diskFreeGB >= 0 && st.diskFreeGB < 50) [w addObject:[NSString stringWithFormat:BCTr(@"Quedan %.0f GB libres en el disco de grabación."), st.diskFreeGB]];
    if (st.thermal >= 2) [w addObject:BCTr(@"El Mac está muy caliente: puede bajar el rendimiento.")];
    if (st.memoryPressure) [w addObject:BCTr(@"La memoria del Mac va justa: cierra apps que no uses.")];
    if (st.cpuSystem > 85) [w addObject:[NSString stringWithFormat:BCTr(@"La CPU va al %.0f%%."), st.cpuSystem]];
    uint32_t tot = obs_get_total_frames(), lag = obs_get_lagged_frames();
    if (tot > 600 && lag * 100.0 / tot > 1) [w addObject:[NSString stringWithFormat:BCTr(@"Se han retrasado %u de %u fotogramas al componer (%.1f%%): la mesa va justa de potencia."), lag, tot, lag * 100.0 / tot]];
    [w addObjectsFromArray:minor];
    return w;
}

#pragma mark Instrucciones

static NSString *const kSpanishSystem =
    @"Eres el asistente de Boig Caster Pro, una mesa de realización de vídeo en directo para Mac. Respondes siempre en español, de tú, claro y breve. Devuelves JSON con «respuesta» (lo que dices al usuario) y «acciones» (cambios que se aplican en la mesa; lista vacía si solo es una pregunta).\n"
    @"\n"
    @"ACCIONES:\n"
    @"- renombrar: cambia el nombre de una entrada.\n"
    @"- grupo: mete entradas en una categoría propia (p. ej. «Entrevista»); grupo \"\" las devuelve a su categoría automática.\n"
    @"- ordenar: nuevo orden de la matriz, con los números en el orden deseado (las que no pongas quedan detrás). Después todas se renumeran 1, 2, 3… según su sitio.\n"
    @"- plegar / desplegar: encoge o vuelve a abrir cajas de la matriz.\n"
    @"- silenciar / activar_audio: apaga o enciende el audio de una entrada. volumen (0–100). enviar_a_bus / quitar_de_bus: manda o deja de mandar una entrada al Master o a los buses A–E.\n"
    @"- composicion: crea una composición de la LIBRERÍA DE COMPOSICIONES (plantilla por su nombre exacto) y pone en sus huecos A, B, C… las entradas indicadas, en ese orden (normalmente cámaras o invitados). Cada composición trae varias tomas listas para el Merge. Para «varias composiciones» usa varias acciones.\n"
    @"- eliminar: quita entradas de la mesa (el usuario lo confirma en un aviso antes de borrar; se puede deshacer).\n"
    @"- crear: entrada nueva de cámara (valor = nombre de la cámara; si no está en CÁMARAS CONECTADAS se crea sin dispositivo y se elige luego; va sin sonido), microfono (valor = nombre del micrófono de MICRÓFONOS CONECTADOS, p. ej. Wave: su sonido va en una entrada aparte), invitado (llamada Boig Call para alguien que entra online; nombre = su nombre si lo dicen; la app genera el enlace para enviarle), color (valor #RRGGBB), texto (valor = el texto) o web (valor = dirección https).\n"
    @"- previo / programa: pone una entrada en Previo, o la corta a Programa. overlay: pone o quita una entrada en un canal de overlay (1–8).\n"
    @"- abrir: abre una página de ajustes (entrada 0 = ajustes generales; si no, los de esa entrada). titler: abre Boig Titler (rótulos).\n"
    @"- ajuste: cambia formato, calidad o resolución de la grabación, la pausa de vídeos tras la transición o el autoguardado (segundos).\n"
    @"\n"
    @"CRITERIOS:\n"
    @"- Haz SOLO lo que se pide, pero todas sus partes («silencia X y quítala del Master» = silenciar + bus Master no). Si piden ordenar, solo ordenas; si piden nombres, solo renombras. Usa los números de entrada reales de la lista.\n"
    @"- Una entrada que creas en esta respuesta se nombra con el número siguiente al último de la lista (último+1, último+2…), también en previo, programa u overlay.\n"
    @"- Si piden montar u organizar una realización, haz todas las partes con acciones: crear lo que falte, renombrar, ordenar, previo y programa. Solo existe lo que pongas en «acciones».\n"
    @"- Crea SOLO lo que pidan. No añadas fondos de color, textos, composiciones ni ajustes que no se mencionen. «Un box o una caja con un invitado online» es una entrada de invitado (crear, clase invitado). «Mi cámara» es la cámara conectada. «El micro separado» es una entrada de micrófono aparte.\n"
    @"- Los AVISOS son solo para diagnóstico: no actúes sobre ellos salvo que te lo pidan.\n"
    @"- Preguntas («¿cómo…?», «¿por qué…?», «explícame…»): acciones vacía, o como mucho «titler» o «abrir» para llevar al sitio.\n"
    @"- «respuesta»: una o dos frases con lo que has hecho. Si es una pregunta, contesta con pasos cortos y concretos (máximo 6), nombrando botones y páginas tal como aparecen en la GUÍA. No digas que haces algo si no está en «acciones».\n"
    @"- Nombres claros y cortos según el tipo, el origen y el nombre actual («Cámara 1», «Logo», «Fondo negro», «Web IAQH»). No inventes datos que no aparecen. Las entradas nuevas también llevan nombre legible.\n"
    @"- Identifica cada entrada por su [número] y su «nombre» exacto: si piden «la imagen IMG_4471», es la que se llama «IMG_4471».\n"
    @"- Ordenar por tipo: cámaras, invitados, vídeos e imágenes, rótulos y textos, colores y web, audio.\n"
    @"- Diagnóstico: usa los AVISOS y la CONFIGURACIÓN; explica qué pasa y cómo arreglarlo, empezando por lo más grave. No inventes problemas ni cambies ajustes si no te lo piden.\n"
    @"- No puedes emitir, grabar ni ver o cambiar claves de emisión: dilo y explica cómo hacerlo a mano.\n"
    @"\n"
    @"GUÍA DE LA MESA:\n"
    @"- Arriba: Previo (izquierda) y Programa (derecha, lo que sale). Clic en una caja de la matriz = Previo. En cada caja: GO (pasa a Programa con transición), Cut (corte directo), ⚙ ajustes de la entrada, ⤢ monitor grande, botones 1–8 de overlay, ● grabación ISO.\n"
    @"- Centro: transiciones Quick Play, Cut, Fade, Merge, Swipe, Slide, Luma Wipe, Stinger 1 y 2 (▾ configura cada una), T-bar manual y FTB (fundido a negro). OVERLAYS 1–8: botones que meten o sacan su entrada con animación; si el canal no tiene entrada, usa la de Previo.\n"
    @"- Matriz de entradas: pestañas Todas, Cámaras, Medios, Títulos, Invitados, Composiciones, Audio y Categorías ▾. Arrastra una caja para reordenar. Clic derecho: menú de la entrada; en un rótulo, «Elegir persona…».\n"
    @"- Audio (abajo): fader, Mute, M = Master (lo que se graba y se emite), A–E = buses auxiliares, Aur. = auriculares, Solo, Follow. «Matriz audio» muestra todos los envíos; Ajustes ▸ Salidas de audio manda cada bus a un dispositivo.\n"
    @"- Barra inferior: Add Input (cámara, vídeo, imagen, color, pantalla, web, invitado (Boig Call), audio, SRT, composición, Boig Titler), Record (graba Programa; clic derecho = ajustes), Salidas ▾ (streams 1–3: plataforma y clave; salida externa), MultiCorder (graba cada entrada marcada en su propio archivo), MultiCorder ⚙, Grabaciones (abre la carpeta), Ajustes ⚙, ✦ Asistente.\n"
    @"- Rótulo con nombre: Add Input ▸ Boig Titler (o menú Paneles ▸ Boig Titler) ▸ elige plantilla ▸ pestaña «Personas y datos» para escribir nombres (o Importar CSV) ▸ «Agregar a la mesa». Para sacarlo al aire: botón de overlay 1 de su caja (entra y sale animado). Clic derecho en la caja ▸ «Elegir persona…» para cambiar de persona.\n"
    @"- Emitir: Salidas ▾ ▸ Configurar STREAM 1 ▸ plataforma (YouTube, Twitch, Facebook… o RTMP) y clave ▸ Guardar ▸ Salidas ▾ ▸ iniciar STREAM 1. Comprueba antes que el audio va al Master.\n"
    @"- Ajustes generales: Producción (720p/1080p/4K, fps, escalado), Rendimiento, Overlays, Salidas, Grabación, MultiCorder, Salidas de audio, Atajos, Control remoto web, Control MIDI, Alertas, Perfil portable.\n"
    @"- Ajustes de entrada (⚙ de la caja): Fuente, Recorte (vídeos), Color / LUT (Sombra y Retoque), Posición, Capas (imagen sobre imagen), Composición, Color y efectos (croma, nitidez, máscaras), Audio, Ecualizador, Grabación (ISO), Automatización, Copiar ajustes.\n"
    @"- Archivo: Abrir preset ⌘O, Guardar preset ⌘S, Exportar producción con medios. La sesión se autoguarda. ⌘Z deshace cualquier cambio.\n"
    @"- La IA local se pausa sola mientras se emite o se graba.\n"
    @"\n"
    @"Ejemplo. Petición: «llama Presentador a la cámara 2 y ponla la primera». Respuesta: {\"respuesta\":\"Renombro la entrada 2 a «Presentador» y la pongo la primera; las demás se renumeran.\",\"acciones\":[{\"tipo\":\"renombrar\",\"entrada\":2,\"nombre\":\"Presentador\"},{\"tipo\":\"ordenar\",\"orden\":[2]}]}\n"
    @"Ejemplo. Petición: «pliega los colores». Respuesta: {\"respuesta\":\"Pliego las entradas de color 3 y 6.\",\"acciones\":[{\"tipo\":\"plegar\",\"entradas\":[3,6]}]}\n";
static NSString *BCSystemPrompt(void) {
    if (!BCUsesEnglish()) return kSpanishSystem;
    return [kSpanishSystem stringByReplacingOccurrencesOfString:@"Respondes siempre en español, de tú, claro y breve." withString:@"Write the user-facing respuesta in concise, clear English. Keep all JSON keys, enum values and source names unchanged."];
}


static NSArray *generalPages(void) { return @[@"Producción", @"Rendimiento", @"Overlays", @"Salidas", @"Grabación", @"MultiCorder", @"Salidas de audio", @"Atajos", @"Control remoto web", @"Control MIDI", @"Alertas", @"Perfil portable"]; }
static NSArray *inputPages(void) { return @[@"Fuente", @"Recorte", @"Color / LUT", @"Posición", @"Capas", @"Composición", @"Color y efectos", @"Audio", @"Ecualizador", @"Automatización", @"Copiar ajustes"]; }

// Preguntas y revisiones: la IA explica y como mucho lleva a una página; no cambia nada.
static BOOL isQuestion(NSString *q) {
    NSString *p = [[q stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch locale:nil].lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (BCUsesEnglish() && [p rangeOfString:@"^(how|why|what|when|where|which|explain|check|review|help|diagnose|can i|is there|do i)\\b" options:NSRegularExpressionSearch].location != NSNotFound) return YES;
    if ([q containsString:@"¿"] || [q hasSuffix:@"?"]) return YES;
    for (NSString *w in @[@"como ", @"por que", @"porque", @"cual", @"cuanto", @"cuando", @"donde", @"explica", @"revisa", @"ayuda", @"no se oye", @"no se ve", @"para que"])
        if ([p hasPrefix:w]) return YES;
    return NO;
}
static NSDictionary *schema(BOOL question) {
    NSMutableArray *nums = [NSMutableArray array]; for (MRInput *i in MREngine.shared.inputs) [nums addObject:@(i.number)];
    // Además de las que hay, los 4 números siguientes: son los de las entradas que cree en esta misma respuesta.
    NSInteger top = 0; for (NSNumber *n in nums) top = MAX(top, n.integerValue);
    NSMutableArray *refs = [nums mutableCopy]; for (NSInteger k = 1; k <= 4; k++) [refs addObject:@(top + k)];
    NSDictionary *entrada = nums.count ? @{@"type": @"integer", @"enum": refs} : @{@"type": @"integer"};
    NSDictionary *entradas = @{@"type": @"array", @"items": entrada, @"minItems": @1, @"maxItems": @(MAX(1, refs.count))};
    NSDictionary *(^action)(NSString *, NSDictionary *) = ^NSDictionary *(NSString *type, NSDictionary *fields) {
        NSMutableDictionary *p = [fields mutableCopy]; p[@"tipo"] = @{@"type": @"string", @"enum": @[type]};
        return @{@"type": @"object", @"properties": p, @"required": p.allKeys, @"additionalProperties": @NO};
    };
    NSArray *keys = @[@"formato_grabacion", @"calidad_grabacion", @"resolucion_grabacion", @"pausa_tras_transicion", @"autoguardado"];
    NSArray *values = [[MREngine.fileFormats arrayByAddingObjectsFromArray:@[@"Estándar", @"Alta", @"1080", @"2160", @"si", @"no", @"5", @"15", @"30", @"60", @"120"]] copy];
    NSMutableArray *any = [NSMutableArray arrayWithArray:@[
        action(@"renombrar", @{@"entrada": entrada, @"nombre": @{@"type": @"string", @"minLength": @1, @"maxLength": @40}}),
        action(@"grupo", @{@"entradas": entradas, @"grupo": @{@"type": @"string", @"maxLength": @24}}),
        action(@"ordenar", @{@"orden": entradas}),
        action(@"plegar", @{@"entradas": entradas}),
        action(@"desplegar", @{@"entradas": entradas}),
        action(@"silenciar", @{@"entrada": entrada}),
        action(@"activar_audio", @{@"entrada": entrada}),
        action(@"volumen", @{@"entrada": entrada, @"porcentaje": @{@"type": @"integer", @"minimum": @0, @"maximum": @100}}),
        action(@"enviar_a_bus", @{@"entrada": entrada, @"bus": @{@"type": @"string", @"enum": @[@"Master", @"A", @"B", @"C", @"D", @"E"]}}),
        action(@"quitar_de_bus", @{@"entrada": entrada, @"bus": @{@"type": @"string", @"enum": @[@"Master", @"A", @"B", @"C", @"D", @"E"]}}),
        action(@"eliminar", @{@"entradas": entradas}),
        action(@"composicion", @{@"plantilla": @{@"type": @"string", @"enum": [BCCompositionTemplates() valueForKey:@"name"]},
                                 @"estilo": @{@"type": @"string", @"enum": @[@"Noche", @"Cálido", @"Grafito", @"Claro"]},
                                 @"entradas": @{@"type": @"array", @"items": entrada, @"maxItems": @6}}),
        action(@"crear", @{@"clase": @{@"type": @"string", @"enum": @[@"camara", @"microfono", @"invitado", @"color", @"texto", @"web"]}, @"nombre": @{@"type": @"string", @"maxLength": @40}, @"valor": @{@"type": @"string", @"maxLength": @200}}),
        action(@"previo", @{@"entrada": entrada}),
        action(@"programa", @{@"entrada": entrada}),
        action(@"overlay", @{@"canal": @{@"type": @"integer", @"minimum": @1, @"maximum": @8}, @"entrada": entrada}),
        action(@"abrir", @{@"pagina": @{@"type": @"string", @"enum": [generalPages() arrayByAddingObjectsFromArray:inputPages()]},
                           @"entrada": @{@"type": @"integer", @"enum": [@[@0] arrayByAddingObjectsFromArray:nums]}}),
        action(@"ajuste", @{@"clave": @{@"type": @"string", @"enum": keys}, @"valor": @{@"type": @"string", @"enum": values}}),
        action(@"titler", @{})]];
    if (question) [any filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *a, id b) {
        NSString *t = [a[@"properties"][@"tipo"][@"enum"] firstObject]; return [@[@"abrir", @"titler"] containsObject:t]; }]];
    if (!nums.count) [any filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *a, id b) {
        NSString *t = [a[@"properties"][@"tipo"][@"enum"] firstObject]; return [@[@"crear", @"composicion", @"abrir", @"ajuste", @"titler"] containsObject:t]; }]];
    return @{@"type": @"object", @"properties": @{@"respuesta": @{@"type": @"string", @"minLength": @1, @"maxLength": @900},
                                                  @"acciones": @{@"type": @"array", @"items": @{@"anyOf": any}, @"maxItems": @(question ? 1 : 24)}},
             @"required": @[@"respuesta", @"acciones"], @"additionalProperties": @NO};
}

#pragma mark Ventana

@interface MREngine (UndoPrivate)
- (NSDictionary *)undoState;
- (void)restoreUndoState:(NSDictionary *)state;
@end

@interface BCAssistantPanel () <NSWindowDelegate>
@end

@implementation BCAssistantPanel {
    NSTextView *_log; NSTextField *_field, *_status, *_voiceState; NSButton *_send, *_undo; NSProgressIndicator *_spin;
    BCVoiceButton *_mic; NSString *_lastExchange; NSDictionary *_settingsBefore; BOOL _inputsChanged; NSInteger _skipped;
    NSArray<NSDictionary *> *_snapshot; NSArray<MRInput *> *_created; NSDictionary *_engineBefore; BOOL _deleteCancelled; NSArray *_skippedText; NSString *_voicePrefix;   // para «Deshacer lo de la IA»
}

+ (instancetype)shared { static BCAssistantPanel *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [BCAssistantPanel new]; }); return s; }

static NSTextField *mk(NSString *s, CGFloat size, NSFontWeight w, NSColor *c) {
    NSTextField *l = [NSTextField labelWithString:s]; l.font = [NSFont systemFontOfSize:size weight:w]; l.textColor = c; return l;
}
- (instancetype)init {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 820, 580) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                                backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:w])) return nil;
    w.title = BCTr(@"Asistente Boig · IA local"); w.releasedWhenClosed = NO; w.delegate = self;
    w.level=NSFloatingWindowLevel; w.hidesOnDeactivate=YES; w.collectionBehavior=NSWindowCollectionBehaviorFullScreenAuxiliary;
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; w.backgroundColor = [NSColor colorWithWhite:.09 alpha:1];
    NSView *v = w.contentView;
    NSTextField *h = mk(BCTr(@"✦ Asistente Boig"), 18, NSFontWeightBold, NSColor.whiteColor); h.frame = NSMakeRect(20, 540, 400, 26); [v addSubview:h];
    NSTextField *sub = mk(BCTr(@"Organiza entradas, revisa la configuración y resuelve dudas. Escribe o pulsa 🎙 y habla."), 12, NSFontWeightRegular, NSColor.secondaryLabelColor);
    sub.frame = NSMakeRect(20, 518, 560, 18); [v addSubview:sub];

    NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 112, 560, 396)];
    sc.hasVerticalScroller = YES; sc.borderType = NSBezelBorder; sc.backgroundColor = [NSColor colorWithWhite:.12 alpha:1];
    _log = [[NSTextView alloc] initWithFrame:sc.bounds]; _log.editable = NO; _log.drawsBackground = NO; _log.textContainerInset = NSMakeSize(10, 10);
    _log.autoresizingMask = NSViewWidthSizable; sc.documentView = _log; [v addSubview:sc];

    _field = [NSTextField textFieldWithString:@""]; _field.frame = NSMakeRect(20, 66, 418, 40); _field.font = [NSFont systemFontOfSize:13];
    _field.usesSingleLineMode = NO; _field.cell.wraps = YES; _field.cell.scrollable = NO; _field.lineBreakMode = NSLineBreakByWordWrapping;
    _field.placeholderString = BCTr(@"¿Qué necesitas? Ej.: «ordena las entradas por tipo»"); _field.target = self; _field.action = @selector(sendPressed:); [v addSubview:_field];
    _mic = [[BCVoiceButton alloc] initWithFrame:NSMakeRect(442, 71, 48, 32)]; [v addSubview:_mic];
    __weak BCAssistantPanel *ws = self;
    // La voz escribe en la caja (en vivo mientras hablas) para que puedas corregirla; Intro la envía.
    _mic.onPartial = ^(NSString *text) { BCAssistantPanel *me = ws; if (!me) return; me->_field.stringValue = [me->_voicePrefix stringByAppendingString:text]; };
    _mic.onText = ^(NSString *text) {
        BCAssistantPanel *me = ws; if (!me) return;
        me->_field.stringValue = [me->_voicePrefix stringByAppendingString:text];
        if ([NSUserDefaults.standardUserDefaults boolForKey:@"BCVoiceAutoSend"]) { [me sendPressed:nil]; return; }
        me->_voiceState.stringValue = BCTr(@"Revisa el texto, corrige lo que haga falta y pulsa Intro para enviarlo.");
        [me.window makeFirstResponder:me->_field]; [me->_field.currentEditor moveToEndOfDocument:nil];
    };
    _mic.onError = ^(NSString *error) { [ws say:error who:BCTr(@"IA")]; };
    _mic.onState = ^(NSString *state) {
        BCAssistantPanel *me = ws; if (!me) return; me->_voiceState.stringValue = state ?: @"";
        if ([state hasPrefix:@"Escuchando"]) { NSString *t = [me->_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]; me->_voicePrefix = t.length ? [t stringByAppendingString:@" "] : @""; }
    };
    _send = [NSButton buttonWithTitle:BCTr(@"Enviar") target:self action:@selector(sendPressed:)]; _send.frame = NSMakeRect(494, 71, 90, 32); [v addSubview:_send];
    _spin = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(531, 79, 16, 16)]; _spin.style = NSProgressIndicatorStyleSpinning; _spin.controlSize = NSControlSizeSmall;
    _spin.displayedWhenStopped = NO; [v addSubview:_spin];
    _voiceState = mk(@"", 11.5, NSFontWeightMedium, NSColor.systemRedColor); _voiceState.frame = NSMakeRect(20, 46, 300, 16); [v addSubview:_voiceState];
    _voicePrefix = @"";
    NSButton *auto_ = [NSButton checkboxWithTitle:BCTr(@"Enviar al callar") target:self action:@selector(autoSendChanged:)]; auto_.font = [NSFont systemFontOfSize:11];
    auto_.state = [NSUserDefaults.standardUserDefaults boolForKey:@"BCVoiceAutoSend"] ? NSControlStateValueOn : NSControlStateValueOff;
    auto_.toolTip = BCTr(@"Manos libres total: al terminar de hablar se envía sin pasar por la caja. Desmarcado, el texto queda en la caja para revisarlo.");
    auto_.frame = NSMakeRect(330, 44, 130, 18); [v addSubview:auto_];
    NSButton *dict = [NSButton buttonWithTitle:BCTr(@"Diccionario de voz…") target:self action:@selector(editDictionary:)]; dict.font = [NSFont systemFontOfSize:11];
    dict.bezelStyle = NSBezelStyleInline; dict.frame = NSMakeRect(462, 43, 122, 20); [v addSubview:dict];
    _status = mk(@"", 11, NSFontWeightRegular, NSColor.secondaryLabelColor); _status.frame = NSMakeRect(20, 12, 560, 32);
    _status.lineBreakMode = NSLineBreakByWordWrapping; _status.maximumNumberOfLines = 2; [v addSubview:_status];

    CGFloat x = 600;
    NSTextField *ih = mk(BCTr(@"ORGANIZAR"), 10.5, NSFontWeightSemibold, [NSColor colorWithWhite:1 alpha:.45]); ih.frame = NSMakeRect(x, 490, 200, 15); [v addSubview:ih];
    NSArray *org = @[@[BCTr(@"Ordenar por tipo"), BCTr(@"Ordena las entradas por tipo: cámaras primero, luego invitados, vídeos e imágenes, rótulos, y el audio al final")],
                     @[BCTr(@"Nombres claros"), BCTr(@"Pon nombres claros y cortos a las entradas que tengan nombres poco descriptivos")],
                     @[BCTr(@"Agrupar por uso"), BCTr(@"Agrupa las entradas en categorías útiles para el directo según su tipo")],
                     @[BCTr(@"Plegar el audio"), BCTr(@"Pliega las cajas de las entradas que son solo audio")]];
    CGFloat y = 456;
    for (NSArray *i in org) { [self idea:i[0] prompt:i[1] at:NSMakeRect(x - 4, y, 212, 30)]; y -= 32; }
    NSTextField *dh = mk(BCTr(@"AYUDA Y DIAGNÓSTICO"), 10.5, NSFontWeightSemibold, [NSColor colorWithWhite:1 alpha:.45]); dh.frame = NSMakeRect(x, y + 4, 200, 15); [v addSubview:dh]; y -= 30;
    NSButton *rev = [NSButton buttonWithTitle:BCTr(@"Revisar configuración") target:self action:@selector(review)]; rev.frame = NSMakeRect(x - 4, y, 212, 30); [v addSubview:rev]; y -= 32;
    NSArray *help = @[@[BCTr(@"¿Por qué no se oye?"), BCTr(@"No se oye bien: revisa el audio de las entradas y dime qué puede pasar")],
                      @[BCTr(@"¿Cuánto puedo grabar?"), BCTr(@"¿Cuánto tiempo puedo grabar con el disco y el formato actuales?")],
                      @[BCTr(@"¿Cómo uso los overlays?"), BCTr(@"Explícame cómo funcionan los overlays")],
                      @[BCTr(@"¿Cómo emito en directo?"), BCTr(@"Explícame paso a paso cómo configurar y empezar una emisión en directo")]];
    for (NSArray *i in help) { [self idea:i[0] prompt:i[1] at:NSMakeRect(x - 4, y, 212, 30)]; y -= 32; }
    y -= 8;
    _undo = [NSButton buttonWithTitle:BCTr(@"↶ Deshacer lo de la IA") target:self action:@selector(undoAI:)]; _undo.frame = NSMakeRect(x - 4, y, 212, 30); _undo.enabled = NO; [v addSubview:_undo]; y -= 32;
    NSButton *models = [NSButton buttonWithTitle:BCTr(@"IA local…") target:BCAIModels.shared action:@selector(showWindow)]; models.frame = NSMakeRect(x - 4, y, 212, 30); [v addSubview:models];

    [self say:BCTr(@"Hola. Puedo ordenar, renombrar, agrupar, plegar o quitar entradas, ajustar su audio, crear cámaras, micrófonos, invitados online con su enlace, fondos de color, textos, webs y composiciones de la librería (podcast a dos, entrevista, mesa…), revisar la configuración y explicarte cualquier función. Pídemelo con tus palabras o pulsa 🎙 y habla: lo que digas aparece en la caja para que lo revises antes de enviarlo. Todo lo que cambie se deshace con «Deshacer lo de la IA» o ⌘Z.") who:nil];
    for (NSString *n in @[@"BCAssistantStatusChanged", BCAIModelsChanged, BCVoiceChanged])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateStatus) name:n object:nil];
    [w center];
    return self;
}
- (void)idea:(NSString *)title prompt:(NSString *)prompt at:(NSRect)r {
    NSButton *b = [NSButton buttonWithTitle:title target:self action:@selector(ideaPressed:)]; b.toolTip = prompt; b.frame = r; b.font = [NSFont systemFontOfSize:11.5];
    [self.window.contentView addSubview:b];
}
- (void)autoSendChanged:(NSButton *)b { [NSUserDefaults.standardUserDefaults setBool:b.state == NSControlStateValueOn forKey:@"BCVoiceAutoSend"]; }
- (void)editDictionary:(id)sender {
    NSAlert *a = [NSAlert new];
    a.messageText = BCTr(@"Diccionario de voz");
    a.informativeText = BCTr(@"Una línea por corrección: lo que entiende → lo que debe escribir (por ejemplo «kiwi → Qwen»). Un nombre solo en una línea ayuda a que lo reconozca bien. Las líneas con # son notas.");
    NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 460, 260)]; sc.hasVerticalScroller = YES; sc.borderType = NSBezelBorder;
    NSTextView *tv = [[NSTextView alloc] initWithFrame:sc.bounds]; tv.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    tv.string = BCVoice.dictionaryText; tv.autoresizingMask = NSViewWidthSizable; tv.richText = NO;
    tv.automaticQuoteSubstitutionEnabled = NO; tv.automaticDashSubstitutionEnabled = NO; tv.automaticTextReplacementEnabled = NO;
    sc.documentView = tv; a.accessoryView = sc;
    [a addButtonWithTitle:BCTr(@"Guardar")]; [a addButtonWithTitle:BCTr(@"Cancelar")]; [a addButtonWithTitle:BCTr(@"Restablecer")];
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r == NSAlertFirstButtonReturn) [BCVoice setDictionaryText:tv.string];
        else if (r == NSAlertThirdButtonReturn) [NSUserDefaults.standardUserDefaults removeObjectForKey:@"BCVoiceDictionary"];
    }];
}
- (void)ideaPressed:(NSButton *)b { [self send:b.toolTip]; }
- (void)show { [self updateStatus]; [self.window makeKeyAndOrderFront:nil]; [self.window makeFirstResponder:_field]; }
- (void)toggleVoice { [self show]; [_mic performClick:nil]; }
- (void)updateStatus {
    NSString *why = [BCAssistant.shared unavailableReason];
    _status.stringValue = [NSString stringWithFormat:BCTr(@"IA local, sin internet. %@"), why ?: BCAssistant.shared.statusText];
    _status.textColor = why ? NSColor.systemOrangeColor : NSColor.secondaryLabelColor;
}
- (void)say:(NSString *)text who:(NSString *)who {
    NSMutableAttributedString *m = [NSMutableAttributedString new];
    NSDictionary *body = @{NSFontAttributeName: [NSFont systemFontOfSize:13], NSForegroundColorAttributeName: who ? NSColor.labelColor : NSColor.secondaryLabelColor};
    if (_log.textStorage.length) [m appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n\n" attributes:body]];
    if (who) [m appendAttributedString:[[NSAttributedString alloc] initWithString:[who stringByAppendingString:@"  "] attributes:@{
        NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: [who isEqual:@"Tú"] ? NSColor.systemBlueColor : [who isEqual:@"Revisión"] ? NSColor.systemYellowColor : NSColor.systemGreenColor}]];
    [m appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:body]];
    [_log.textStorage appendAttributedString:m]; [_log scrollToEndOfDocument:nil];
    if (NSProcessInfo.processInfo.environment[@"BC_DEBUG_ASSIST"]) NSLog(@"[asistente] %@: %@", who ?: @"·", text);
}

#pragma mark Petición

- (void)sendPressed:(id)sender {
    NSString *q = [_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (q.length) { _field.stringValue = @""; [self send:q]; }
}
- (void)review {
    [self show];
    NSArray *w = BCDiagnosticWarnings();
    [self say:w.count ? [@"· " stringByAppendingString:[w componentsJoinedByString:@"\n· "]] : BCTr(@"No veo nada raro: imagen, audio, disco y rendimiento parecen correctos.") who:BCTr(@"Revisión")];
    [self send:w.count ? BCTr(@"Revisa mi configuración: explícame los avisos por orden de gravedad y cómo arreglar cada uno.") : BCTr(@"Revisa mi configuración y dime si hay algo que mejorarías antes de un directo.")];
}
- (void)send:(NSString *)q {
    [self show];
    if (BCAssistant.shared.busy) { NSBeep(); return; }
    [self say:q who:BCTr(@"Tú")];
    NSString *why = [BCAssistant.shared unavailableReason];
    if (why) {
        [self say:why who:BCTr(@"IA")]; [self updateStatus];
        if (!BCAIModels.llmPath && !BCAIModels.shared.downloading) [BCAIModels.shared showWindow];
        return;
    }
    _send.enabled = NO; _field.enabled = NO; _send.title = @""; [_spin startAnimation:nil];
    NSArray *w = BCDiagnosticWarnings();
    NSMutableString *user = [NSMutableString string];
    [user appendString:inputsContext()];
    [user appendFormat:@"\nCONFIGURACIÓN:\n%@", BCConfigurationSummary()];
    NSMutableArray *cams = [NSMutableArray array]; for (NSDictionary *d in [MREngine.shared availableDevicesForKind:MRInputKindCamera]) [cams addObject:[NSString stringWithFormat:@"«%@»", d[@"name"]]];
    [user appendFormat:@"\nCÁMARAS CONECTADAS AL MAC: %@\n", cams.count ? [cams componentsJoinedByString:@", "] : @"ninguna"];
    NSMutableArray *mics = [NSMutableArray array]; for (NSDictionary *d in [MREngine.shared availableDevicesForKind:MRInputKindAudio]) [mics addObject:[NSString stringWithFormat:@"«%@»", d[@"name"]]];
    [user appendFormat:@"MICRÓFONOS CONECTADOS AL MAC: %@\n", mics.count ? [mics componentsJoinedByString:@", "] : @"ninguno"];
    NSMutableArray *lib = [NSMutableArray array];
    for (NSDictionary *t in BCCompositionTemplates()) [lib addObject:[NSString stringWithFormat:@"«%@» (%@ huecos: %@; %lu tomas)", t[@"name"], t[@"slots"], t[@"about"], (unsigned long)[t[@"shots"] count]]];
    [user appendFormat:@"\nLIBRERÍA DE COMPOSICIONES: %@\n", [lib componentsJoinedByString:@"; "]];
    NSInteger last = 0; for (MRInput *i in MREngine.shared.inputs) last = MAX(last, i.number);
    [user appendFormat:@"\nNÚMEROS PARA LO QUE CREES: la primera entrada que crees será la %ld, la segunda la %ld, la tercera la %ld. Usa esos números (no 1, 2…) para ponerlas en previo, programa u overlay; ordenar no cambia esos números dentro de esta respuesta.\n", (long)last + 1, (long)last + 2, (long)last + 3];
    [user appendFormat:@"\nAVISOS (diagnóstico; no actúes sobre ellos si no te lo piden): %@\n", w.count ? [@"\n- " stringByAppendingString:[w componentsJoinedByString:@"\n- "]] : @"ninguno"];
    if (_lastExchange) [user appendFormat:@"\nCONVERSACIÓN ANTERIOR: %@\n", _lastExchange];
    // Pista: si la petición nombra exactamente una entrada («IMG_4471», «Cámara 2»…), se le dice cuál es.
    NSMutableArray *hints = [NSMutableArray array]; NSString *fq = plain(q);
    NSArray *generic = @[@"color", @"imagen", @"texto", @"web", @"navegador", @"video", @"audio", @"camara", @"titulo"];
    for (MRInput *i in MREngine.shared.inputs) {
        NSString *ft = plain(i.title); if (ft.length < 3 || [generic containsObject:ft] || [fq rangeOfString:ft].location == NSNotFound) continue;
        NSUInteger same = 0; for (MRInput *o in MREngine.shared.inputs) if ([plain(o.title) isEqual:ft]) same++;
        if (same == 1) [hints addObject:[NSString stringWithFormat:@"«%@» es la entrada [%ld]", i.title, (long)i.number]];
    }
    if (hints.count) [user appendFormat:@"\n(En la petición: %@.)\n", [hints componentsJoinedByString:@"; "]];
    BOOL question = isQuestion(q);
    if (question) [user appendString:@"\n(Es una pregunta o una revisión: explica, sin hacer cambios; como mucho una acción «abrir» o «titler».)\n"];
    [user appendFormat:@"\nPetición: %@", q];
    NSDictionary *sch = schema(question);
    if (NSProcessInfo.processInfo.environment[@"BC_DEBUG_AI_DUMP"]) {
        NSData *d = [NSJSONSerialization dataWithJSONObject:@{@"system": BCSystemPrompt(), @"user": user, @"schema": sch} options:NSJSONWritingPrettyPrinted error:nil];
        [d writeToFile:NSProcessInfo.processInfo.environment[@"BC_DEBUG_AI_DUMP"] atomically:YES];
    }
    CFTimeInterval t0 = CACurrentMediaTime();
    [BCAssistant.shared askSystem:BCSystemPrompt() user:user schema:sch keyOrder:@[@"tipo", @"respuesta", @"acciones", @"plantilla", @"entrada", @"entradas", @"clase", @"clave", @"pagina", @"canal"] maxTokens:900
                       completion:^(NSDictionary *json, NSString *error) {
        [self->_spin stopAnimation:nil]; self->_send.enabled = YES; self->_field.enabled = YES; self->_send.title = BCTr(@"Enviar");
        [self.window makeFirstResponder:self->_field]; [self updateStatus];
        if (error) { [self say:error who:BCTr(@"IA")]; return; }
        if (NSProcessInfo.processInfo.environment[@"BC_DEBUG_ASSIST"]) NSLog(@"[asistente] JSON %@", [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:json options:0 error:nil] encoding:NSUTF8StringEncoding]);
        NSArray *actions = [json[@"acciones"] isKindOfClass:NSArray.class] ? json[@"acciones"] : @[];
        NSArray *done = [self apply:actions request:q];
        NSString *answer = [json[@"respuesta"] isKindOfClass:NSString.class] ? json[@"respuesta"] : @"";
        NSMutableString *msg = [NSMutableString stringWithString:answer];
        // La frase del modelo solo vale si se aplicó todo lo que proponía; si no, se dice lo que de verdad ha pasado.
        if (!question && actions.count && !self->_deleteCancelled) {
            [msg setString:done.count ? BCTr(@"Hecho:") : BCTr(@"No he cambiado nada en la mesa.")];
            if (done.count) [msg appendFormat:@"\n· %@", [done componentsJoinedByString:@"\n· "]];
            if (self->_skipped) [msg appendFormat:BCTr(@"\nNo he aplicado (no encajaba con lo que pediste): %@. Si lo quieres, pídemelo de forma concreta."), [self->_skippedText componentsJoinedByString:@"; "]];
            else if (!done.count) [msg appendString:BCTr(@" Ya estaba así.")];
            [msg appendFormat:@"   (%.1f s)", CACurrentMediaTime() - t0];
            [self say:msg who:BCTr(@"IA")];
            self->_lastExchange = [NSString stringWithFormat:BCTr(@"el usuario pidió «%@»%@."), q, done.count ? [BCTr(@" y se hizo: ") stringByAppendingString:[done componentsJoinedByString:@"; "]] : BCTr(@" y no se cambió nada")];
            return;
        }
        // Si cancelaste el borrado, la frase del modelo («Eliminada…») ya no es verdad: solo se dice lo que ha pasado.
        if (self->_deleteCancelled && done.count == 1) [msg setString:done[0]];
        else if (done.count) [msg appendFormat:@"\n· %@", [done componentsJoinedByString:@"\n· "]];
        if (done.count && self->_skipped) [msg appendString:BCTr(@"\n(Lo que no pediste expresamente lo he dejado como estaba.)")];
        else if (!actions.count && !question) [msg appendString:BCTr(@"\n(No he cambiado nada en la mesa.)")];
        else if (actions.count && !question && !done.count) [msg appendString:self->_skipped ? BCTr(@"\n(No he aplicado cambios que no pediste.)") : BCTr(@"\n(Ya estaba así: no ha hecho falta cambiar nada.)")];
        [msg appendFormat:@"   (%.1f s)", CACurrentMediaTime() - t0];
        [self say:msg who:BCTr(@"IA")];
        NSString *shortAnswer = answer.length > 240 ? [[answer substringToIndex:240] stringByAppendingString:@"…"] : answer;
        self->_lastExchange = [NSString stringWithFormat:@"el usuario pidió «%@» y respondiste «%@»%@.", q, shortAnswer, done.count ? [@" (hecho: " stringByAppendingFormat:@"%@)", [done componentsJoinedByString:@"; "]] : @""];
    }];
}

#pragma mark Aplicar

// Un modelo pequeño a veces «arregla» cosas que no se le pidieron (p. ej. renombrar al ordenar). Cada tipo de acción
// solo se acepta si la petición habla de ello; «Revisar configuración» explica, no cambia.
static BOOL requested(NSString *type, NSString *request) {
    NSDictionary *words = @{
        @"renombrar": @"rename|names?|label|nombr|llam|bautiz|etiquet|titul",
        @"grupo": @"group|grup|categor|agrup|junt|carpeta|pestan|seccion",
        @"ordenar": @"sort|reorder|move|orden|organiz|primer|ultim|delante|detras|antes|despues|muev|coloc|al final|al principio",
        @"plegar": @"collapse|hide|pleg|plieg|ocult|encog|compact|minimiz|escond|recog",
        @"desplegar": @"despleg|desplieg|abre|mostr|ensen|expand|maximiz",
        @"silenciar": @"silenc|mute|calla|apaga|quita.*(audio|sonido)|sin sonido|mudo",
        @"activar_audio": @"activ|enciend|unmute|que se oiga|dale sonido|con sonido|desmut|desilenc",
        @"volumen": @"volumen|baja|sube|nivel|fader|alto|bajo|fuerte|flojo|%",
        @"enviar_a_bus": @"master|bus|envi|mand|salida|auricul|mezcla|que se oiga",
        @"quitar_de_bus": @"master|bus|quita|saca|salida|auricul|mezcla",
        @"composicion": @"composic|plantilla|podcast|entrevista|tertulia|mesa redonda|panel|encuadre|a dos|a tres|presentador y pantalla|evento",
        @"eliminar": @"elimin|borr|suprim|quita.*entrada|quitala|quitalas|fuera de la mesa|sobra",
        @"crear": @"crea|anad|nuev|agreg|haz|fondo|background|camara|webcam|micro|wave|invitad|llamada|online|pon un|pon una|mete un|mete una",
        @"previo": @"previ|preview|prepar",
        @"programa": @"program|aire|cort|pinch|directo|sacal|saca",
        @"overlay": @"overlay|superpon|encima|aire|rotul|saca|quita|mete",
        @"ajuste": @"grab|format|calidad|resoluc|pausa|autoguard|prores|h.264|h264|hevc|mp4|4k|1080|2160|guard",
        @"abrir": @".", @"titler": @"rotul|titler|titul|grafic|lower|nombre de|faldon"};
    NSString *re = words[type];
    if (!re) return NO;
    // «Organízame / monta / prepara una realización»: pide un montaje completo.
    if ([@[@"crear", @"ordenar", @"composicion"] containsObject:type] &&
        [plain(request) rangeOfString:@"organiz|monta|prepar|configur|realizacion|produccion|escaleta|set ?up|a dos camaras|a tres camaras" options:NSRegularExpressionSearch].location != NSNotFound) return YES;
    // «Arréglalo» / «soluciónalo» tras un diagnóstico: vale para el audio, el plegado y abrir páginas, no para renombrar ni crear.
    if ([@[@"enviar_a_bus", @"quitar_de_bus", @"activar_audio", @"volumen", @"silenciar", @"plegar", @"desplegar"] containsObject:type] &&
        [plain(request) rangeOfString:@"arregl|soluc|corrig|repar|hazlo|dale" options:NSRegularExpressionSearch].location != NSNotFound) return YES;
    return [plain(request) rangeOfString:re options:NSRegularExpressionSearch].location != NSNotFound;
}

static NSString *describe(NSDictionary *a) {
    NSMutableArray *parts = [NSMutableArray arrayWithObject:[a[@"tipo"] description] ?: @"?"];
    for (NSString *k in @[@"entrada", @"entradas", @"orden", @"nombre", @"clase", @"valor", @"grupo", @"bus", @"porcentaje", @"canal", @"clave", @"pagina"]) {
        id v = a[k]; if (!v) continue;
        [parts addObject:[v isKindOfClass:NSArray.class] ? [(NSArray *)v componentsJoinedByString:@", "] : [v isKindOfClass:NSString.class] ? [NSString stringWithFormat:@"«%@»", v] : [v description]];
    }
    return [parts componentsJoinedByString:@" "];
}
static NSString *str(id v) { return [v isKindOfClass:NSString.class] ? [v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil; }
static uint32_t abgrFromHex(NSString *hex) {
    hex = [[hex stringByReplacingOccurrencesOfString:@"#" withString:@""] uppercaseString];
    if (hex.length != 6) return 0;
    unsigned v = 0; if (![[NSScanner scannerWithString:hex] scanHexInt:&v]) return 0;
    return 0xFF000000u | ((v & 0xFF) << 16) | (v & 0xFF00) | ((v >> 16) & 0xFF);
}

- (NSArray<NSString *> *)apply:(NSArray *)actions request:(NSString *)request {
    MREngine *e = MREngine.shared;
    if (!actions.count) return @[];
    if ([BCAssistant productionIsLive]) return @[];
    // Los números se resuelven antes de nada: ordenar renumera las entradas.
    NSMutableDictionary<NSNumber *, MRInput *> *byNumber = [NSMutableDictionary dictionary];
    for (MRInput *i in e.inputs) byNumber[@(i.number)] = i;
    NSInteger top = 0; for (MRInput *i in e.inputs) top = MAX(top, i.number);
    NSMutableArray *created = [NSMutableArray array];
    // Un número por encima del último es una entrada creada en esta misma respuesta (último+1 = la primera creada…).
    MRInput *(^input)(id) = ^MRInput *(id n) {
        if (![n respondsToSelector:@selector(integerValue)]) return nil;
        NSInteger v = [n integerValue]; if (byNumber[@(v)]) return byNumber[@(v)];
        return (v > top && v - top - 1 < (NSInteger)created.count) ? created[v - top - 1] : nil;
    };
    // Primero se crea lo nuevo, para que las demás acciones puedan referirse a ello.
    NSMutableArray *first = [NSMutableArray array], *rest = [NSMutableArray array];
    NSMutableArray *comps = [NSMutableArray array];
    for (id a in actions) if ([a isKindOfClass:NSDictionary.class]) {
        NSString *ty = str(a[@"tipo"]);
        [[ty isEqual:@"crear"] ? first : [ty isEqual:@"composicion"] ? comps : rest addObject:a];
    }
    actions = [[first arrayByAddingObjectsFromArray:comps] arrayByAddingObjectsFromArray:rest];
    // Previo y Programa solo pueden tener una entrada: vale la última que proponga.
    for (NSString *only in @[@"previo", @"programa"]) {
        NSIndexSet *ix = [actions indexesOfObjectsPassingTest:^BOOL(NSDictionary *a, NSUInteger k, BOOL *stop) { return [str(a[@"tipo"]) isEqual:only]; }];
        if (ix.count > 1) { NSMutableArray *m = [actions mutableCopy]; NSMutableIndexSet *drop = [ix mutableCopy]; [drop removeIndex:ix.lastIndex]; [m removeObjectsAtIndexes:drop]; actions = m; }
    }
    NSString *(^name)(MRInput *) = ^NSString *(MRInput *i) { return [NSString stringWithFormat:@"%ld «%@»", (long)i.number, i.title]; };
    [e commitPendingUndo];
    NSDictionary *settingsBefore = @{@"general": MREngine.generalSettings, @"record": e.recordSettings};
    // Foto de lo que la IA puede tocar en las entradas (orden, nombre, categoría, plegado y audio).
    NSMutableArray *snapshot = [NSMutableArray array];
    for (MRInput *i in e.inputs) [snapshot addObject:@{@"input": i, @"number": @(i.number), @"title": i.title ?: @"", @"group": i.groupName ?: @"", @"collapsed": @([i.settingsSnapshot[@"mesaCollapsed"] boolValue]),
                                                     @"muted": @(i.volmeter && [e isMuted:i]), @"volume": @(i.volmeter ? [e volumeOf:i] : 1), @"buses": @(i.buses)}];
    NSMutableArray *done = [NSMutableArray array]; NSArray *order = nil; BOOL inputs = NO, buses = NO, settings = NO;
    NSDictionary *openPage = nil; BOOL openTitler = NO; NSInteger skipped = 0;
    NSMutableArray<MRInput *> *toDelete = [NSMutableArray array]; NSMutableDictionary *pending = [NSMutableDictionary dictionary], *pendingAction = [NSMutableDictionary dictionary]; NSMutableArray<NSString *> *skippedText = [NSMutableArray array];
    NSDictionary *engineBefore = nil;
    for (NSDictionary *a in actions) if ([a isKindOfClass:NSDictionary.class] && [str(a[@"tipo"]) isEqual:@"eliminar"] && requested(@"eliminar", request)) { engineBefore = [e undoState]; break; }
    for (NSDictionary *a in actions) {
        if (![a isKindOfClass:NSDictionary.class]) continue;
        NSString *t = str(a[@"tipo"]);
        if (!requested(t, request)) { skipped++; [skippedText addObject:describe(a)]; continue; }
        if ([t isEqual:@"renombrar"]) {
            MRInput *i = input(a[@"entrada"]); NSString *n = str(a[@"nombre"]);
            if (!i || !n.length || [n isEqual:i.title]) continue;
            if (n.length > 40) n = [n substringToIndex:40];
            [done addObject:[NSString stringWithFormat:BCTr(@"Entrada %@ → «%@»"), name(i), n]]; i.title = n; inputs = YES;
        } else if ([t isEqual:@"grupo"]) {
            NSString *g = str(a[@"grupo"]) ?: @""; NSMutableArray *who = [NSMutableArray array];
            if (g.length > 24) g = [g substringToIndex:24];
            if ([g isEqual:@"Todas"]) continue;
            for (id n in [a[@"entradas"] isKindOfClass:NSArray.class] ? a[@"entradas"] : @[]) { MRInput *i = input(n); if (i && ![i.groupName isEqual:g]) { i.groupName = g; [who addObject:@(i.number).stringValue]; } }
            if (who.count) { inputs = YES; [done addObject:g.length ? [NSString stringWithFormat:BCTr(@"Categoría «%@»: entradas %@"), g, [who componentsJoinedByString:@", "]] : [NSString stringWithFormat:BCTr(@"Entradas %@ vuelven a su categoría automática"), [who componentsJoinedByString:@", "]]]; }
        } else if ([t isEqual:@"ordenar"]) {
            NSMutableArray *o = [NSMutableArray array];
            for (id n in [a[@"orden"] isKindOfClass:NSArray.class] ? a[@"orden"] : @[]) { MRInput *i = input(n); if (i && ![o containsObject:i]) [o addObject:i]; }
            if (o.count) order = o;
        } else if ([t isEqual:@"plegar"] || [t isEqual:@"desplegar"]) {
            BOOL fold = [t isEqual:@"plegar"]; NSMutableArray *who = [NSMutableArray array];
            for (id n in [a[@"entradas"] isKindOfClass:NSArray.class] ? a[@"entradas"] : @[]) {
                MRInput *i = input(n); if (!i || [i.settingsSnapshot[@"mesaCollapsed"] boolValue] == fold) continue;
                [e setInput:i collapsed:fold]; [who addObject:@(i.number).stringValue];
            }
            if (who.count) { inputs = YES; [done addObject:[NSString stringWithFormat:BCTr(@"%@ las entradas %@"), fold ? BCTr(@"Plegadas") : BCTr(@"Desplegadas"), [who componentsJoinedByString:@", "]]]; }
        } else if ([t isEqual:@"silenciar"] || [t isEqual:@"activar_audio"]) {
            MRInput *i = input(a[@"entrada"]); if (!i) continue;
            if (!i.volmeter) { NSString *note = [NSString stringWithFormat:BCTr(@"La entrada %@ no tiene audio: no he cambiado nada en ella."), name(i)]; if (![done containsObject:note]) [done addObject:note]; continue; }
            BOOL mute = [t isEqual:@"silenciar"]; if ([e isMuted:i] == mute) continue;
            [e setMuted:mute input:i]; [done addObject:[NSString stringWithFormat:BCTr(@"Audio de %@ %@"), name(i), mute ? @"apagado" : @"encendido"]]; inputs = YES;
        } else if ([t isEqual:@"volumen"]) {
            MRInput *i = input(a[@"entrada"]); if (!i) continue;
            if (!i.volmeter) { NSString *note = [NSString stringWithFormat:BCTr(@"La entrada %@ no tiene audio: no he cambiado nada en ella."), name(i)]; if (![done containsObject:note]) [done addObject:note]; continue; }
            float v = MAX(0, MIN(100, [a[@"porcentaje"] floatValue])) / 100.f;
            [e setVolume:v input:i]; [done addObject:[NSString stringWithFormat:BCTr(@"Volumen de %@ al %.0f%%"), name(i), v * 100]]; inputs = YES;
        } else if ([t isEqual:@"enviar_a_bus"] || [t isEqual:@"quitar_de_bus"]) {
            MRInput *i = input(a[@"entrada"]); if (!i) continue;
            if (!i.volmeter) { NSString *note = [NSString stringWithFormat:BCTr(@"La entrada %@ no tiene audio: no he cambiado nada en ella."), name(i)]; if (![done containsObject:note]) [done addObject:note]; continue; }
            NSUInteger b = [@[@"Master", @"A", @"B", @"C", @"D", @"E"] indexOfObject:str(a[@"bus"]) ?: @""]; if (b == NSNotFound) continue;
            BOOL on = [t isEqual:@"enviar_a_bus"]; if ([i onBus:b] == on) continue;
            [i setBus:b on:on]; [e updateMixersFor:i]; if (b > 2) buses = YES;
            [done addObject:[NSString stringWithFormat:@"%@ %@ %@", name(i), on ? BCTr(@"envía al") : BCTr(@"deja de enviar al"), b ? [@"bus " stringByAppendingString:str(a[@"bus"])] : @"Master"]]; inputs = YES;
        } else if ([t isEqual:@"composicion"]) {
            NSString *pn = str(a[@"plantilla"]); NSDictionary *tpl = nil;
            for (NSDictionary *x in BCCompositionTemplates()) if ([x[@"name"] isEqual:pn]) tpl = x;
            if (!tpl) continue;
            NSUInteger n = [tpl[@"slots"] unsignedIntegerValue]; NSArray *letters = BCCompositionLetters();
            NSMutableArray<MRInput *> *people = [NSMutableArray array];
            // En los huecos van personas o pantallas: cámaras, invitados (VDO.Ninja), vídeos, pantallas, SRT. No textos, imágenes ni colores.
            BOOL (^person)(MRInput *) = ^BOOL(MRInput *i) {
                if (BCCompositionInfo(i)) return NO;
                if (i.kind == MRInputKindBrowser) return MRIsGuestHost([NSURL URLWithString:[i.settingsSnapshot[@"url"] description] ?: @""].host);
                return i.kind == MRInputKindCamera || i.kind == MRInputKindVideoFile || i.kind == MRInputKindScreen || i.kind == MRInputKindSRT;
            };
            for (id x in [a[@"entradas"] isKindOfClass:NSArray.class] ? a[@"entradas"] : @[]) {
                MRInput *i = input(x); if (i && person(i) && ![people containsObject:i]) [people addObject:i];
            }
            // Si faltan, las cámaras (también las que acaba de crear) e invitados de la mesa, en su orden.
            if (people.count < n) for (MRInput *i in e.inputs) if ((i.kind == MRInputKindCamera || (i.kind == MRInputKindBrowser && person(i))) && ![people containsObject:i] && people.count < n) [people addObject:i];
            NSMutableDictionary *slots = [NSMutableDictionary dictionary]; NSMutableArray *who = [NSMutableArray array];
            for (NSUInteger k = 0; k < MIN(n, people.count); k++) { slots[letters[k]] = @([people[k] number]); [who addObject:[NSString stringWithFormat:@"%@ = %@", letters[k], [people[k] title]]]; }
            NSString *style = str(a[@"estilo"]); if (![@[@"Noche", @"Cálido", @"Grafito", @"Claro"] containsObject:style ?: @""]) style = @"Noche";
            NSArray *made = BCCompositionCreate(tpl[@"id"], style, slots, @[], nil);
            if (!made.count) { [done addObject:[NSString stringWithFormat:BCTr(@"No se pudo crear la composición «%@»."), pn]]; continue; }
            [created addObjectsFromArray:made]; inputs = YES;
            [done addObject:[NSString stringWithFormat:BCTr(@"Nueva composición «%@» (%lu tomas, entradas %ld–%ld, fondo %@)%@"), pn, (unsigned long)made.count,
                             (long)((MRInput *)made.firstObject).number, (long)((MRInput *)made.lastObject).number, style,
                             who.count ? [NSString stringWithFormat:@": %@", [who componentsJoinedByString:@", "]] : BCTr(@": huecos sin asignar (elígelos en ⚙ ▸ Composición)")]];
            if (who.count && who.count < n) [done addObject:[NSString stringWithFormat:BCTr(@"Faltan %lu personas en «%@»: asígnalas en ⚙ ▸ Composición."), (unsigned long)(n - who.count), pn]];
        } else if ([t isEqual:@"eliminar"]) {
            for (id n in [a[@"entradas"] isKindOfClass:NSArray.class] ? a[@"entradas"] : @[]) { MRInput *i = input(n); if (i && ![toDelete containsObject:i]) [toDelete addObject:i]; }
        } else if ([t isEqual:@"crear"]) {
            NSString *c = str(a[@"clase"]), *n = str(a[@"nombre"]), *v = str(a[@"valor"]); MRInput *made = nil;
            if ([c isEqual:@"camara"]) {
                NSDictionary *dev = nil; NSString *fv = plain(v ?: @"");
                for (NSDictionary *d in [e availableDevicesForKind:MRInputKindCamera]) {
                    NSString *fd = plain(d[@"name"]);
                    if (!(fv.length >= 3 && ([fd rangeOfString:fv].location != NSNotFound || [fv rangeOfString:fd].location != NSNotFound))) continue;
                    // Solo si la petición nombra ese dispositivo: «VC Camera» no es «OBS Virtual Camera».
                    BOOL named = NO;
                    for (NSString *w in [fd componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet])
                        if (w.length >= 4 && ![@[@"camara", @"camera", @"virtual", @"webcam"] containsObject:w] && [plain(request) rangeOfString:w].location != NSNotFound) named = YES;
                    if (named) { dev = d; break; }
                }
                if (!dev) {   // «mi cámara»: la primera cámara real conectada que aún no tenga entrada
                    for (NSDictionary *d in [e availableDevicesForKind:MRInputKindCamera]) {
                        if ([plain(d[@"name"]) rangeOfString:@"virtual|obs|boig|desk view|vista de escritorio" options:NSRegularExpressionSearch].location != NSNotFound) continue;
                        BOOL have = NO; for (MRInput *o in e.inputs) if (o.kind == MRInputKindCamera && [o.settingsSnapshot[@"device"] isEqual:d[@"id"]]) have = YES;
                        if (!have) { dev = d; if (!n.length || [plain(n) isEqual:plain(v ?: @"")]) n = nil; break; }
                    }
                }
                if (!dev) {   // sin dispositivo: el nombre solo vale si sale de la petición; si no, «Cámara N»
                    BOOL ok = NO;
                    for (NSString *w in [plain(n ?: @"") componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet])
                        if (w.length >= 3 && ![@[@"camara", @"camera"] containsObject:w] && [plain(request) rangeOfString:w].location != NSNotFound) ok = YES;
                    if (!ok) { NSInteger k = 1; for (MRInput *o in e.inputs) if (o.kind == MRInputKindCamera) k++; n = [NSString stringWithFormat:BCTr(@"Cámara %ld"), (long)k]; }
                }
                if (!n.length) n = dev ? dev[@"name"] : @"Cámara";
                NSMutableDictionary *st = [@{@"enable_audio": @NO, @"use_preset": @YES, @"preset": AVCaptureSessionPresetHigh} mutableCopy];
                if (dev) { st[@"device"] = dev[@"id"]; st[@"device_name"] = dev[@"name"]; }
                made = [e addInputKind:MRInputKindCamera title:n settings:st];
                if (made && !dev) { [created addObject:made]; inputs = YES;
                    [done addObject:[NSString stringWithFormat:BCTr(@"Nueva entrada %@ (cámara) sin dispositivo: cuando conectes la cámara, elígela en ⚙ ▸ Fuente."), name(made)]]; continue; }
            } else if ([c isEqual:@"microfono"]) {
                NSArray *list = [e availableDevicesForKind:MRInputKindAudio]; NSDictionary *dev = nil; NSString *fv = plain(v ?: @"");
                if (fv.length >= 2) for (NSDictionary *d in list) { NSString *fd = plain(d[@"name"]); if ([fd rangeOfString:fv].location != NSNotFound || [fv rangeOfString:fd].location != NSNotFound) { dev = d; break; } }
                if (!dev) for (NSDictionary *d in list) { NSString *fd = plain(d[@"name"]);   // el micrófono que nombra la petición («el Wave»)
                    for (NSString *w in [fd componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet])
                        if (w.length >= 4 && ![@[@"microfono", @"micro", @"audio", @"input", @"entrada"] containsObject:w] && [plain(request) rangeOfString:w].location != NSNotFound) { dev = d; break; }
                    if (dev) break; }
                if (!dev && list.count == 1) dev = list.firstObject;
                // «Wave Link Stream Mix» es una mezcla virtual: si hay un micrófono de verdad de la misma marca («Wave XLR»), ese.
                if (dev && [plain(dev[@"name"]) rangeOfString:@" mix|virtual|zoom|teams" options:NSRegularExpressionSearch].location != NSNotFound) {
                    NSArray *ws = [plain(dev[@"name"]) componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet];
                    for (NSDictionary *d in list) { NSString *fd = plain(d[@"name"]);
                        if ([fd rangeOfString:@" mix|virtual|zoom|teams|iphone" options:NSRegularExpressionSearch].location != NSNotFound) continue;
                        BOOL share = NO; for (NSString *w in ws) if (w.length >= 4 && ![@[@"link", @"stream", @"chat"] containsObject:w] && [fd rangeOfString:w].location != NSNotFound) share = YES;
                        if (share) { dev = d; break; } }
                }
                if (!dev) { [done addObject:list.count ? [NSString stringWithFormat:BCTr(@"¿Qué micrófono? Conectados: %@."), [[list valueForKey:@"name"] componentsJoinedByString:@", "]] : BCTr(@"No hay ningún micrófono conectado.")]; continue; }
                BOOL have = NO; for (MRInput *o in e.inputs) if (o.kind == MRInputKindAudio && [o.settingsSnapshot[@"device_id"] isEqual:dev[@"id"]]) have = YES;
                if (have) { [done addObject:[NSString stringWithFormat:BCTr(@"El micrófono «%@» ya tiene su entrada."), dev[@"name"]]]; continue; }
                if (!n.length || [plain(n) isEqual:plain(v ?: @"")] || [plain(n) rangeOfString:@" mix"].location != NSNotFound) n = dev[@"name"];
                made = [e addInputKind:MRInputKindAudio title:n settings:@{@"device_id": dev[@"id"]}];
            } else if ([c isEqual:@"invitado"]) {
                NSString *who = n.length ? n : @"Invitado";
                NSDictionary *gs = BCCallNewGuestSettings(who);
                if (gs) made = [e addInputKind:MRInputKindBrowser title:who settings:gs];
                if (made) {
                    [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:gs[@"mesaInvite"] forType:NSPasteboardTypeString];
                    [created addObject:made]; inputs = YES;
                    [done addObject:[NSString stringWithFormat:BCTr(@"Nueva entrada %@ (invitado). Su enlace ya está copiado: envíaselo y lo abre en Chrome o Safari. %@"), name(made), gs[@"mesaInvite"]]];
                    continue;
                }
            } else if ([c isEqual:@"color"]) {
                uint32_t col = abgrFromHex(v ?: @"");
                if (col && (!n.length || [n hasPrefix:@"#"])) { NSArray *w = [colourName(col) componentsSeparatedByString:@" "]; n = w.count > 1 ? [BCTr(@"Fondo ") stringByAppendingString:[[w subarrayWithRange:NSMakeRange(1, w.count - 1)] componentsJoinedByString:@" "]] : @"Color"; }
                MRInput *same = nil;
                for (MRInput *o in e.inputs) if (o.kind == MRInputKindColour && [o.settingsSnapshot[@"color"] unsignedIntValue] == col) { same = o; break; }
                if (col && same) { [done addObject:[NSString stringWithFormat:BCTr(@"No creo otro fondo igual: ya existe la entrada %@ con ese color."), name(same)]]; continue; }
                if (col) made = [e addInputKind:MRInputKindColour title:n settings:@{@"color": @(col)}];
            }
            else if ([c isEqual:@"texto"] && v.length) made = [e addInputKind:MRInputKindTitle title:n.length ? n : @"Texto" settings:@{@"text": v}];
            else if ([c isEqual:@"web"]) {
                NSString *url = [v hasPrefix:@"http"] ? v : [@"https://" stringByAppendingString:v ?: @""];
                NSURL *u = [NSURL URLWithString:url];
                if (u.host.length && [@[@"http", @"https"] containsObject:u.scheme.lowercaseString]) made = [e addInputKind:MRInputKindBrowser title:n.length ? n : u.host settings:@{@"url": url, @"width": @1920, @"height": @1080}];
            }
            if (made) { [created addObject:made]; [done addObject:[NSString stringWithFormat:BCTr(@"Nueva entrada %@ (%@)"), name(made), [c isEqual:@"camara"] ? @"cámara" : c]]; inputs = YES; }
        } else if ([t isEqual:@"previo"] || [t isEqual:@"programa"]) {
            MRInput *i = input(a[@"entrada"]); if (!i) continue;
            pending[t] = i;   // se aplica al final, cuando ya existe todo lo creado
            pendingAction[t] = a;
        } else if ([t isEqual:@"overlay"]) {
            MRInput *i = input(a[@"entrada"]); NSInteger ch = [a[@"canal"] integerValue]; if (!i || ch < 1 || ch > 8) continue;
            BOOL was = [e overlayInput:ch] == i;
            [e toggleOverlay:ch input:i]; [done addObject:[NSString stringWithFormat:BCTr(@"%@ %@ overlay %ld"), name(i), was ? BCTr(@"sale del") : BCTr(@"entra en el"), (long)ch]];
        } else if ([t isEqual:@"titler"]) {
            openTitler = YES;
        } else if ([t isEqual:@"abrir"]) {
            NSString *p = str(a[@"pagina"]); MRInput *i = [a[@"entrada"] integerValue] ? input(a[@"entrada"]) : nil;
            if (i ? [inputPages() containsObject:p] : [generalPages() containsObject:p]) openPage = @{@"page": p, @"input": i ?: NSNull.null};
        } else if ([t isEqual:@"ajuste"]) {
            NSString *k = str(a[@"clave"]), *v = str(a[@"valor"]);
            NSMutableDictionary *r = [e.recordSettings mutableCopy], *g = [MREngine.generalSettings mutableCopy];
            NSString *what = nil;
            if ([k isEqual:@"formato_grabacion"] && [MREngine.fileFormats containsObject:v]) { r[@"format"] = v; what = [BCTr(@"Formato de grabación: ") stringByAppendingString:v]; }
            else if ([k isEqual:@"calidad_grabacion"] && [@[@"Estándar", @"Alta"] containsObject:v]) { r[@"quality"] = v; what = [BCTr(@"Calidad de grabación: ") stringByAppendingString:v]; }
            else if ([k isEqual:@"resolucion_grabacion"] && [@[@"1080", @"2160"] containsObject:v]) { r[@"resolution"] = @(v.intValue); what = [NSString stringWithFormat:BCTr(@"Resolución de grabación: %@p"), v]; }
            else if ([k isEqual:@"pausa_tras_transicion"] && [@[@"si", @"no"] containsObject:v]) { g[@"pauseAfterTransition"] = @([v isEqual:@"si"]); what = [BCTr(@"Pausa de vídeos tras la transición: ") stringByAppendingString:v]; }
            else if ([k isEqual:@"autoguardado"] && [@[@"5", @"15", @"30", @"60", @"120"] containsObject:v]) { g[@"autosave"] = @(v.intValue); what = [NSString stringWithFormat:BCTr(@"Autoguardado cada %@ s"), v]; }
            if (!what) continue;
            BOOL ok = [k hasSuffix:@"_grabacion"] ? [e saveRecordSettings:r] : [MREngine saveGeneralSettings:g];
            if (ok) { [done addObject:what]; settings = YES; }
        }
    }
    if (order.count) {
        NSMutableArray *all = [order mutableCopy];
        for (MRInput *i in e.inputs) if (![all containsObject:i]) [all addObject:i];
        if (![all isEqualToArray:e.inputs]) {
            NSMutableArray *names = [NSMutableArray array]; for (MRInput *i in all) [names addObject:i.title];
            [e.inputs setArray:all]; [e renumberInputsByPosition]; inputs = YES;
            [done addObject:[NSString stringWithFormat:BCTr(@"Nuevo orden: %@"), [names componentsJoinedByString:@", "]]];
        }
    }
    // Red de seguridad: si la petición nombra una cámara conectada («la del MacBook») y no hay entrada para ella, se crea.
    if (requested(@"crear", request) && [plain(request) rangeOfString:@"camara|webcam" options:NSRegularExpressionSearch].location != NSNotFound) {
        NSString *fq = plain(request);
        for (NSDictionary *d in [e availableDevicesForKind:MRInputKindCamera]) {
            BOOL named = NO;
            for (NSString *w in [plain(d[@"name"]) componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet])
                if (w.length >= 4 && ![@[@"camara", @"camera", @"virtual", @"webcam"] containsObject:w] && [fq rangeOfString:w].location != NSNotFound) named = YES;
            if (!named) continue;
            BOOL have = NO; for (MRInput *i in e.inputs) if (i.kind == MRInputKindCamera && [i.settingsSnapshot[@"device"] isEqual:d[@"id"]]) have = YES;
            if (have) continue;
            MRInput *made = [e addInputKind:MRInputKindCamera title:d[@"name"] settings:@{@"device": d[@"id"], @"device_name": d[@"name"], @"enable_audio": @NO, @"use_preset": @YES, @"preset": AVCaptureSessionPresetHigh}];
            if (made) { [created addObject:made]; inputs = YES; [done addObject:[NSString stringWithFormat:BCTr(@"Nueva entrada %@ (cámara que nombraste)"), name(made)]]; }
        }
    }
    // Las cámaras nuevas van con las demás cámaras, delante, no al final de la matriz.
    NSMutableArray *newCams = [NSMutableArray array]; for (MRInput *i in created) if (i.kind == MRInputKindCamera && [e.inputs containsObject:i]) [newCams addObject:i];
    if (newCams.count) {
        NSMutableArray *all = [e.inputs mutableCopy]; [all removeObjectsInArray:newCams];
        NSUInteger at = 0; while (at < all.count && ((MRInput *)all[at]).kind == MRInputKindCamera) at++;
        [all insertObjects:newCams atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(at, newCams.count)]];
        if (![all isEqualToArray:e.inputs]) {
            NSMutableArray *names = [NSMutableArray array]; for (MRInput *i in all) [names addObject:i.title];
            [e.inputs setArray:all]; [e renumberInputsByPosition];
            [done filterUsingPredicate:[NSPredicate predicateWithFormat:@"NOT (SELF BEGINSWITH %@)", BCUsesEnglish()?@"New order":@"Nuevo orden"]];
            [done addObject:[NSString stringWithFormat:BCTr(@"Nuevo orden (cámaras delante): %@"), [names componentsJoinedByString:@", "]]];
        }
    }
    // Previo / Programa: solo una entrada que la petición nombre (por número, nombre o una palabra distintiva de su nombre).
    // Si el modelo apunta a otra («la del MacBook» → entrada 1 «Texto»), se busca la que de verdad se nombró.
    __block NSString *clause = plain(request);
    BOOL (^mentioned)(MRInput *) = ^BOOL(MRInput *i) {
        NSString *fq = clause, *ft = plain(i.title ?: @"");
        if (ft.length >= 3 && [fq rangeOfString:ft].location != NSNotFound) return YES;
        if ([fq rangeOfString:[NSString stringWithFormat:@"(entrada|la|el|numero|n\\.?º?) *%ld\\b", (long)i.number] options:NSRegularExpressionSearch].location != NSNotFound) return YES;
        NSString *words = [ft stringByAppendingFormat:@" %@", plain(i.settingsSnapshot[@"device_name"] ?: @"")];
        for (NSString *w in [words componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet])
            if (w.length >= 4 && ![@[@"camara", @"camera", @"entrada", @"fondo", @"color", @"texto", @"imagen", @"video", @"virtual"] containsObject:w] && [fq rangeOfString:w].location != NSNotFound) return YES;
        return NO;
    };
    for (NSString *t in @[@"previo", @"programa"]) {
        MRInput *i = pending[t]; if (!i || ![e.inputs containsObject:i]) continue;
        // Se mira la frase donde se pide («…, pon la del MacBook en previo»), no toda la petición.
        clause = plain(request);
        for (NSString *part in [plain(request) componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@".,;:"]])
            if ([part rangeOfString:[t isEqual:@"previo"] ? @"previ|preview" : @"program|aire|corta" options:NSRegularExpressionSearch].location != NSNotFound) { clause = part; break; }
        if (!mentioned(i)) {
            MRInput *alt = nil; NSUInteger hits = 0;
            for (MRInput *o in e.inputs) if (mentioned(o)) { alt = o; hits++; }
            if (hits != 1) { skipped++; [skippedText addObject:describe(pendingAction[t])]; continue; }
            i = alt;
        }
        if ([t isEqual:@"previo"]) { [e setPreview:i]; [done addObject:[NSString stringWithFormat:BCTr(@"%@ en Previo"), name(i)]]; }
        else { [e cutTo:i]; [done addObject:[NSString stringWithFormat:BCTr(@"%@ cortada a Programa"), name(i)]]; }
    }
    // Borrar: siempre con la confirmación del usuario, como la ✕ de la caja.
    _deleteCancelled = NO;
    if (toDelete.count) {
        NSMutableArray *names = [NSMutableArray array]; for (MRInput *i in toDelete) [names addObject:name(i)];
        NSAlert *al = [NSAlert new];
        al.messageText = toDelete.count == 1 ? [NSString stringWithFormat:BCTr(@"¿Quitar la entrada %@?"), names[0]] : [NSString stringWithFormat:BCTr(@"¿Quitar %ld entradas?"), (long)toDelete.count];
        NSMutableString *info = [NSMutableString stringWithString:toDelete.count == 1 ? @"" : [[names componentsJoinedByString:@"\n"] stringByAppendingString:@"\n\n"]];
        for (MRInput *i in toDelete) if (i == e.programInput) [info appendFormat:BCTr(@"La entrada %@ está en Programa: la salida se quedará en negro.\n"), name(i)];
        [info appendString:BCTr(@"Lo pide el asistente. Puedes deshacerlo con «Deshacer lo de la IA» o ⌘Z.")];
        al.informativeText = info;
        [al addButtonWithTitle:BCTr(@"Quitar")]; [al addButtonWithTitle:BCTr(@"Cancelar")];
        BOOL ok = NSProcessInfo.processInfo.environment[@"BC_DEBUG_ASSIST_CONFIRM"] ? [NSProcessInfo.processInfo.environment[@"BC_DEBUG_ASSIST_CONFIRM"] isEqual:@"1"] : [al runModal] == NSAlertFirstButtonReturn;
        _deleteCancelled = !ok;
        if (!ok) [done addObject:BCTr(@"No he quitado ninguna entrada: lo has cancelado.")];
        else {
            NSMutableArray *gone = [NSMutableArray array];
            for (MRInput *i in toDelete) { if (![e.inputs containsObject:i]) continue; NSString *nm = name(i); [e removeInput:i]; if (![e.inputs containsObject:i]) [gone addObject:nm]; }
            if (gone.count) { inputs = YES; [done addObject:[NSString stringWithFormat:BCTr(@"Quitada%@ %@ %@"), gone.count == 1 || BCUsesEnglish() ? @"" : @"s", gone.count == 1 ? BCTr(@"la entrada") : BCTr(@"las entradas"), [gone componentsJoinedByString:@", "]]]; }
            if (gone.count < toDelete.count) [done addObject:BCTr(@"Alguna entrada no se ha podido quitar (por ejemplo, porque el MultiCorder la está grabando).")];
        }
    }
    BOOL deleted = engineBefore && inputs && toDelete.count && ![done.lastObject hasPrefix:@"No he quitado"];
    if (inputs) [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
    if (buses) [NSNotificationCenter.defaultCenter postNotificationName:@"BCAudioBusesChanged" object:nil];
    [e commitPendingUndo];
    if (inputs || settings) { _inputsChanged = inputs; _snapshot = inputs ? snapshot : nil; _created = inputs ? created : nil; _engineBefore = deleted ? engineBefore : nil; _settingsBefore = settings ? settingsBefore : nil; _undo.enabled = YES; }
    _skipped = skipped; _skippedText = skippedText;
    if (skipped) MRLog(@"Asistente: %ld acciones no pedidas descartadas", (long)skipped);
    if (openTitler) { [BCTitleDesigner.shared showGallery]; [done addObject:BCTr(@"Abierto Boig Titler")]; }
    if (openPage) {
        id i = openPage[@"input"];
        [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:i == NSNull.null ? nil : i userInfo:@{@"page": openPage[@"page"]}];
        [done addObject:[NSString stringWithFormat:BCTr(@"Abierta la página «%@»"), BCTr(openPage[@"page"])]];
    }
    return done;
}
- (void)undoAI:(id)sender {
    MREngine *e = MREngine.shared;
    if ([BCAssistant productionIsLive]) { [self say:BCTr(@"No deshago cambios de la IA mientras emites o grabas; usa ⌘Z si lo necesitas.") who:BCTr(@"IA")]; return; }
    if (_inputsChanged && _engineBefore) {
        // Hubo borrados: se vuelve a la foto completa del motor (recrea lo quitado) y luego al audio y al orden de antes.
        [e commitPendingUndo];
        for (MRInput *i in _created) if ([e.inputs containsObject:i]) [e removeInput:i];
        [e restoreUndoState:_engineBefore];
        NSMutableDictionary *byNumber = [NSMutableDictionary dictionary]; for (MRInput *i in e.inputs) byNumber[@(i.number)] = i;
        NSMutableArray *order = [NSMutableArray array];
        for (NSDictionary *d in _engineBefore[@"inputs"]) { MRInput *i = byNumber[d[@"number"]]; if (i && ![order containsObject:i]) [order addObject:i]; }
        for (MRInput *i in e.inputs) if (![order containsObject:i]) [order addObject:i];
        if (![order isEqualToArray:e.inputs]) [e.inputs setArray:order];
        for (NSDictionary *d in _snapshot) {
            MRInput *i = [e.inputs containsObject:d[@"input"]] ? d[@"input"] : byNumber[d[@"number"]];
            if (!i) continue;
            if ([i.settingsSnapshot[@"mesaCollapsed"] boolValue] != [d[@"collapsed"] boolValue]) [e setInput:i collapsed:[d[@"collapsed"] boolValue]];
            if (i.volmeter) {
                if ([e isMuted:i] != [d[@"muted"] boolValue]) [e setMuted:[d[@"muted"] boolValue] input:i];
                if (fabsf([e volumeOf:i] - [d[@"volume"] floatValue]) > .001f) [e setVolume:[d[@"volume"] floatValue] input:i];
                if (i.buses != [d[@"buses"] unsignedIntValue]) { i.buses = [d[@"buses"] unsignedIntValue]; [e updateMixersFor:i]; }
            }
        }
        [e commitPendingUndo];
        [NSNotificationCenter.defaultCenter postNotificationName:@"BCAudioBusesChanged" object:nil];
    } else if (_inputsChanged) {
        [e commitPendingUndo];
        for (MRInput *i in _created) if ([e.inputs containsObject:i]) [e removeInput:i];
        NSMutableArray *order = [NSMutableArray array];
        for (NSDictionary *d in _snapshot) {
            MRInput *i = d[@"input"]; if (![e.inputs containsObject:i]) continue;   // la borró el usuario después
            [order addObject:i];
            i.title = d[@"title"]; i.groupName = d[@"group"];
            if ([i.settingsSnapshot[@"mesaCollapsed"] boolValue] != [d[@"collapsed"] boolValue]) [e setInput:i collapsed:[d[@"collapsed"] boolValue]];
            if (i.volmeter) {
                if ([e isMuted:i] != [d[@"muted"] boolValue]) [e setMuted:[d[@"muted"] boolValue] input:i];
                if (fabsf([e volumeOf:i] - [d[@"volume"] floatValue]) > .001f) [e setVolume:[d[@"volume"] floatValue] input:i];
                if (i.buses != [d[@"buses"] unsignedIntValue]) { i.buses = [d[@"buses"] unsignedIntValue]; [e updateMixersFor:i]; }
            }
        }
        for (MRInput *i in e.inputs) if (![order containsObject:i]) [order addObject:i];   // entradas añadidas después por el usuario
        if (![order isEqualToArray:e.inputs]) [e.inputs setArray:order];
        // Si antes los números iban 1, 2, 3… seguidos, se vuelven a poner así (crear y ordenar renumeran).
        BOOL contiguous = YES; NSInteger k = 1; for (NSDictionary *d in _snapshot) if ([d[@"number"] integerValue] != k++) contiguous = NO;
        if (contiguous) [e renumberInputsByPosition];
        [e commitPendingUndo];
        [NSNotificationCenter.defaultCenter postNotificationName:@"BCAudioBusesChanged" object:nil];
    }
    if (_settingsBefore) { [e saveRecordSettings:_settingsBefore[@"record"]]; [MREngine saveGeneralSettings:_settingsBefore[@"general"]]; }
    _inputsChanged = NO; _settingsBefore = nil; _snapshot = nil; _created = nil; _engineBefore = nil; _undo.enabled = NO; _lastExchange = nil;
    [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
    [self say:BCTr(@"He deshecho el último cambio de la IA.") who:BCTr(@"IA")];
}
@end

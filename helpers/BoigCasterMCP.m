// Puente MCP (stdio) entre un asistente de IA (Claude Desktop, Claude Code…) y Boig Caster Pro.
// Habla JSON-RPC 2.0 por líneas en stdin/stdout. Las llamadas a herramientas se reenvían a la app por su socket
// Unix privado (ver src/MCPServer.h); el resto del protocolo (initialize, tools/list, ping) se responde aquí,
// así Claude ve las herramientas aunque la app esté cerrada.
#import <Foundation/Foundation.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <stdio.h>

static NSString *const kVersion = @"0.6.9";

static NSString *socketPath(void) {
    NSString *env = NSProcessInfo.processInfo.environment[@"BC_MCP_SOCKET"];
    if (env.length) return env;
    char buf[PATH_MAX]; size_t n = confstr(_CS_DARWIN_USER_TEMP_DIR, buf, sizeof(buf));
    NSString *dir = n > 0 && n <= sizeof(buf) ? @(buf) : NSTemporaryDirectory();
    return [dir stringByAppendingPathComponent:@"boigcaster-mcp.sock"];
}

static void emit(NSDictionary *msg) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:msg options:NSJSONWritingWithoutEscapingSlashes error:nil];
    if (!d) return;
    fwrite(d.bytes, 1, d.length, stdout); fputc('\n', stdout); fflush(stdout);
}
static void reply(id ident, NSDictionary *result) { emit(@{@"jsonrpc":@"2.0", @"id":ident, @"result":result}); }
static void replyError(id ident, NSInteger code, NSString *message) { emit(@{@"jsonrpc":@"2.0", @"id":ident, @"error":@{@"code":@(code), @"message":message}}); }

// Envía una llamada a la app. nil si la app no está abierta.
static NSDictionary *forward(NSString *tool, NSDictionary *args) {
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    strlcpy(addr.sun_path, socketPath().fileSystemRepresentation, sizeof(addr.sun_path));
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return nil;
    int one = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) { close(fd); return nil; }
    struct timeval tv = {60, 0}; setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    NSMutableData *req = [[NSJSONSerialization dataWithJSONObject:@{@"tool":tool, @"args":args ?: @{}} options:0 error:nil] mutableCopy];
    [req appendBytes:"\n" length:1];
    const uint8_t *p = req.bytes; size_t left = req.length;
    while (left > 0) { ssize_t w = write(fd, p, left); if (w <= 0) break; p += w; left -= (size_t)w; }
    NSMutableData *buf = [NSMutableData data]; char chunk[65536];
    for (;;) { ssize_t n = read(fd, chunk, sizeof(chunk)); if (n <= 0) break; [buf appendBytes:chunk length:(NSUInteger)n]; }
    close(fd);
    id res = [NSJSONSerialization JSONObjectWithData:buf options:0 error:nil];
    return [res isKindOfClass:NSDictionary.class] ? res : @{@"text":@"Boig Caster Pro no respondió a tiempo.", @"error":@YES};
}

static NSDictionary *prop(NSString *type, NSString *desc) { return @{@"type":type, @"description":desc}; }
static NSDictionary *anyInput(NSString *desc) { return @{@"type":@[@"integer", @"string"], @"description":desc}; }
static NSDictionary *confirmProp(void) { return prop(@"boolean", @"Ponlo a true SOLO después de que el usuario haya confirmado expresamente esta acción."); }
static NSDictionary *tool(NSString *name, NSString *title, NSString *desc, NSDictionary *props, NSArray *required, NSDictionary *hints) {
    NSMutableDictionary *schema = [@{@"type":@"object", @"properties":props ?: @{}} mutableCopy];
    if (required.count) schema[@"required"] = required;
    NSMutableDictionary *ann = [@{@"title":title, @"openWorldHint":@NO} mutableCopy]; [ann addEntriesFromDictionary:hints ?: @{}];
    return @{@"name":name, @"title":title, @"description":desc, @"inputSchema":schema, @"annotations":ann};
}

static NSArray *tools(void) {
    NSDictionary *ro = @{@"readOnlyHint":@YES}, *idem = @{@"readOnlyHint":@NO, @"destructiveHint":@NO, @"idempotentHint":@YES},
                 *act = @{@"readOnlyHint":@NO, @"destructiveHint":@NO}, *danger = @{@"readOnlyHint":@NO, @"destructiveHint":@YES};
    NSString *entrada = @"Entrada: su número (p. ej. 3) o su nombre (o parte única de él). También «preview» o «programa».";
    return @[
        tool(@"shorts_guia", @"Shorts · Guía / Guide", @"Lee la skill de montaje antes de editar Shorts o Reels. Read before editing a Short or Reel.",nil,nil,ro),
        tool(@"shorts_clip", @"Shorts · Clip / Status", @"Consulta únicamente el clip compartido y el estado. Read shared caption data or local job status.",nil,nil,ro),
        tool(@"shorts_exportar", @"Shorts · Exportar / Export", @"Crea una copia local 9:16 con segmentos en orden. Render a new vertical copy. Relative seconds, max 90 s. Read shorts_guia first.",
             @{@"id":prop(@"string",@"ID de shorts_clip / shared clip ID"),
               @"estilo":@{@"type":@"string",@"enum":@[@"marca",@"neutro",@"iaqh"]},
               @"segmentos":@{@"type":@"array",@"minItems":@1,@"maxItems":@100,@"items":@{@"type":@"object",@"additionalProperties":@NO,@"properties":@{@"inicio":prop(@"number",@"Start (s)"),@"fin":prop(@"number",@"End (s)"),@"texto":prop(@"string",@"Caption, empty to omit")},@"required":@[@"inicio",@"fin",@"texto"]}}},
             @[@"id",@"segmentos"],act),
        tool(@"estado", @"Estado de la mesa",
             @"Devuelve el estado completo de Boig Caster Pro: entradas (número, nombre, tipo, texto de rótulos, volumen), qué hay en Preview y en Programa, overlays, grabación, emisiones y si se está EN DIRECTO. Llámala primero para saber qué hay.",
             nil, nil, ro),
        tool(@"ver_imagen", @"Ver imagen",
             @"Devuelve una captura (960×540) de lo que sale en Programa o de una entrada concreta, para ver cómo queda.",
             @{@"entrada":anyInput(@"«programa» (por defecto), «preview», o el número o nombre de una entrada.")}, nil, ro),
        tool(@"preparar_preview", @"Poner en Preview",
             @"Pone una entrada en Preview (no sale al aire).", @{@"entrada":anyInput(entrada)}, @[@"entrada"], idem),
        tool(@"pasar_a_programa", @"Pasar a Programa",
             @"Pasa a Programa (al aire) la entrada indicada o, si no se indica, la que esté en Preview, con la transición elegida. En directo necesita confirmar=true tras preguntar al usuario.",
             @{@"entrada":anyInput(@"Opcional: entrada que se pasa (si no, la de Preview)."),
               @"transicion":@{@"type":@"string", @"enum":@[@"corte", @"fundido", @"merge", @"slide", @"swipe", @"luma wipe", @"stinger 1", @"stinger 2"], @"description":@"Por defecto «fundido»."},
               @"confirmar":confirmProp()}, nil, act),
        tool(@"listar_acciones", @"Listar acciones", @"Lista las acciones de directo disponibles (Cut, Fade, FTB, Overlay 1–8, Stinger…).", nil, nil, ro),
        tool(@"accion", @"Acción de directo",
             @"Ejecuta una acción de directo por su nombre (de «listar_acciones»): p. ej. «Overlay 1» pone o quita como overlay la entrada de Preview; «FTB» hace fundido a negro. En directo necesita confirmar=true tras preguntar al usuario.",
             @{@"nombre":prop(@"string", @"Nombre exacto de la acción."), @"confirmar":confirmProp()}, @[@"nombre"], act),
        tool(@"cambiar_texto", @"Cambiar texto de rótulo", @"Cambia el texto de una entrada de rótulo (tipo «rótulo»).",
             @{@"entrada":anyInput(entrada), @"texto":prop(@"string", @"Texto nuevo (puede tener saltos de línea).")}, @[@"entrada", @"texto"], idem),
        tool(@"audio", @"Ajustar audio", @"Cambia el volumen (en dB, de -100 a 0), silencia/activa el sonido de una entrada o, en una cámara, elige su micrófono (p. ej. «Wave XLR», «integrado» o «silencio»).",
             @{@"entrada":anyInput(entrada), @"microfono":prop(@"string", @"Solo cámaras: nombre (o parte) del dispositivo de audio, «integrado» (el de la cámara) o «silencio»."), @"volumen_db":prop(@"number", @"Volumen en dB: 0 = máximo, -6 = la mitad, -100 = nada."), @"silenciar":prop(@"boolean", @"true silencia, false devuelve el sonido.")},
             @[@"entrada"], idem),
        tool(@"grabacion", @"Grabación", @"Inicia o detiene la grabación de Programa. Para detener hace falta confirmar=true tras preguntar al usuario.",
             @{@"accion":@{@"type":@"string", @"enum":@[@"iniciar", @"detener"]}, @"confirmar":confirmProp()}, @[@"accion"], danger),
        tool(@"emision", @"Emisión", @"Inicia o detiene la emisión de un destino (1, 2…) ya configurado en la app. Siempre necesita confirmar=true tras preguntar al usuario.",
             @{@"destino":prop(@"integer", @"Número del destino de emisión (1, 2, 3…)."), @"accion":@{@"type":@"string", @"enum":@[@"iniciar", @"detener"]}, @"confirmar":confirmProp()},
             @[@"destino", @"accion"], danger),
        tool(@"listar_plantillas", @"Listar plantillas de composición", @"Lista las plantillas de composición (id, huecos A–F, tomas) y los estilos de fondo.", nil, nil, ro),
        tool(@"diapositivas", @"Diapositivas",
             @"Carga una presentación como entrada de diapositivas (PDF, PowerPoint, Keynote, imágenes PNG/JPG o una carpeta con la secuencia) y pasa de diapositiva: siguiente, anterior, primera, ultima, ir (con numero) o ver. Sin «entrada» usa la de Programa, la de Preview o la primera de la mesa.",
             @{@"accion":prop(@"string", @"siguiente, anterior, primera, ultima, ir, ver o cargar."),
               @"numero":prop(@"integer", @"Con «ir»: número de diapositiva (1 = la primera)."),
               @"entrada":@{@"type":@[@"integer", @"string"], @"description":@"Entrada de diapositivas (número o nombre). Opcional."},
               @"archivos":@{@"type":@"array", @"items":@{@"type":@"string"}, @"description":@"Con «cargar»: rutas completas de los archivos o de una carpeta."},
               @"titulo":prop(@"string", @"Con «cargar»: nombre de la entrada.")},
             @[@"accion"], act),
        tool(@"teleprompter", @"Teleprompter",
             @"Gestiona los guiones del teleprompter (Boig Prompter) y lo controla. accion: estado, listar (números, títulos, palabras, minutos), leer, crear (titulo, texto; activar=true para cargarlo), editar (texto y/o titulo; anadir=true para añadir al final), limpiar (quita espacios y saltos sobrantes), borrar (necesita confirmar=true tras preguntar al usuario), activar (lo carga en el prompter), abrir (ventana de control), pantalla (pantalla del prompter), reproducir, pausar, inicio y modo (manual, velocidad, duracion, saltos o voz). Escribe los guiones en texto plano, con párrafos separados por una línea en blanco y frases cortas fáciles de leer en voz alta. Para cambiar de diapositiva mientras se lee, pon marcas en el texto: [DIAPO 3] va a la 3, [DIAPO] o [DIAPO +] a la siguiente y [DIAPO -] a la anterior; al llegar la marca a la línea de lectura, la diapositiva cambia sola.",
             @{@"accion":prop(@"string", @"estado, listar, leer, crear, editar, limpiar, borrar, activar, abrir, pantalla, reproducir, pausar, inicio o modo."),
               @"guion":@{@"type":@[@"integer", @"string"], @"description":@"Número (1 = el primero) o título del guion. Sin él, el activo."},
               @"titulo":prop(@"string", @"Con crear o editar: título del guion."), @"texto":prop(@"string", @"Con crear o editar: texto del guion."),
               @"anadir":prop(@"boolean", @"Con editar: añade el texto al final en vez de sustituirlo."), @"activar":prop(@"boolean", @"Con crear: cargarlo en el prompter."),
               @"modo":prop(@"string", @"Con modo: manual, velocidad, duracion, saltos o voz."), @"palabras_por_minuto":prop(@"number", @"Con modo velocidad (60–260)."),
               @"duracion_s":prop(@"number", @"Con modo duracion: segundos totales."), @"confirmar":confirmProp()},
             @[@"accion"], act),
        tool(@"crear_composicion", @"Crear composición",
             @"Crea una composición a partir de una plantilla (p. ej. «diapos» y «diapos_l» presentación con tu cámara a la derecha/izquierda, «diapos2» y «diapos2_l» presentación a dos cámaras, «camweb», «camweb_l», «camipad», «podcast2»), asignando entradas a sus huecos A–F. Crea una entrada por cada toma.",
             @{@"plantilla":prop(@"string", @"id o nombre de la plantilla (ver «listar_plantillas»)."),
               @"entradas":@{@"type":@"object", @"description":@"Huecos y entradas, p. ej. {\"A\": 1, \"B\": \"Web\"}. Para capturar el escritorio usa \"pantalla\" (o \"pantalla 2\"): se crea la captura si no existe.", @"additionalProperties":@{@"type":@[@"integer", @"string"]}},
               @"estilo":prop(@"string", @"Estilo de fondo: Noche, Cálido, Grafito, Claro o Marca (colores del kit de marca activo)."), @"titulo":prop(@"string", @"Nombre del grupo de tomas.")},
             @[@"plantilla", @"entradas"], act),
        tool(@"anadir_entrada", @"Añadir entrada",
             @"Añade una entrada nueva: camara (una cámara conectada; por defecto sin sonido, para usar un micrófono aparte), audio (micrófono o interfaz, p. ej. «Wave»), invitado (llamada Boig Call: devuelve el enlace para enviar al invitado), navegador (url), imagen o video (ruta de archivo en este Mac), color (#RRGGBB) o rotulo (texto). Si no sabes el nombre exacto de la cámara o del micrófono, omite «dispositivo» o pon parte del nombre: si no existe, el error lista los conectados.",
             @{@"tipo":@{@"type":@"string", @"enum":@[@"camara", @"audio", @"invitado", @"navegador", @"imagen", @"video", @"color", @"rotulo"]}, @"titulo":prop(@"string", @"Nombre de la entrada (opcional)."),
               @"dispositivo":prop(@"string", @"Para camara o audio: nombre (o parte) del dispositivo. Vacío = el primero conectado."),
               @"microfono":prop(@"string", @"Solo camara: «silencio» (por defecto), «integrado» o el nombre de un micrófono."),
               @"url":prop(@"string", @"Para navegador."), @"archivo":prop(@"string", @"Para imagen o video: ruta completa."), @"bucle":prop(@"boolean", @"Para video: repetir."),
               @"color":prop(@"string", @"Para color: #RRGGBB."), @"texto":prop(@"string", @"Para rotulo.")},
             @[@"tipo"], act),
        tool(@"quitar_entrada", @"Quitar entrada", @"Quita una entrada de la mesa. Siempre necesita confirmar=true tras preguntar al usuario. No se puede quitar la que está en Programa.",
             @{@"entrada":anyInput(entrada), @"confirmar":confirmProp()}, @[@"entrada"], danger),
        tool(@"mover_entrada", @"Mover entrada", @"Lleva una entrada a otra posición (1 = la primera). Las demás se desplazan y TODAS se renumeran 1, 2, 3… según su sitio, así que después los números cambian: consulta «estado».",
             @{@"entrada":anyInput(entrada), @"posicion":prop(@"integer", @"Posición nueva, desde 1.")}, @[@"entrada", @"posicion"], idem),
        tool(@"pizarra", @"Pizarra", @"Borra lo dibujado en una entrada, o abre su ventana grande (navegar y dibujar).",
             @{@"entrada":anyInput(entrada), @"accion":@{@"type":@"string", @"enum":@[@"borrar", @"abrir"]}}, @[@"entrada", @"accion"], act),
        tool(@"marca", @"Kit de marca",
             @"Devuelve el kit de marca activo del usuario (colores, tipografías, logotipos, eslogan, web, redes y estilo), el CSS con sus variables --marca-… y los rótulos de marca disponibles. Llámala antes de diseñar cualquier gráfico, inferior o cartela para que todo vaya con la marca.",
             @{@"kit":prop(@"string", @"Opcional: nombre de otro kit (si no, el activo).")}, nil, ro),
        tool(@"rotulo_marca", @"Rótulo de marca",
             @"Crea en la mesa un rótulo animado ya diseñado con la marca activa. Hay unos 90: inferiores (Apilado, Pestaña, Bloque con logo, Diagonal, Pastilla centrada, Barra gruesa, Deportivo, Dos invitados, Redes, Cita…; casi todos en tres modos: Marca, Oscuro y Claro), titulares (Noticia, Última hora, Tema del día, Pregunta del público), cartelas, pantallas (Empezamos en breve con cuenta atrás, Volvemos enseguida, Cierre, A continuación), intros de logotipo, moscas de logo, En directo, llamadas a la acción y tickers. Sin «plantilla» devuelve la lista exacta; elige según el tono del programa y no mezcles modos sin motivo.",
             @{@"plantilla":prop(@"string", @"Nombre del rótulo de marca (p. ej. «Inferior»)."),
               @"textos":@{@"type":@"object", @"description":@"Textos por nombre de capa, p. ej. {\"Nombre\": \"Ana Gómez\", \"Cargo\": \"Directora\"}.", @"additionalProperties":@{@"type":@"string"}},
               @"titulo":prop(@"string", @"Nombre de la entrada (opcional).")}, nil, act),
        tool(@"crear_grafico", @"Crear gráfico HTML",
             @"Crea (o corrige, con «entrada») un gráfico propio como entrada de la mesa: una página HTML de 1920×1080 con fondo transparente que ya incluye el CSS de la marca activa (variables --marca-primario, --marca-acento, --marca-fondo, --marca-texto, --marca-fuente-titulos, --marca-logo-main…). Sirve para inferiores, cartelas, marcadores, listas, citas, cuentas atrás o líneas gráficas a medida. Usa animaciones CSS y solo recursos locales.",
             @{@"titulo":prop(@"string", @"Nombre de la entrada."), @"html":prop(@"string", @"Contenido del <body> (o un documento HTML completo)."),
               @"css":prop(@"string", @"CSS propio (opcional). Usa las variables --marca-…."),
               @"entrada":anyInput(@"Opcional: número o nombre de un gráfico ya creado para sustituir su contenido.")}, @[@"html"], act),
        tool(@"abrir_boig_caster", @"Abrir Boig Caster Pro", @"Abre la app Boig Caster Pro si está cerrada y espera a que esté lista.", nil, nil, idem),
    ];
}

static NSDictionary *callTool(NSString *name, NSDictionary *args) {
    if ([name isEqual:@"abrir_boig_caster"]) {
        if (forward(@"estado", @{})) return @{@"content":@[@{@"type":@"text", @"text":@"Boig Caster Pro ya está abierto."}], @"isError":@NO};
        NSTask *t = [NSTask new]; t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"]; t.arguments = @[@"-b", @"com.iahoraquehago.mesa"];
        [t launchAndReturnError:nil]; [t waitUntilExit];
        for (int i = 0; i < 60; i++) { usleep(500000); if (forward(@"estado", @{})) return @{@"content":@[@{@"type":@"text", @"text":@"Boig Caster Pro está abierto y listo."}], @"isError":@NO}; }
        return @{@"content":@[@{@"type":@"text", @"text":@"Se pidió abrir Boig Caster Pro, pero aún no responde. Espera unos segundos y consulta «estado»."}], @"isError":@YES};
    }
    NSDictionary *r = forward(name, args);
    if (!r) return @{@"content":@[@{@"type":@"text", @"text":@"Boig Caster Pro no está abierto. Ábrelo (o usa «abrir_boig_caster») y vuelve a intentarlo."}], @"isError":@YES};
    NSMutableArray *content = [NSMutableArray array];
    if ([r[@"image"] isKindOfClass:NSString.class]) [content addObject:@{@"type":@"image", @"data":r[@"image"], @"mimeType":@"image/jpeg"}];
    [content addObject:@{@"type":@"text", @"text":[r[@"text"] description] ?: @""}];
    return @{@"content":content, @"isError":@([r[@"error"] boolValue])};
}

int main(void) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOFBF, 1 << 16);
        NSArray *versions = @[@"2025-11-25", @"2025-06-18", @"2025-03-26", @"2024-11-05"];
        char *line = NULL; size_t cap = 0; ssize_t len;
        while ((len = getline(&line, &cap, stdin)) > 0) {
            @autoreleasepool {
                NSData *d = [NSData dataWithBytesNoCopy:line length:(NSUInteger)len freeWhenDone:NO];
                id msg = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
                if (![msg isKindOfClass:NSDictionary.class]) { if (len > 1) replyError(NSNull.null, -32700, @"JSON no válido"); continue; }
                NSString *method = msg[@"method"]; id ident = msg[@"id"];
                if (!ident || ![method isKindOfClass:NSString.class]) continue;   // notificaciones y respuestas: nada que contestar
                NSDictionary *params = [msg[@"params"] isKindOfClass:NSDictionary.class] ? msg[@"params"] : @{};
                if ([method isEqual:@"initialize"]) {
                    NSString *asked = params[@"protocolVersion"];
                    reply(ident, @{@"protocolVersion":[versions containsObject:asked ?: @""] ? asked : versions[1],
                                   @"capabilities":@{@"tools":@{@"listChanged":@NO}},
                                   @"serverInfo":@{@"name":@"boig-caster", @"title":@"Boig Caster Pro", @"version":kVersion},
                                   @"instructions":@"Controla la mesa de realización Boig Caster Pro de este Mac. Empieza con «estado» para ver entradas, Preview y Programa. "
                                                   @"Las entradas se indican por número o por nombre. Si «en_directo» es true, no cambies Programa, ni grabación ni emisión sin preguntar antes al usuario; "
                                                   @"las herramientas te pedirán confirmar=true. Usa «ver_imagen» para comprobar visualmente el resultado. "
                                                   @"Para cualquier gráfico, rótulo o composición, consulta antes «marca» y respeta los colores, tipografías y logotipos del usuario. Para Shorts y Reels lee shorts_guia. For Shorts and Reels read shorts_guia. Reply in the user’s language."});
                } else if ([method isEqual:@"ping"]) reply(ident, @{});
                else if ([method isEqual:@"tools/list"]) reply(ident, @{@"tools":tools()});
                else if ([method isEqual:@"tools/call"]) {
                    NSString *name = params[@"name"]; NSDictionary *args = [params[@"arguments"] isKindOfClass:NSDictionary.class] ? params[@"arguments"] : @{};
                    if (![name isKindOfClass:NSString.class] || ![[tools() valueForKey:@"name"] containsObject:name]) replyError(ident, -32602, [NSString stringWithFormat:@"Herramienta desconocida: %@", name]);
                    else reply(ident, callTool(name, args));
                } else if ([method isEqual:@"resources/list"]) reply(ident, @{@"resources":@[]});
                else if ([method isEqual:@"prompts/list"]) reply(ident, @{@"prompts":@[]});
                else replyError(ident, -32601, [NSString stringWithFormat:@"Método no soportado: %@", method]);
            }
        }
        free(line);
    }
    return 0;
}

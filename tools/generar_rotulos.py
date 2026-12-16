#!/usr/bin/env python3
# Genera las plantillas de rótulos incluidas en Boig Caster Pro (resources/Rotulos/*.bctitle).
# Diseños originales de Boig: no copian plantillas de ningún otro programa.
# Uso: python3 tools/generar_rotulos.py   (sobrescribe solo los archivos que genera)
import json, os

OUT = os.path.join(os.path.dirname(__file__), '..', 'resources', 'Rotulos')

# ---------- piezas ----------
def solid(c): return {"color": c}
def lin(stops, horizontal=True):
    return {"gradient": "linear", "start": [0, 0] if horizontal else [0, 0], "end": [1, 0] if horizontal else [0, 1],
            "stops": [[i / (len(stops) - 1), c] for i, c in enumerate(stops)]}
def diag(stops): return {"gradient": "linear", "start": [0, 0], "end": [1, 1], "stops": [[i / (len(stops) - 1), c] for i, c in enumerate(stops)]}
def shadow(color="#99000000", blur=10, distance=3, angle=90): return {"type": "shadow", "color": color, "blur": blur, "distance": distance, "angle": angle}
def skew(x): return {"type": "skew", "x": x, "y": 0}

def rect(name, x, y, w, h, fill=None, radius=0, stroke=None, sw=0, fx=None, **kw):
    d = {"type": "rect", "name": name, "x": x, "y": y, "w": w, "h": h}
    if fill: d["fill"] = fill
    if radius: d["radius"] = radius
    if stroke: d["stroke"] = solid(stroke); d["strokeWidth"] = sw
    if fx: d["effects"] = fx
    d.update(kw); return d
def ellipse(name, x, y, w, h, fill=None, stroke=None, sw=0, fx=None):
    d = rect(name, x, y, w, h, fill, 0, stroke, sw, fx); d["type"] = "ellipse"; return d
def text(name, x, y, w, h, t, size, font="Avenir Next", color="#FFFFFFFF", bold=False, italic=False, align="left", valign="center", fx=None, **kw):
    d = {"type": "text", "name": name, "x": x, "y": y, "w": w, "h": h, "text": t, "font": font, "size": size, "fill": solid(color),
         "align": align, "valign": valign}
    if bold: d["bold"] = True
    if italic: d["italic"] = True
    if fx: d["effects"] = fx
    d.update(kw); return d
def ticker(name, x, y, w, h, items, size, font="Avenir Next", color="#FFFFFFFF", bold=False, speed=140, gap=34, sep="•", sepColor=None):
    d = {"type": "ticker", "name": name, "x": x, "y": y, "w": w, "h": h, "items": items, "font": font, "size": size,
         "bold": bold, "fill": solid(color), "speed": speed, "gap": gap, "direction": "left"}
    if sep: d["separator"] = sep; d["separatorColor"] = sepColor or color
    return d
def group(name, x, y, w, h, children, **kw):
    d = {"type": "group", "name": name, "x": x, "y": y, "w": w, "h": h, "children": children}; d.update(kw); return d
def a(type, target, duration=.45, delay=0, ease="in", direction=None, **kw):
    d = {"type": type, "target": target, "duration": duration, "ease": ease}
    if delay: d["delay"] = delay
    if direction: d["direction"] = direction
    d.update(kw); return d

TEXT_SHADOW = [shadow("#E6000000", 14, 2)]   # texto sin fondo: sombra marcada para leerse sobre cualquier imagen
NEWS = ["Bienvenidos a la retransmisión", "Edita estas noticias desde el diseñador", "Separa cada noticia con una barra vertical"]

T = {}
def tpl(file, category, layers, inn, out, loop=None, desc=""):
    d = {"format": "boig-title", "version": 1, "width": 1920, "height": 1080, "name": file, "category": category,
         "description": desc, "layers": layers, "in": inn, "out": out}
    if loop: d["loop"] = loop
    T[file] = d

# ---------- INFERIORES ----------
tpl("Inferior · Línea fina", "Inferiores",
    [group("Rótulo", 120, 840, 900, 140, [
        text("Nombre", 0, 0, 900, 66, "Nombre y apellido", 54, bold=True, fx=TEXT_SHADOW),
        rect("Línea", 0, 72, 420, 3, solid("#FF39D2C0")),
        text("Cargo", 0, 82, 900, 46, "Cargo o descripción", 32, color="#FFF2F7F8", fx=TEXT_SHADOW)])],
    [a("reveal", "Línea", .5, direction="left"), a("slide", "Nombre", .45, .15, direction="bottom", distance=30), a("slide", "Cargo", .45, .3, direction="bottom", distance=24)],
    [a("fade", "Rótulo", .3, ease="out"), a("reveal", "Línea", .3, direction="right", ease="out")],
    desc="Minimalista: nombre, línea de acento y cargo sin fondo.")

tpl("Inferior · Bloques", "Inferiores",
    [group("Rótulo", 120, 820, 680, 130, [
        group("Placa", 0, 0, 640, 78, [rect("Fondo nombre", 0, 0, 640, 78, solid("#FFF5B700")),
            text("Nombre", 24, 0, 600, 78, "Nombre y apellido", 46, "Avenir Next Condensed", "#FF111111", bold=True, upper=True)]),
        group("Sub", 0, 78, 520, 50, [rect("Fondo cargo", 0, 0, 520, 50, solid("#FF111111")),
            text("Cargo", 24, 0, 480, 50, "Cargo o descripción", 28)])])],
    [a("expand", "Placa", .4, direction="left"), a("expand", "Sub", .4, .2, direction="left")],
    [a("expand", "Sub", .28, ease="out", direction="left"), a("expand", "Placa", .3, .12, ease="out", direction="left")],
    desc="Dos bloques sólidos que se despliegan desde la izquierda.")

tpl("Inferior · Cristal", "Inferiores",
    [group("Panel", 120, 820, 760, 140, [
        rect("Fondo", 0, 0, 760, 140, solid("#B3101622"), 22, "#40FFFFFF", 1.5),
        ellipse("Punto", 34, 40, 18, 18, solid("#FF7CF29A")),
        text("Nombre", 70, 16, 660, 60, "Nombre y apellido", 48, bold=True),
        text("Cargo", 70, 80, 660, 42, "Cargo o descripción", 28, color="#FFB8C4D6")])],
    [a("zoomFade", "Panel", .5)], [a("zoomFade", "Panel", .3, ease="out")],
    loop=[a("pulse", "Punto", speed=.7, min=.3)], desc="Panel translúcido redondeado con indicador que late.")

tpl("Inferior · Barra vertical", "Inferiores",
    [group("Rótulo", 120, 800, 840, 150, [
        rect("Barra", 0, 0, 10, 150, lin(["#FFFF4D6D", "#FFFF9F43"], False)),
        group("Textos", 30, 0, 800, 150, [
            text("Nombre", 0, 8, 800, 76, "Nombre y apellido", 60, "Futura", bold=True, fx=TEXT_SHADOW),
            text("Cargo", 0, 86, 800, 50, "Cargo o descripción", 30, "Futura", "#FFFFD9C7", fx=TEXT_SHADOW)], clip=True)])],
    [a("expand", "Barra", .35, direction="top"), a("reveal", "Textos", .55, .25, direction="left", ease="inout")],
    [a("reveal", "Textos", .35, ease="out", direction="left"), a("expand", "Barra", .25, .3, ease="out", direction="bottom")],
    desc="Barra de color vertical y texto que se descubre a su lado.")

tpl("Inferior · Doble placa", "Inferiores",
    [group("Rótulo", 120, 826, 640, 130, [
        group("Placa", 0, 0, 600, 74, [rect("Fondo nombre", 0, 0, 600, 74, solid("#FFFFFFFF"), 4),
            text("Nombre", 26, 0, 560, 74, "Nombre y apellido", 44, color="#FF0B1F3A", bold=True)]),
        group("Sub", 40, 80, 480, 46, [rect("Fondo cargo", 0, 0, 480, 46, solid("#FF1D4ED8"), 4),
            text("Cargo", 20, 0, 440, 46, "Cargo o descripción", 26)])])],
    [a("fly", "Placa", .5, direction="left"), a("fly", "Sub", .5, .12, direction="left")],
    [a("fly", "Sub", .35, ease="out", direction="left"), a("fly", "Placa", .35, .1, ease="out", direction="left")],
    desc="Placa blanca y placa azul que entran deslizándose.")

tpl("Inferior · Pastilla con iniciales", "Inferiores",
    [group("Rótulo", 120, 850, 720, 110, [
        rect("Pastilla", 0, 0, 720, 110, solid("#F21B1B24"), 55),
        group("Avatar", 10, 10, 90, 90, [ellipse("Círculo", 0, 0, 90, 90, diag(["#FFFF6B6B", "#FFFFC15E"])),
            text("Iniciales", 0, 0, 90, 90, "NA", 38, bold=True, align="center")]),
        text("Nombre", 122, 14, 570, 50, "Nombre y apellido", 40, bold=True),
        text("Cargo", 122, 60, 570, 38, "Cargo o descripción", 27, color="#FFC9CED8")])],
    [a("zoom", "Avatar", .5, ease="back"), a("expand", "Pastilla", .45, .15, direction="left"), a("fade", "Nombre", .3, .4), a("fade", "Cargo", .3, .5)],
    [a("fade", "Nombre", .15, ease="out"), a("fade", "Cargo", .15, ease="out"), a("expand", "Pastilla", .3, .1, ease="out", direction="left"), a("zoom", "Avatar", .3, .25, ease="backOut")],
    desc="Pastilla redondeada con círculo de iniciales que rebota.")

tpl("Inferior · Diagonal", "Inferiores",
    [group("Rótulo", 110, 820, 760, 150, [
        group("Placa", 0, 0, 720, 90, [rect("Fondo nombre", 0, 0, 720, 90, solid("#FF7C3AED"), fx=[skew(-15)]),
            text("Nombre", 40, 0, 640, 90, "Nombre y apellido", 50, "Avenir Next Condensed", bold=True, italic=True, upper=True)]),
        group("Sub", 50, 96, 480, 46, [rect("Fondo cargo", 0, 0, 480, 46, solid("#FF111827"), fx=[skew(-15)]),
            text("Cargo", 30, 0, 430, 46, "Cargo o descripción", 26, color="#FFE9D5FF")])])],
    [a("slide", "Placa", .45, direction="right", distance=140, ease="back"), a("slide", "Sub", .45, .15, direction="right", distance=140, ease="back")],
    [a("slide", "Sub", .3, direction="left", distance=100, ease="out"), a("slide", "Placa", .3, .1, direction="left", distance=100, ease="out")],
    desc="Placas inclinadas con impulso y rebote.")

tpl("Inferior · Rotulador", "Inferiores",
    [group("Rótulo", 120, 820, 900, 150, [
        rect("Marca", -12, 6, 720, 72, solid("#E6FFE14D"), fx=[skew(-8)]),
        text("Nombre", 0, 0, 900, 84, "Nombre y apellido", 60, "Georgia", "#FF111111", bold=True),
        text("Cargo", 0, 90, 900, 46, "Cargo o descripción", 30, "Georgia", italic=True, fx=TEXT_SHADOW)])],
    [a("reveal", "Marca", .45, direction="left", ease="inout"), a("fade", "Nombre", .3, .2), a("slide", "Cargo", .4, .35, direction="bottom", distance=20)],
    [a("fade", "Cargo", .2, ease="out"), a("fade", "Nombre", .2, ease="out"), a("reveal", "Marca", .35, .1, direction="right", ease="inout")],
    desc="Nombre sobre trazo de rotulador amarillo, estilo editorial.")

tpl("Inferior · Esquinas", "Inferiores",
    [group("Rótulo", 120, 800, 760, 160, [
        group("Esquina A", 0, 0, 60, 60, [rect("A1", 0, 0, 60, 4, solid("#FF00E5FF")), rect("A2", 0, 0, 4, 60, solid("#FF00E5FF"))]),
        group("Esquina B", 700, 100, 60, 60, [rect("B1", 0, 56, 60, 4, solid("#FF00E5FF")), rect("B2", 56, 0, 4, 60, solid("#FF00E5FF"))]),
        text("Nombre", 30, 22, 700, 68, "Nombre y apellido", 54, "DIN Alternate", bold=True, fx=TEXT_SHADOW),
        text("Cargo", 30, 92, 700, 42, "Cargo o descripción", 28, "DIN Alternate", "#FF9BEFFF", upper=True, fx=TEXT_SHADOW)])],
    [a("slide", "Esquina A", .45, direction="topLeft", distance=50), a("slide", "Esquina B", .45, direction="bottomRight", distance=50),
     a("reveal", "Nombre", .45, .2, direction="left"), a("fade", "Cargo", .35, .4)],
    [a("fade", "Rótulo", .3, ease="out"), a("slide", "Esquina A", .3, direction="topLeft", distance=40, ease="out"), a("slide", "Esquina B", .3, direction="bottomRight", distance=40, ease="out")],
    desc="Esquinas técnicas que encuadran el nombre.")

tpl("Inferior · Neón", "Inferiores",
    [group("Rótulo", 120, 820, 760, 140, [
        rect("Marco", 0, 0, 740, 130, solid("#E6050510"), 14, "#FFFF2BD6", 3, fx=[shadow("#FFFF2BD6", 18, 0)]),
        text("Nombre", 32, 12, 680, 62, "Nombre y apellido", 50, bold=True, fx=[shadow("#CCFF2BD6", 14, 0)]),
        text("Cargo", 32, 76, 680, 40, "Cargo o descripción", 28, color="#FFFFB3F0")])],
    [a("zoomFade", "Marco", .45), a("fade", "Nombre", .3, .2), a("fade", "Cargo", .3, .3)],
    [a("fade", "Rótulo", .3, ease="out")], loop=[a("pulse", "Marco", speed=.4, min=.8)],
    desc="Marco con brillo de neón rosa.")

tpl("Inferior · Editorial", "Inferiores",
    [group("Rótulo", 0, 780, 1300, 260, [
        rect("Velo", 0, 0, 1300, 260, lin(["#B3000000", "#00000000"])),
        text("Nombre", 120, 50, 1100, 80, "Nombre y apellido", 62, "Didot", fx=TEXT_SHADOW),
        rect("Regla", 122, 136, 80, 2, solid("#FFFFFFFF")),
        text("Cargo", 120, 146, 1100, 40, "Cargo o descripción", 25, color="#FFD9D2C5", upper=True)])],
    [a("fade", "Velo", .6), a("slide", "Nombre", .6, .1, direction="bottom", distance=20, ease="inout"), a("expand", "Regla", .4, .4, direction="left"), a("fade", "Cargo", .4, .5)],
    [a("fade", "Rótulo", .4, ease="out")], desc="Tipografía de revista sobre un velo oscuro suave.")

tpl("Inferior · Deportivo", "Inferiores",
    [group("Rótulo", 100, 810, 760, 130, [
        group("Placa", 110, 0, 620, 78, [rect("Fondo nombre", 0, 0, 620, 78, solid("#FF0A0A0A"), fx=[skew(-10)]),
            text("Nombre", 34, 0, 560, 78, "Nombre y apellido", 50, "Avenir Next Condensed", bold=True, italic=True, upper=True)]),
        group("Sub", 110, 78, 470, 42, [rect("Fondo cargo", 0, 0, 470, 42, solid("#FFFFFFFF"), fx=[skew(-10)]),
            text("Cargo", 34, 0, 420, 42, "Posición · Equipo", 26, "Avenir Next Condensed", "#FF0A0A0A", bold=True, italic=True, upper=True)]),
        group("Número", 0, 0, 120, 120, [rect("Fondo número", 0, 0, 120, 120, solid("#FFE11D2A"), fx=[skew(-10)]),
            text("Dorsal", 0, 0, 120, 120, "10", 72, "Avenir Next Condensed", bold=True, italic=True, align="center")])])],
    [a("zoom", "Número", .4, ease="back"), a("expand", "Placa", .35, .15, direction="left"), a("expand", "Sub", .35, .25, direction="left")],
    [a("expand", "Sub", .25, ease="out", direction="left"), a("expand", "Placa", .25, .08, ease="out", direction="left"), a("zoom", "Número", .3, .15, ease="backOut")],
    desc="Dorsal y placas inclinadas para deporte.")

tpl("Inferior · Degradado", "Inferiores",
    [group("Rótulo", 0, 830, 1300, 130, [
        rect("Banda", 0, 0, 1300, 130, lin(["#F20E7C86", "#B30E7C86", "#000E7C86"])),
        text("Nombre", 120, 10, 1000, 66, "Nombre y apellido", 52, bold=True),
        text("Cargo", 120, 76, 1000, 42, "Cargo o descripción", 28, color="#FFCCFBF1")])],
    [a("reveal", "Banda", .6, direction="left", ease="inout"), a("slide", "Nombre", .45, .2, direction="left", distance=40), a("slide", "Cargo", .45, .3, direction="left", distance=40)],
    [a("fade", "Nombre", .2, ease="out"), a("fade", "Cargo", .2, ease="out"), a("reveal", "Banda", .4, .1, direction="left", ease="inout")],
    desc="Banda que se funde con la imagen hacia la derecha.")

tpl("Inferior · Centrado", "Inferiores",
    [group("Rótulo", 460, 846, 1000, 150, [
        text("Nombre", 0, 0, 1000, 72, "Nombre y apellido", 56, bold=True, align="center", fx=TEXT_SHADOW),
        rect("Línea", 350, 78, 300, 4, solid("#FFFFC83D")),
        text("Cargo", 0, 88, 1000, 46, "Cargo o descripción", 28, color="#FFFFF1C9", align="center", fx=TEXT_SHADOW)])],
    [a("reveal", "Línea", .45, direction="center"), a("slide", "Nombre", .45, .15, direction="bottom", distance=24), a("fade", "Cargo", .35, .35)],
    [a("fade", "Nombre", .25, ease="out"), a("fade", "Cargo", .25, ease="out"), a("reveal", "Línea", .3, .1, direction="center", ease="out")],
    desc="Centrado, para entrevistas o presentaciones.")

tpl("Inferior · Tarjeta", "Inferiores",
    [group("Rótulo", 120, 790, 660, 190, [
        group("Tarjeta", 0, 20, 640, 150, [rect("Carta", 0, 0, 640, 150, solid("#FFFFFFFF"), 18, fx=[shadow("#66000000", 16, 6)]),
            text("Nombre", 32, 28, 580, 56, "Nombre y apellido", 44, color="#FF0F172A", bold=True),
            text("Cargo", 32, 86, 580, 38, "Cargo o descripción", 26, color="#FF475569")]),
        group("Etiqueta", 28, 0, 170, 40, [rect("Fondo etiqueta", 0, 0, 170, 40, lin(["#FF22C55E", "#FF06B6D4"]), 20),
            text("Tema", 0, 0, 170, 40, "INVITADA", 20, bold=True, align="center")])])],
    [a("slide", "Tarjeta", .55, direction="bottom", distance=80, ease="back"), a("zoom", "Etiqueta", .4, .3, ease="back")],
    [a("zoom", "Etiqueta", .25, ease="backOut"), a("slide", "Tarjeta", .35, .1, direction="bottom", distance=80, ease="backOut")],
    desc="Tarjeta blanca con etiqueta de color; sube con rebote.")

tpl("Inferior · Dos invitados", "Inferiores",
    [group("Izquierda", 120, 850, 700, 130, [
        rect("Acento izquierdo", 0, 0, 6, 110, solid("#FFFF8A3D")),
        text("Nombre", 22, 0, 680, 62, "Primer invitado", 48, bold=True, fx=TEXT_SHADOW),
        text("Cargo", 22, 62, 680, 42, "Cargo o descripción", 26, color="#FFFFE0CC", fx=TEXT_SHADOW)]),
     group("Derecha", 1100, 850, 700, 130, [
        rect("Acento derecho", 694, 0, 6, 110, solid("#FFFF8A3D")),
        text("Nombre 2", 0, 0, 678, 62, "Segundo invitado", 48, bold=True, align="right", fx=TEXT_SHADOW),
        text("Cargo 2", 0, 62, 678, 42, "Cargo o descripción", 26, color="#FFFFE0CC", align="right", fx=TEXT_SHADOW)])],
    [a("slide", "Izquierda", .5, direction="left", distance=80), a("slide", "Derecha", .5, .1, direction="right", distance=80)],
    [a("slide", "Izquierda", .3, direction="left", distance=60, ease="out"), a("slide", "Derecha", .3, direction="right", distance=60, ease="out")],
    desc="Dos nombres a izquierda y derecha para debates.")

tpl("Inferior · Cita", "Inferiores",
    [group("Rótulo", 160, 760, 1600, 240, [
        rect("Fondo", 0, 0, 1600, 220, solid("#E6111318"), 10),
        text("Comillas", 30, 0, 120, 150, "“", 160, "Georgia", "#FFF97316", bold=True, valign="top"),
        text("Cita", 150, 24, 1400, 130, "«Escribe aquí la frase que quieres destacar»", 40, "Georgia", italic=True, wrap=True),
        text("Autor", 150, 160, 1400, 40, "— Nombre del autor", 26, color="#FFFDBA74")])],
    [a("expand", "Fondo", .45, direction="left"), a("zoom", "Comillas", .4, .2, ease="back"), a("fade", "Cita", .5, .35), a("slide", "Autor", .4, .55, direction="left", distance=30)],
    [a("fade", "Rótulo", .35, ease="out")], desc="Frase destacada con comillas grandes.")

tpl("Inferior · Redes sociales", "Inferiores",
    [group("Rótulo", 120, 860, 640, 96, [
        rect("Fondo", 0, 0, 640, 96, solid("#F20F0F14"), 48),
        group("Logo", 12, 12, 72, 72, [rect("Icono", 0, 0, 72, 72, diag(["#FFF58529", "#FFDD2A7B", "#FF8134AF"]), 18),
            text("Símbolo", 0, 0, 72, 72, "@", 40, bold=True, align="center")]),
        text("Usuario", 102, 10, 510, 46, "@tuusuario", 36, bold=True),
        text("Red", 102, 52, 510, 34, "Síguenos en redes", 25, color="#FFB3B3C2")])],
    [a("zoom", "Logo", .45, ease="back"), a("expand", "Fondo", .4, .1, direction="left"), a("fade", "Usuario", .3, .3), a("fade", "Red", .3, .4)],
    [a("fade", "Usuario", .15, ease="out"), a("fade", "Red", .15, ease="out"), a("expand", "Fondo", .3, .1, ease="out", direction="left"), a("zoom", "Logo", .3, .25, ease="backOut")],
    desc="Usuario de redes con icono de color.")

tpl("Inferior · Ubicación", "Inferiores",
    [group("Rótulo", 120, 850, 900, 120, [
        group("Pin", 0, 22, 70, 70, [ellipse("Onda", 0, 0, 70, 70, None, "#FFEF4444", 3),
            ellipse("Punto", 15, 15, 40, 40, solid("#FFEF4444")), ellipse("Centro", 27, 27, 16, 16, solid("#FFFFFFFF"))]),
        text("Lugar", 92, 8, 800, 62, "Barcelona, España", 48, bold=True, fx=TEXT_SHADOW),
        text("Fecha", 92, 70, 800, 40, "", 26, color="#FFFECACA", upper=True, data="date", fx=TEXT_SHADOW)])],
    [a("zoom", "Pin", .45, ease="back"), a("reveal", "Lugar", .45, .2, direction="left"), a("fade", "Fecha", .35, .35)],
    [a("fade", "Rótulo", .3, ease="out")], loop=[a("pulse", "Onda", speed=.9, min=.1)],
    desc="Lugar con marcador que late y la fecha de hoy automática.")

tpl("Inferior · Titular", "Inferiores",
    [group("Rótulo", 0, 776, 1920, 200, [
        group("Etiqueta", 120, 0, 230, 44, [rect("Fondo etiqueta", 0, 0, 230, 44, solid("#FFDC2626")),
            text("Tema", 0, 0, 230, 44, "ÚLTIMA HORA", 24, bold=True, align="center")]),
        rect("Fondo", 120, 44, 1680, 110, solid("#F2FFFFFF")),
        text("Titular", 150, 44, 1620, 110, "Titular principal de la noticia", 48, color="#FF111827", bold=True),
        group("Pie", 120, 154, 1680, 40, [rect("Fondo pie", 0, 0, 1680, 40, solid("#F21F2937")),
            text("Subtítulo", 30, 0, 1620, 40, "Ampliación de la noticia en una línea", 24, color="#FFE5E7EB")])])],
    [a("expand", "Fondo", .45, direction="left"), a("reveal", "Titular", .5, .25, direction="left"), a("zoom", "Etiqueta", .35, .15, ease="back"), a("reveal", "Pie", .35, .4, direction="top")],
    [a("fade", "Rótulo", .3, ease="out")], desc="Titular informativo con etiqueta y subtítulo.")

# ---------- TICKERS (siempre a ras del borde) ----------
tpl("Ticker · Noticias con reloj", "Tickers",
    [group("Barra", 0, 1016, 1920, 64, [
        rect("Fondo", 0, 0, 1920, 64, solid("#FA0B1220")),
        ticker("Noticias", 236, 0, 1470, 64, NEWS, 30, sepColor="#FFE11D48"),
        group("Etiqueta", 0, 0, 220, 64, [rect("Fondo etiqueta", 0, 0, 220, 64, solid("#FFE11D48")),
            text("Titular", 0, 0, 220, 64, "NOTICIAS", 28, bold=True, align="center")]),
        rect("Fondo hora", 1716, 0, 204, 64, solid("#FF111A2E")), rect("Separador", 1716, 0, 4, 64, solid("#FFE11D48")),
        text("Hora", 1720, 0, 200, 64, "", 34, "DIN Alternate", bold=True, align="center", data="clock")], dock="bottom", fullWidth=True)],
    [a("fly", "Barra", .4, direction="bottom"), a("expand", "Etiqueta", .3, .3, direction="left"), a("fade", "Hora", .3, .4)],
    [a("fly", "Barra", .35, ease="out", direction="bottom")], desc="Ticker inferior con etiqueta y hora en directo.")

tpl("Ticker · Superior con fecha y hora", "Tickers",
    [group("Barra", 0, 0, 1920, 56, [
        rect("Fondo", 0, 0, 1920, 56, lin(["#FA1E3A8A", "#FA0F172A"])),
        ticker("Noticias", 380, 0, 1340, 56, NEWS, 26, sep="◆", sepColor="#FF60A5FA"),
        rect("Fondo fecha", 0, 0, 360, 56, solid("#FF0F172A")), rect("Filete fecha", 356, 0, 4, 56, solid("#FF60A5FA")),
        text("Fecha", 20, 0, 330, 56, "", 22, bold=True, upper=True, data="date", format="EEEE d MMM"),
        rect("Fondo hora", 1740, 0, 180, 56, solid("#FF0F172A")), rect("Filete hora", 1740, 0, 4, 56, solid("#FF60A5FA")),
        text("Hora", 1744, 0, 176, 56, "", 30, "DIN Alternate", bold=True, align="center", data="clock")], dock="top", fullWidth=True)],
    [a("fly", "Barra", .4, direction="top")], [a("fly", "Barra", .35, ease="out", direction="top")],
    desc="Barra superior pegada al borde con fecha, noticias y hora.")

tpl("Ticker · Minimal", "Tickers",
    [group("Barra", 0, 1032, 1920, 48, [
        rect("Fondo", 0, 0, 1920, 48, solid("#E0000000")), rect("Filete", 0, 0, 1920, 2, solid("#66FFFFFF")),
        ticker("Noticias", 40, 2, 1840, 46, NEWS, 24, gap=40, sep="—", sepColor="#88FFFFFF")], dock="bottom", fullWidth=True)],
    [a("fly", "Barra", .35, direction="bottom")], [a("fly", "Barra", .3, ease="out", direction="bottom")],
    desc="Franja fina y discreta solo con el texto.")

tpl("Ticker · Deportes", "Tickers",
    [group("Barra", 0, 970, 1920, 110, [
        group("Cabecera", 0, 0, 560, 46, [rect("Fondo cabecera", 0, 0, 560, 46, solid("#FF16A34A")),
            ellipse("Directo", 20, 15, 16, 16, solid("#FFFFFFFF")),
            text("Titular", 48, 0, 500, 46, "EN VIVO · JORNADA 12", 24, "Avenir Next Condensed", bold=True)]),
        rect("Fondo", 0, 46, 1920, 64, solid("#FA050A06")), rect("Lateral", 0, 46, 14, 64, solid("#FF16A34A")),
        ticker("Resultados", 40, 46, 1860, 64, ["Local 2 – 1 Visitante", "Equipo A 0 – 0 Equipo B", "Descanso: Norte 1 – 3 Sur"], 30, "Avenir Next Condensed", bold=True, gap=40, sep="●", sepColor="#FF16A34A")],
        dock="bottom", fullWidth=True)],
    [a("fly", "Barra", .4, direction="bottom"), a("reveal", "Cabecera", .35, .3, direction="left")],
    [a("fly", "Barra", .35, ease="out", direction="bottom")], loop=[a("pulse", "Directo", speed=1, min=.2)],
    desc="Dos alturas: cabecera de directo y resultados en movimiento.")

tpl("Ticker · Mercados", "Tickers",
    [group("Barra", 0, 0, 1920, 44, [
        rect("Fondo", 0, 0, 1920, 44, solid("#FA101418")),
        ticker("Valores", 220, 0, 1520, 44, ["ÍNDICE A  11.245  ▲ 0,8 %", "ÍNDICE B  4.310  ▼ 0,3 %", "EUR/USD  1,09  ▲ 0,1 %"], 22, "Menlo", "#FFE5E7EB", gap=30, sep="|", sepColor="#FFEAB308"),
        rect("Fondo etiqueta", 0, 0, 200, 44, solid("#FFEAB308")),
        text("Titular", 0, 0, 200, 44, "MERCADOS", 20, color="#FF111111", bold=True, align="center"),
        rect("Fondo hora", 1760, 0, 160, 44, solid("#FF1F2937")),
        text("Hora", 1760, 0, 160, 44, "", 24, "DIN Alternate", "#FFEAB308", bold=True, align="center", data="clock")], dock="top", fullWidth=True)],
    [a("fly", "Barra", .35, direction="top")], [a("fly", "Barra", .3, ease="out", direction="top")],
    desc="Franja superior fina para datos y cotizaciones.")

tpl("Ticker · Cuenta atrás", "Tickers",
    [group("Barra", 0, 1008, 1920, 72, [
        rect("Fondo", 0, 0, 1920, 72, lin(["#FA4C1D95", "#FA1E1B4B"])),
        ticker("Noticias", 450, 0, 1450, 72, ["Muy pronto empezamos", "Ve preparando tus preguntas", "Gracias por acompañarnos"], 28, sep="✦", sepColor="#FFFDE047"),
        rect("Caja", 0, 0, 430, 72, solid("#FF1E1B4B")),
        text("Aviso", 22, 0, 240, 72, "EMPEZAMOS EN", 24, bold=True, color="#FFDDD6FE"),
        text("Cuenta", 262, 0, 150, 72, "", 38, "DIN Alternate", "#FFFDE047", bold=True, align="center", data="countdown", duration="05:00")],
        dock="bottom", fullWidth=True)],
    [a("fly", "Barra", .4, direction="bottom")], [a("fly", "Barra", .35, ease="out", direction="bottom")],
    desc="Cuenta atrás fija a la izquierda y mensajes en movimiento.")

# ---------- GRÁFICOS ----------
tpl("Gráfico · Cuenta atrás grande", "Gráficos",
    [group("Disco", 660, 240, 600, 600, [
        ellipse("Fondo", 0, 0, 600, 600, solid("#D90B0B12"), "#33FFFFFF", 4),
        ellipse("Aro", 24, 24, 552, 552, None, "#FF8B5CF6", 6),
        group("Órbita", 0, 0, 600, 600, [ellipse("Satélite", 286, 12, 28, 28, solid("#FFC4B5FD"))]),
        text("Aviso", 0, 160, 600, 50, "EMPEZAMOS EN", 34, bold=True, color="#FFC4B5FD", align="center"),
        text("Cuenta", 0, 220, 600, 160, "", 130, "DIN Alternate", bold=True, align="center", data="countdown", duration="05:00"),
        text("Pie", 0, 390, 600, 44, "Gracias por esperar", 28, color="#FFE9E5FF", align="center")])],
    [a("zoom", "Disco", .6, ease="back")], [a("zoomFade", "Disco", .4, ease="out")],
    loop=[a("spin", "Órbita", speed=.25)], desc="Cuenta atrás grande y centrada para la espera.")

tpl("Gráfico · Reloj de esquina", "Gráficos",
    [group("Reloj", 1520, 50, 340, 120, [
        rect("Fondo", 0, 0, 340, 120, solid("#D90B0F19"), 16),
        text("Hora", 0, 8, 340, 72, "", 60, "DIN Alternate", bold=True, align="center", data="clock"),
        text("Fecha", 0, 78, 340, 32, "", 22, color="#FF93C5FD", align="center", upper=True, data="date", format="EEE d MMM")])],
    [a("slide", "Reloj", .45, direction="top", distance=40, ease="back")], [a("fade", "Reloj", .3, ease="out")],
    desc="Hora y fecha en la esquina superior derecha.")

tpl("Gráfico · En directo", "Gráficos",
    [group("Mosca", 60, 50, 260, 56, [
        rect("Pastilla", 0, 0, 250, 56, solid("#FFE11D2A"), 28),
        ellipse("Punto", 22, 19, 18, 18, solid("#FFFFFFFF")),
        text("Tema", 52, 0, 190, 56, "EN DIRECTO", 26, bold=True)])],
    [a("zoom", "Mosca", .45, ease="back")], [a("zoom", "Mosca", .25, ease="backOut")],
    loop=[a("pulse", "Punto", speed=1, min=.15)], desc="Indicador de directo con punto que late.")

tpl("Gráfico · Cronómetro", "Gráficos",
    [group("Crono", 1500, 870, 320, 120, [
        rect("Fondo", 0, 0, 320, 120, solid("#E6101418"), 14, "#FF22D3EE", 2),
        text("Etiqueta", 0, 10, 320, 30, "TIEMPO", 20, bold=True, color="#FF67E8F9", align="center"),
        text("Tiempo", 0, 38, 320, 72, "", 58, "DIN Alternate", bold=True, align="center", data="stopwatch")])],
    [a("slide", "Crono", .45, direction="right", distance=60, ease="back")], [a("slide", "Crono", .3, direction="right", distance=60, ease="out")],
    desc="Cronómetro que cuenta desde que sale en Programa.")


# ---------- PREMIUM (sistema de diseño: rejilla de 8, jerarquía tipográfica, iconos propios) ----------
def icon(name, x, y, w, h, ic, color="#FFFFFFFF", weight=2, fx=None):
    d = {"type": "icon", "name": name, "x": x, "y": y, "w": w, "h": h, "icon": ic, "fill": solid(color), "weight": weight}
    if fx: d["effects"] = fx
    return d
def radial(c): return {"gradient": "radial", "stops": [[0, c], [1, c[:1] + "00" + c[3:]]]}
INK, SURF, TXT, SUB = "#FF0B0F1A", lin(["#F5161D30", "#F50B1020"], False), "#FFF5F7FB", "#FFA9B4C8"
CARD_SHADOW = [shadow("#8C000000", 30, 10)]
def card(name, w, h, r, border=("#FF8B5CF6", "#FF22D3EE"), surface=SURF):
    # Borde en degradado (rectángulo exterior) + superficie + línea de brillo superior.
    return [rect(name + " borde", 0, 0, w, h, lin(list(border)), r, fx=CARD_SHADOW),
            rect(name, 2, 2, w - 4, h - 4, surface, r - 2),
            rect(name + " brillo", r, 2, w - 2 * r, 1, solid("#30FFFFFF"))]
def kicker(name, x, y, w, t, color, size=17, align="left"):
    return text(name, x, y, w, 26, t, size, color=color, bold=True, tracking=180, upper=True, align=align)
def chip(name, x, y, w, ic, label, fill="#1FFFFFFF", stroke="#33FFFFFF", size=24, iconColor="#FFFFFFFF"):
    return group(name, x, y, w, 56, [rect(name + " fondo", 0, 0, w, 56, solid(fill), 28, stroke, 1.5),
        icon(name + " icono", 18, 14, 28, 28, ic, iconColor), text(name + " texto", 56, 0, w - 72, 56, label, size, bold=True)])

tpl("Premium · Aurora", "Premium",
    [group("Tarjeta", 112, 824, 820, 152, card("Fondo", 820, 152, 20) + [
        group("Icono", 26, 36, 80, 80, [rect("Fondo icono", 0, 0, 80, 80, diag(["#FF8B5CF6", "#FF22D3EE"]), 18), icon("Símbolo", 20, 20, 40, 40, "mic", weight=2.2)]),
        kicker("Etiqueta", 132, 28, 660, "Invitada especial", "#FF8BE9FD"),
        text("Nombre", 132, 52, 660, 56, "Nombre y apellido", 44, color=TXT, bold=True),
        text("Cargo", 132, 106, 660, 32, "Cargo o descripción", 25, color=SUB)])],
    [a("slide", "Tarjeta", .6, direction="bottom", distance=40, ease="back"), a("zoom", "Icono", .45, .2, ease="back"),
     a("slide", "Etiqueta", .4, .3, direction="left", distance=20), a("slide", "Nombre", .4, .36, direction="left", distance=20), a("slide", "Cargo", .4, .42, direction="left", distance=20)],
    [a("slide", "Tarjeta", .35, direction="bottom", distance=30, ease="out")],
    desc="Tarjeta oscura con borde en degradado, icono y etiqueta espaciada.")

tpl("Premium · Estudio", "Premium",
    [group("Tarjeta", 112, 816, 900, 170, [
        rect("Fondo", 0, 16, 860, 150, solid("#FFFFFFFF"), 16, fx=[shadow("#66000000", 28, 8)]),
        rect("Acento", 28, 48, 5, 86, lin(["#FF6366F1", "#FFEC4899"], False), 3),
        kicker("Etiqueta", 52, 42, 600, "En el estudio", "#FF6366F1", 16),
        text("Nombre", 52, 66, 760, 54, "Nombre y apellido", 42, color="#FF0F172A", bold=True),
        text("Cargo", 52, 118, 760, 32, "Cargo o descripción", 25, color="#FF64748B"),
        group("Sello", 690, 0, 156, 36, [rect("Fondo sello", 0, 0, 156, 36, solid("#FF0F172A"), 18),
            icon("Punto", 12, 10, 16, 16, "live", "#FFEF4444"), text("Directo", 34, 0, 112, 36, "En directo", 15, bold=True, tracking=120, upper=True)])])],
    [a("slide", "Tarjeta", .55, direction="left", distance=60, ease="back"), a("zoom", "Sello", .4, .35, ease="back"), a("expand", "Acento", .4, .3, direction="top")],
    [a("zoom", "Sello", .2, ease="backOut"), a("slide", "Tarjeta", .35, .1, direction="left", distance=60, ease="out")],
    loop=[a("pulse", "Punto", speed=1, min=.25)], desc="Tarjeta blanca limpia con sello de directo.")

tpl("Premium · Episodio", "Premium",
    [group("Rótulo", 120, 812, 1100, 170, [
        kicker("Etiqueta", 0, 0, 900, "Episodio 12 · Temporada 3", "#FFFFC857", 17),
        text("Nombre", 0, 28, 1100, 72, "Título del programa", 60, bold=True, fx=TEXT_SHADOW),
        rect("Pista", 0, 108, 640, 3, solid("#40FFFFFF"), 2),
        rect("Progreso", 0, 108, 640, 3, lin(["#FFFFC857", "#FFFF6B6B"]), 2),
        text("Cargo", 0, 120, 1000, 40, "Subtítulo o tema de hoy", 28, color="#FFE7ECF3", fx=TEXT_SHADOW)])],
    [a("slide", "Etiqueta", .4, direction="left", distance=24), a("slide", "Nombre", .5, .1, direction="bottom", distance=24),
     a("fade", "Pista", .3, .3), a("reveal", "Progreso", 1.4, .35, direction="left", ease="inout"), a("fade", "Cargo", .4, .45)],
    [a("fade", "Rótulo", .35, ease="out")], desc="Título de programa con barra de progreso que se llena.")

tpl("Premium · Directo con hora", "Premium",
    [group("Tarjeta", 112, 836, 760, 132, [
        rect("Fondo", 0, 0, 760, 132, lin(["#EB121826", "#EB0A0E18"], False), 18, "#2EFFFFFF", 1.5, fx=CARD_SHADOW),
        group("Chip", 24, 22, 156, 36, [rect("Fondo chip", 0, 0, 156, 36, solid("#FFE11D48"), 10),
            icon("Punto", 12, 10, 16, 16, "live"), text("Directo", 34, 0, 116, 36, "En directo", 15, bold=True, tracking=140, upper=True)]),
        icon("Reloj", 196, 28, 24, 24, "clock", "#FFCBD5E1"),
        text("Hora", 228, 22, 200, 36, "", 22, "DIN Alternate", "#FFCBD5E1", bold=True, data="clock", format="HH:mm"),
        text("Nombre", 24, 68, 712, 48, "Nombre y apellido · Cargo", 36, color=TXT, bold=True)])],
    [a("slide", "Tarjeta", .5, direction="bottom", distance=30, ease="back"), a("zoom", "Chip", .35, .2, ease="back"), a("fade", "Hora", .3, .35), a("fade", "Reloj", .3, .35)],
    [a("slide", "Tarjeta", .3, direction="bottom", distance=30, ease="out")], loop=[a("pulse", "Punto", speed=1, min=.25)],
    desc="Rótulo compacto con sello de directo y hora.")

tpl("Premium · A continuación", "Premium",
    [group("Tarjeta", 1328, 748, 480, 232, card("Fondo", 480, 232, 22, ("#FFFFB347", "#FFFF5E62")) + [
        kicker("Etiqueta", 32, 30, 400, "A continuación", "#FFFFB347"),
        text("Título", 32, 60, 416, 104, "Título del siguiente bloque", 36, color=TXT, bold=True, wrap=True, valign="top", lineHeight=1.0),
        icon("Reloj", 32, 178, 26, 26, "clock", SUB), text("Hora", 68, 172, 360, 38, "21:30", 26, color=SUB, bold=True)])],
    [a("slide", "Tarjeta", .55, direction="right", distance=80, ease="back"), a("fade", "Título", .35, .25)],
    [a("slide", "Tarjeta", .35, direction="right", distance=80, ease="out")], desc="Tarjeta de lo que viene después, con hora.")

tpl("Premium · Notificación", "Premium",
    [group("Aviso", 1392, 56, 470, 116, card("Fondo", 470, 116, 24, ("#FFFF5E9A", "#FFFFB347")) + [
        group("Icono", 22, 22, 72, 72, [rect("Fondo icono", 0, 0, 72, 72, diag(["#FFFF5E9A", "#FFFFB347"]), 20), icon("Campana", 18, 18, 36, 36, "bell", weight=2.2)]),
        kicker("Etiqueta", 114, 20, 330, "Nuevo mensaje", "#FFFDA4AF", 15),
        text("Mensaje", 114, 42, 330, 40, "¡Saludos desde Madrid!", 28, color=TXT, bold=True),
        text("Autor", 114, 80, 330, 26, "@usuario", 20, color=SUB)])],
    [a("slide", "Aviso", .55, direction="right", distance=140, ease="back"), a("zoom", "Icono", .4, .2, ease="back")],
    [a("slide", "Aviso", .35, direction="right", distance=140, ease="backOut")], desc="Aviso flotante arriba a la derecha.")

tpl("Premium · Pregunta del público", "Premium",
    [group("Tarjeta", 360, 712, 1200, 270, card("Fondo", 1200, 270, 26, ("#FF22D3EE", "#FF34D399")) + [
        group("Icono", 36, 36, 64, 64, [rect("Fondo icono", 0, 0, 64, 64, diag(["#FF22D3EE", "#FF34D399"]), 16), icon("Bocadillo", 16, 16, 32, 32, "chat", weight=2.2)]),
        kicker("Etiqueta", 120, 40, 800, "Pregunta del público", "#FF67E8F9"),
        text("Autor", 120, 66, 800, 32, "@usuario", 24, color=SUB),
        text("Pregunta", 36, 118, 1128, 120, "¿Cuál ha sido el mayor reto del proyecto y cómo lo habéis resuelto?", 40, color=TXT, bold=True, wrap=True, valign="top", lineHeight=1.05)])],
    [a("slide", "Tarjeta", .6, direction="bottom", distance=60, ease="back"), a("zoom", "Icono", .4, .25, ease="back"), a("fade", "Pregunta", .45, .35)],
    [a("slide", "Tarjeta", .35, direction="bottom", distance=60, ease="out")], desc="Pregunta destacada de la audiencia.")

tpl("Premium · Marcador", "Premium",
    [group("Marcador", 48, 40, 580, 76, [
        rect("Fondo", 0, 0, 580, 76, solid("#F50B0F1A"), 14, "#26FFFFFF", 1.5, fx=CARD_SHADOW),
        rect("Color local", 14, 16, 6, 44, solid("#FFEF4444"), 3), text("Local", 30, 0, 110, 76, "LOC", 30, bold=True, tracking=60),
        rect("Caja local", 146, 12, 72, 52, solid("#FF1E293B"), 10), text("Goles local", 146, 12, 72, 52, "2", 36, "DIN Alternate", bold=True, align="center"),
        rect("Caja visitante", 226, 12, 72, 52, solid("#FF1E293B"), 10), text("Goles visitante", 226, 12, 72, 52, "1", 36, "DIN Alternate", bold=True, align="center"),
        text("Visitante", 306, 0, 110, 76, "VIS", 30, bold=True, tracking=60, align="right"), rect("Color visitante", 424, 16, 6, 44, solid("#FF3B82F6"), 3),
        rect("Separador", 444, 14, 1.5, 48, solid("#26FFFFFF")),
        text("Tiempo", 450, 0, 120, 76, "", 30, "DIN Alternate", "#FF34D399", bold=True, align="center", data="stopwatch")])],
    [a("slide", "Marcador", .5, direction="top", distance=40, ease="back")], [a("slide", "Marcador", .3, direction="top", distance=40, ease="out")],
    desc="Marcador compacto con cronómetro.")

def scene(file, palette, blobs, kick, title, extra, chips, desc, out_dur=.5):
    layers = [rect("Fondo", 0, 0, 1920, 1080, diag(palette)),
              group("Ambiente", 0, 0, 1920, 1080, [ellipse("Nebulosa A", -260, -360, 1200, 1200, radial(blobs[0])),
                                                   ellipse("Nebulosa B", 1000, 420, 1200, 1200, radial(blobs[1]))]),
              group("Contenido", 0, 0, 1920, 1080, [kicker("Etiqueta", 0, 300, 1920, kick, blobs[2], 26, "center"),
                  text("Título", 0, 336, 1920, 160, title, 118, color=TXT, bold=True, align="center")] + extra +
                  [group("Redes", 0, 880, 1920, 56, chips)])]
    inn = [a("fade", "Fondo", .6), a("fade", "Ambiente", 1.2), a("slide", "Etiqueta", .5, .3, direction="bottom", distance=20),
           a("slide", "Título", .6, .4, direction="bottom", distance=30), a("slide", "Redes", .5, .8, direction="bottom", distance=30)]
    for k, e in enumerate(extra): inn.append(a("fade", e["name"], .5, .6 + k * .1))
    tpl(file, "Premium", layers, inn, [a("fade", "Contenido", .3, ease="out"), a("fade", "Fondo", out_dur, .2, ease="out"), a("fade", "Ambiente", out_dur, .2, ease="out")],
        loop=[a("spin", "Ambiente", speed=.012)], desc=desc)

CHIPS = [chip("Canal", 470, 0, 300, "at", "@tucanal"), chip("Web", 810, 0, 300, "globe", "tuweb.com"), chip("Preguntas", 1150, 0, 300, "chat", "Pregunta en el chat")]
scene("Premium · Empezamos pronto", ["#FF0B1020", "#FF1A1036", "#FF0B2030"], ["#738B5CF6", "#6622D3EE", "#FF8BE9FD"], "En breve", "Empezamos pronto",
      [text("Cuenta", 0, 520, 1920, 130, "", 104, "DIN Alternate", bold=True, align="center", data="countdown", duration="05:00"),
       text("Pie", 0, 680, 1920, 44, "Nombre del programa · Tema de hoy", 30, color=SUB, align="center")], CHIPS,
      "Pantalla completa de espera con cuenta atrás y redes.")
scene("Premium · Volvemos enseguida", ["#FF1A0F0A", "#FF2A1214", "#FF140A1E"], ["#73FF7A45", "#66FF4D8D", "#FFFFB38A"], "Pausa", "Volvemos enseguida",
      [group("Caja cuenta", 810, 540, 300, 72, [rect("Fondo cuenta", 0, 0, 300, 72, solid("#26FFFFFF"), 36, "#40FFFFFF", 1.5),
            icon("Reloj", 28, 20, 32, 32, "clock", "#FFFFB38A"), text("Cuenta", 70, 0, 200, 72, "", 40, "DIN Alternate", bold=True, align="center", data="countdown", duration="05:00")])],
      [chip("Canal", 640, 0, 300, "at", "@tucanal"), chip("Web", 980, 0, 300, "globe", "tuweb.com")], "Pantalla de pausa con contador.")
scene("Premium · Gracias por vernos", ["#FF071A16", "#FF0B2420", "#FF0A1426"], ["#7334D399", "#6622D3EE", "#FF6EE7B7"], "Hasta la próxima", "Gracias por vernos",
      [group("Corazón", 920, 540, 80, 80, [icon("Icono corazón", 0, 0, 80, 80, "heart", "#FFFF5E9A", fx=[shadow("#CCFF5E9A", 24, 0)])]),
       text("Pie", 0, 650, 1920, 44, "Suscríbete para no perderte el próximo directo", 30, color=SUB, align="center")], CHIPS,
      "Cierre de emisión con mensaje y redes.")

tpl("Ticker · Premium", "Tickers",
    [group("Barra", 0, 1008, 1920, 72, [
        rect("Fondo", 0, 0, 1920, 72, lin(["#FA161D30", "#FA0A0E18"], False)),
        rect("Filete", 0, 0, 1920, 2, lin(["#FF8B5CF6", "#FF22D3EE", "#FF34D399"])),
        ticker("Noticias", 212, 2, 1500, 70, NEWS, 28, sep="◆", sepColor="#FF8BE9FD", gap=36),
        rect("Tapa", 0, 2, 200, 70, solid("#FF111827")),
        group("Chip", 20, 18, 164, 38, [rect("Fondo chip", 0, 0, 164, 38, solid("#FFE11D48"), 10),
            icon("Punto", 12, 11, 16, 16, "live"), text("Directo", 34, 0, 124, 38, "En directo", 15, bold=True, tracking=140, upper=True)]),
        rect("Tapa hora", 1720, 2, 200, 70, solid("#FF111827")), rect("Separador", 1720, 16, 1.5, 42, solid("#33FFFFFF")),
        icon("Reloj", 1748, 24, 26, 26, "clock", "#FF8BE9FD"),
        text("Hora", 1782, 2, 120, 70, "", 30, "DIN Alternate", bold=True, data="clock")], dock="bottom", fullWidth=True)],
    [a("fly", "Barra", .45, direction="bottom"), a("zoom", "Chip", .35, .35, ease="back")], [a("fly", "Barra", .35, ease="out", direction="bottom")],
    loop=[a("pulse", "Punto", speed=1, min=.25)], desc="Ticker inferior premium: directo, noticias y hora.")

tpl("Ticker · Premium superior", "Tickers",
    [group("Barra", 0, 0, 1920, 56, [
        rect("Fondo", 0, 0, 1920, 56, lin(["#FA0A0E18", "#FA161D30"], False)),
        rect("Filete", 0, 54, 1920, 2, lin(["#FFFFB347", "#FFFF5E62"])),
        ticker("Noticias", 420, 0, 1300, 54, NEWS, 24, sep="•", sepColor="#FFFFB347", gap=30),
        rect("Tapa", 0, 0, 400, 54, solid("#FF0A0E18")), icon("Calendario", 24, 15, 24, 24, "calendar", "#FFFFB347"),
        text("Fecha", 60, 0, 330, 54, "", 20, color=TXT, bold=True, upper=True, tracking=80, data="date", format="EEEE d 'de' MMMM"),
        rect("Tapa hora", 1740, 0, 180, 54, solid("#FF0A0E18")), icon("Reloj", 1760, 15, 24, 24, "clock", "#FFFFB347"),
        text("Hora", 1794, 0, 110, 54, "", 26, "DIN Alternate", bold=True, data="clock")], dock="top", fullWidth=True)],
    [a("fly", "Barra", .4, direction="top")], [a("fly", "Barra", .35, ease="out", direction="top")],
    desc="Barra superior premium con fecha, noticias y hora.")

tpl("Premium · Redes", "Premium",
    [group("Fila", 112, 900, 1100, 56, [
        group("Uno", 0, 0, 300, 56, [rect("Fondo uno", 0, 0, 300, 56, solid("#E6111827"), 28, "#33FFFFFF", 1.5, fx=CARD_SHADOW), icon("Icono uno", 18, 14, 28, 28, "at", "#FF8BE9FD"), text("Usuario", 56, 0, 230, 56, "@tucanal", 24, bold=True)]),
        group("Dos", 316, 0, 300, 56, [rect("Fondo dos", 0, 0, 300, 56, solid("#E6111827"), 28, "#33FFFFFF", 1.5, fx=CARD_SHADOW), icon("Icono dos", 18, 14, 28, 28, "globe", "#FF34D399"), text("Web", 56, 0, 230, 56, "tuweb.com", 24, bold=True)]),
        group("Tres", 632, 0, 300, 56, [rect("Fondo tres", 0, 0, 300, 56, solid("#E6111827"), 28, "#33FFFFFF", 1.5, fx=CARD_SHADOW), icon("Icono tres", 18, 14, 28, 28, "heart", "#FFFF5E9A"), text("Apoyo", 56, 0, 230, 56, "Dale a me gusta", 24, bold=True)])])],
    [a("zoom", "Uno", .4, ease="back"), a("zoom", "Dos", .4, .1, ease="back"), a("zoom", "Tres", .4, .2, ease="back")],
    [a("zoom", "Tres", .25, ease="backOut"), a("zoom", "Dos", .25, .06, ease="backOut"), a("zoom", "Uno", .25, .12, ease="backOut")],
    desc="Tres píldoras con iconos para redes y web.")

for name, d in T.items():
    with open(os.path.join(OUT, name + ".bctitle"), "w", encoding="utf-8") as f:
        json.dump(d, f, ensure_ascii=False, indent=1)
print(len(T), "plantillas generadas en", os.path.normpath(OUT))

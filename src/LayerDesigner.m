#import "LayerDesigner.h"
#import "Engine.h"

// Todo se calcula en el lienzo lógico 1920 × 1080 con el eje Y hacia abajo.
// Una capa es una caja (x, y, ancho, alto) que gira alrededor de su esquina superior izquierda.
static const double kCW=1920, kCH=1080;

typedef struct { double x, y, w, h, rot; } BCBox;
static NSPoint rotp(NSPoint p, double deg) { double t=deg*M_PI/180; return NSMakePoint(p.x*cos(t)-p.y*sin(t), p.x*sin(t)+p.y*cos(t)); }
static NSPoint addp(NSPoint a, NSPoint b) { return NSMakePoint(a.x+b.x, a.y+b.y); }
static NSPoint subp(NSPoint a, NSPoint b) { return NSMakePoint(a.x-b.x, a.y-b.y); }
static BCBox boxOf(NSDictionary *s) {
    return (BCBox){[s[@"x"] doubleValue],[s[@"y"] doubleValue],[s[@"width"] doubleValue],[s[@"height"] doubleValue],[s[@"rotation"] doubleValue]};
}
static NSPoint corner(BCBox b, double u, double v) { return addp(NSMakePoint(b.x,b.y), rotp(NSMakePoint(u,v), b.rot)); }
static NSPoint toLocal(BCBox b, NSPoint p) { return rotp(subp(p, NSMakePoint(b.x,b.y)), -b.rot); }
static NSMutableDictionary *withBox(NSDictionary *s, BCBox b) {
    NSMutableDictionary *m=[s mutableCopy];
    m[@"x"]=@(round(b.x*10)/10); m[@"y"]=@(round(b.y*10)/10); m[@"width"]=@(MAX(1,round(b.w*10)/10)); m[@"height"]=@(MAX(1,round(b.h*10)/10));
    double r=fmod(b.rot,360); if(r>180) r-=360; if(r<=-180) r+=360; m[@"rotation"]=@(round(r*100)/100);
    return m;
}

typedef NS_ENUM(NSInteger, BCDrag) { BCDragNone, BCDragMove, BCDragRotate, BCDragScale, BCDragCrop, BCDragPan };

@implementation BCLayerDesigner {
    BCDrag _drag;
    NSInteger _handle;          // esquina (0 sup-izq, 1 sup-der, 2 inf-der, 3 inf-izq) o lados (bits: 1 izq, 2 sup, 4 der, 8 inf)
    NSPoint _start;             // punto inicial en el lienzo
    NSDictionary *_orig;        // ajustes al empezar (caja ajustada a la imagen)
    NSSize _size;               // tamaño de la fuente
    NSMutableArray<NSValue *> *_guides; // líneas de alineación (x en .x o y en .y; la otra -1)
    BOOL _selectPending;        // se eligió otra capa: se avisa al soltar para no rehacer la vista a mitad del arrastre
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (double)scale { return self.bounds.size.width/kCW; }
- (NSPoint)canvasPoint:(NSEvent *)e { NSPoint p=[self convertPoint:e.locationInWindow fromView:nil]; double s=self.scale; return NSMakePoint(p.x/s, p.y/s); }
- (NSPoint)viewPoint:(NSPoint)c { double s=self.scale; return NSMakePoint(c.x*s, c.y*s); }

+ (NSDictionary *)tightLayout:(NSDictionary *)s size:(NSSize)size {
    if(size.width<=0 || size.height<=0) return s;
    NSRect c=BCLayerContentRect(s, size.width, size.height); BCBox b=boxOf(s);
    if(fabs(NSMinX(c))<0.05 && fabs(NSMinY(c))<0.05) return s;
    NSPoint p=corner(b, NSMinX(c), NSMinY(c));
    return withBox(s, (BCBox){p.x, p.y, NSWidth(c), NSHeight(c), b.rot});
}
+ (NSDictionary *)uncrop:(NSDictionary *)s size:(NSSize)size {
    // Quita el recorte manteniendo la escala y el sitio de la parte que ya se veía.
    if(size.width<=0 || size.height<=0) return s;
    s=[self tightLayout:s size:size]; BCBox b=boxOf(s);
    double L=[s[@"left"] doubleValue], T=[s[@"top"] doubleValue];
    double k=b.w/MAX(1,size.width-L-[s[@"right"] doubleValue]);
    NSPoint o=corner(b,-L*k,-T*k); b.x=o.x; b.y=o.y; b.w=size.width*k; b.h=size.height*k;
    NSMutableDictionary *m=withBox(s,b); m[@"left"]=m[@"top"]=m[@"right"]=m[@"bottom"]=@0; return m;
}
+ (NSDictionary *)rotate:(NSDictionary *)s by:(double)deg size:(NSSize)size {
    s=[self tightLayout:s size:size]; BCBox b=boxOf(s);
    NSPoint c=corner(b, b.w/2, b.h/2); b.rot+=deg;
    NSPoint p=subp(c, rotp(NSMakePoint(b.w/2, b.h/2), b.rot)); b.x=p.x; b.y=p.y;
    return withBox(s, b);
}

- (NSDictionary *)entry:(NSInteger)slot { for(NSDictionary *l in _layers) if([l[@"slot"] integerValue]==slot) return l; return nil; }
- (NSSize)sizeOf:(NSDictionary *)entry { return [entry[@"size"] sizeValue]; }
// Caja visible de una capa (ajustada a la imagen) para dibujar y tocar.
- (BCBox)visibleBox:(NSDictionary *)entry { return boxOf([BCLayerDesigner tightLayout:entry[@"settings"] size:[self sizeOf:entry]]); }

#pragma mark Dibujo

- (void)strokeBox:(BCBox)b color:(NSColor *)color width:(CGFloat)w dash:(BOOL)dash {
    NSBezierPath *p=[NSBezierPath bezierPath];
    [p moveToPoint:[self viewPoint:corner(b,0,0)]]; [p lineToPoint:[self viewPoint:corner(b,b.w,0)]];
    [p lineToPoint:[self viewPoint:corner(b,b.w,b.h)]]; [p lineToPoint:[self viewPoint:corner(b,0,b.h)]]; [p closePath];
    if(dash){ CGFloat d[2]={4,3}; [p setLineDash:d count:2 phase:0]; }
    p.lineWidth=w; [color setStroke]; [p stroke];
}
- (NSArray<NSValue *> *)handlePoints:(BCBox)b {
    if(_tool==BCLayerToolMove) return @[@(corner(b,0,0)),@(corner(b,b.w,0)),@(corner(b,b.w,b.h)),@(corner(b,0,b.h))];
    return @[@(corner(b,0,0)),@(corner(b,b.w,0)),@(corner(b,b.w,b.h)),@(corner(b,0,b.h)),
             @(corner(b,0,b.h/2)),@(corner(b,b.w/2,0)),@(corner(b,b.w,b.h/2)),@(corner(b,b.w/2,b.h))];
}
- (NSPoint)rotateKnob:(BCBox)b { return corner(b, b.w/2, -26/self.scale); }
- (void)drawRect:(NSRect)dirty {
    NSColor *accent=_accent ?: [NSColor colorWithSRGBRed:0.965 green:0.941 blue:0 alpha:1];
    // Guías de tercios y centro, muy tenues.
    [[NSColor colorWithWhite:1 alpha:.10] setStroke];
    for(int i=1;i<4;i++){ NSBezierPath *l=[NSBezierPath bezierPath]; l.lineWidth=1;
        [l moveToPoint:[self viewPoint:NSMakePoint(kCW*i/4,0)]]; [l lineToPoint:[self viewPoint:NSMakePoint(kCW*i/4,kCH)]];
        [l moveToPoint:[self viewPoint:NSMakePoint(0,kCH*i/4)]]; [l lineToPoint:[self viewPoint:NSMakePoint(kCW,kCH*i/4)]]; [l stroke]; }
    for(NSDictionary *l in _layers) if([l[@"slot"] integerValue]!=_selectedSlot)
        [self strokeBox:[self visibleBox:l] color:[NSColor colorWithWhite:1 alpha:.45] width:1 dash:YES];
    NSDictionary *sel=[self entry:_selectedSlot]; if(!sel) return;
    BCBox b=[self visibleBox:sel];
    if(_tool==BCLayerToolCrop && [self sizeOf:sel].width>0) {
        // Imagen completa sin recorte, para ver qué se está quitando.
        NSDictionary *s=sel[@"settings"]; NSSize z=[self sizeOf:sel];
        double k=b.w/MAX(1,z.width-[s[@"left"] doubleValue]-[s[@"right"] doubleValue]);
        BCBox full={0,0,z.width*k,z.height*k,b.rot}; NSPoint o=corner(b,-[s[@"left"] doubleValue]*k,-[s[@"top"] doubleValue]*k); full.x=o.x; full.y=o.y;
        [self strokeBox:full color:[accent colorWithAlphaComponent:.55] width:1 dash:YES];
    }
    [self strokeBox:b color:accent width:2 dash:NO];
    for(NSValue *v in [self handlePoints:b]) {
        NSPoint p=[self viewPoint:v.pointValue]; NSRect r=NSMakeRect(p.x-4.5,p.y-4.5,9,9);
        NSBezierPath *h=_tool==BCLayerToolMove?[NSBezierPath bezierPathWithRect:r]:[NSBezierPath bezierPathWithRoundedRect:r xRadius:1 yRadius:1];
        [NSColor.blackColor setFill]; [h fill]; h.lineWidth=1.5; [accent setStroke]; [h stroke];
    }
    if(_tool==BCLayerToolMove) {
        NSPoint top=[self viewPoint:corner(b,b.w/2,0)], knob=[self viewPoint:[self rotateKnob:b]];
        NSBezierPath *l=[NSBezierPath bezierPath]; [l moveToPoint:top]; [l lineToPoint:knob]; l.lineWidth=1.5; [accent setStroke]; [l stroke];
        NSBezierPath *c=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(knob.x-5.5,knob.y-5.5,11,11)]; [NSColor.blackColor setFill]; [c fill]; [c stroke];
    }
    [[NSColor colorWithSRGBRed:.2 green:.95 blue:.45 alpha:.95] setStroke];
    for(NSValue *g in _guides) { NSPoint q=g.pointValue; NSBezierPath *l=[NSBezierPath bezierPath]; l.lineWidth=1;
        if(q.x>=0){ [l moveToPoint:[self viewPoint:NSMakePoint(q.x,0)]]; [l lineToPoint:[self viewPoint:NSMakePoint(q.x,kCH)]]; }
        else { [l moveToPoint:[self viewPoint:NSMakePoint(0,q.y)]]; [l lineToPoint:[self viewPoint:NSMakePoint(kCW,q.y)]]; }
        [l stroke]; }
}

#pragma mark Ratón

static BOOL inside(BCBox b, NSPoint p) { NSPoint l=toLocal(b,p); return l.x>=0 && l.y>=0 && l.x<=b.w && l.y<=b.h; }

- (void)mouseDown:(NSEvent *)e {
    NSPoint p=[self canvasPoint:e]; double tol=8/self.scale; _drag=BCDragNone; _guides=nil;
    NSDictionary *sel=[self entry:_selectedSlot];
    if(sel) {
        BCBox b=[self visibleBox:sel];
        if(_tool==BCLayerToolMove && hypot(p.x-[self rotateKnob:b].x, p.y-[self rotateKnob:b].y)<=tol) _drag=BCDragRotate;
        NSArray *hs=[self handlePoints:b];
        for(NSUInteger i=0;i<hs.count && _drag==BCDragNone;i++) {
            NSPoint h=[hs[i] pointValue]; if(hypot(p.x-h.x,p.y-h.y)>tol) continue;
            if(_tool==BCLayerToolMove){ _drag=BCDragScale; _handle=i; }
            else { static const NSInteger edges[8]={1|2,2|4,4|8,8|1,1,2,4,8}; _drag=BCDragCrop; _handle=edges[i]; }
        }
        if(_drag==BCDragNone && inside(b,p)) _drag=(_tool==BCLayerToolCrop && (e.modifierFlags&NSEventModifierFlagOption))?BCDragPan:BCDragMove;
        if(_drag==BCDragNone && _tool==BCLayerToolCrop) {
            // En recorte, tocar un lado cercano también vale aunque no sea el tirador.
            NSPoint l=toLocal(b,p); NSInteger m=0;
            if(l.y>=-tol && l.y<=b.h+tol){ if(fabs(l.x)<=tol) m|=1; if(fabs(l.x-b.w)<=tol) m|=4; }
            if(l.x>=-tol && l.x<=b.w+tol){ if(fabs(l.y)<=tol) m|=2; if(fabs(l.y-b.h)<=tol) m|=8; }
            if(m){ _drag=BCDragCrop; _handle=m; }
        }
    }
    if(_drag==BCDragNone) {
        // Seleccionar otra capa: la de número más alto queda encima.
        for(NSDictionary *l in [_layers reverseObjectEnumerator]) if(inside([self visibleBox:l],p)) {
            NSInteger slot=[l[@"slot"] integerValue];
            if(slot!=_selectedSlot){ _selectedSlot=slot; _selectPending=YES; self.needsDisplay=YES; }
            sel=l; _drag=BCDragMove; break;
        }
    }
    if(_drag==BCDragNone || !sel) return;
    if(_drag==BCDragCrop || _drag==BCDragPan) { if([self sizeOf:sel].width<=0){ _drag=BCDragNone; NSBeep(); return; } }
    _start=p; _size=[self sizeOf:sel]; _orig=[BCLayerDesigner tightLayout:sel[@"settings"] size:_size];
}

- (NSDictionary *)snapMove:(BCBox)b free:(BOOL)free {
    _guides=[NSMutableArray array]; if(free) return nil;
    double tol=7/self.scale, minX=1e9,maxX=-1e9,minY=1e9,maxY=-1e9;
    for(NSValue *v in @[@(corner(b,0,0)),@(corner(b,b.w,0)),@(corner(b,b.w,b.h)),@(corner(b,0,b.h))]) {
        NSPoint q=v.pointValue; minX=MIN(minX,q.x); maxX=MAX(maxX,q.x); minY=MIN(minY,q.y); maxY=MAX(maxY,q.y); }
    NSMutableArray *tx=[@[@0,@(kCW/2),@(kCW),@(kCW*.05),@(kCW*.95)] mutableCopy], *ty=[@[@0,@(kCH/2),@(kCH),@(kCH*.05),@(kCH*.95)] mutableCopy];
    for(NSDictionary *l in _layers) if([l[@"slot"] integerValue]!=_selectedSlot) {
        BCBox o=[self visibleBox:l]; double a=1e9,bx=-1e9,c=1e9,d=-1e9;
        for(NSValue *v in @[@(corner(o,0,0)),@(corner(o,o.w,0)),@(corner(o,o.w,o.h)),@(corner(o,0,o.h))]){NSPoint q=v.pointValue;a=MIN(a,q.x);bx=MAX(bx,q.x);c=MIN(c,q.y);d=MAX(d,q.y);}
        [tx addObjectsFromArray:@[@(a),@(bx),@((a+bx)/2)]]; [ty addObjectsFromArray:@[@(c),@(d),@((c+d)/2)]];
    }
    double best=tol+1, dx=0, gx=-1; for(NSNumber *t in tx) for(NSNumber *m in @[@(minX),@(maxX),@((minX+maxX)/2)]) {
        double dd=t.doubleValue-m.doubleValue; if(fabs(dd)<best){best=fabs(dd);dx=dd;gx=t.doubleValue;} }
    double bestY=tol+1, dy=0, gy=-1; for(NSNumber *t in ty) for(NSNumber *m in @[@(minY),@(maxY),@((minY+maxY)/2)]) {
        double dd=t.doubleValue-m.doubleValue; if(fabs(dd)<bestY){bestY=fabs(dd);dy=dd;gy=t.doubleValue;} }
    if(best<=tol) [_guides addObject:@(NSMakePoint(gx,-1))]; else dx=0;
    if(bestY<=tol) [_guides addObject:@(NSMakePoint(-1,gy))]; else dy=0;
    return @{@"dx":@(dx),@"dy":@(dy)};
}

- (NSDictionary *)settingsFor:(NSPoint)p event:(NSEvent *)e {
    BCBox b=boxOf(_orig); NSMutableDictionary *s=[_orig mutableCopy];
    BOOL shift=(e.modifierFlags&NSEventModifierFlagShift)!=0, cmd=(e.modifierFlags&NSEventModifierFlagCommand)!=0;
    switch(_drag) {
        case BCDragMove: {
            b.x+=p.x-_start.x; b.y+=p.y-_start.y;
            if(shift){ if(fabs(p.x-_start.x)>fabs(p.y-_start.y)) b.y=boxOf(_orig).y; else b.x=boxOf(_orig).x; }
            NSDictionary *snap=[self snapMove:b free:cmd]; b.x+=[snap[@"dx"] doubleValue]; b.y+=[snap[@"dy"] doubleValue];
            return withBox(s,b);
        }
        case BCDragRotate: {
            NSPoint c=corner(b,b.w/2,b.h/2);
            double a=b.rot+(atan2(p.y-c.y,p.x-c.x)-atan2(_start.y-c.y,_start.x-c.x))*180/M_PI;
            if(shift) a=round(a/15)*15; else { double r=round(a/90)*90; if(fabs(a-r)<3) a=r; }
            b.rot=a; NSPoint o=subp(c,rotp(NSMakePoint(b.w/2,b.h/2),a)); b.x=o.x; b.y=o.y;
            return withBox(s,b);
        }
        case BCDragScale: {
            // La esquina opuesta queda fija; con Mayúsculas se escala desde el centro. Siempre mantiene la proporción.
            static const double cu[4]={0,1,1,0}, cv[4]={0,0,1,1};
            NSPoint q=NSMakePoint(cu[_handle]*b.w, cv[_handle]*b.h);
            NSPoint a=shift?NSMakePoint(b.w/2,b.h/2):NSMakePoint((1-cu[_handle])*b.w,(1-cv[_handle])*b.h);
            NSPoint A=corner(b,a.x,a.y), m=toLocal(b,p), d=subp(q,a), v=subp(m,a);
            double f=(v.x*d.x+v.y*d.y)/MAX(1e-6,d.x*d.x+d.y*d.y); f=MAX(f,16/MAX(1,MIN(b.w,b.h)));
            NSPoint a2=NSMakePoint(a.x*f,a.y*f); b.w*=f; b.h*=f;
            NSPoint o=subp(A,rotp(a2,b.rot)); b.x=o.x; b.y=o.y;
            return withBox(s,b);
        }
        case BCDragCrop: {
            double L=[s[@"left"] doubleValue], T=[s[@"top"] doubleValue], R=[s[@"right"] doubleValue], B=[s[@"bottom"] doubleValue];
            double k=b.w/MAX(1,_size.width-L-R);  // píxeles de lienzo por píxel de fuente
            NSPoint m=toLocal(b,p), m0=toLocal(b,_start); double du=m.x-m0.x, dv=m.y-m0.y;
            double nL=L,nR=R,nT=T,nB=B, ox=0,oy=0, w=b.w,h=b.h;
            if(_handle&1){ nL=MIN(MAX(0,L+du/k),_size.width-R-16); if(shift) nR=MIN(MAX(0,R+(nL-L)),_size.width-nL-16); }
            if(_handle&4){ nR=MIN(MAX(0,R-du/k),_size.width-L-16); if(shift) nL=MIN(MAX(0,L+(nR-R)),_size.width-nR-16); }
            if(_handle&2){ nT=MIN(MAX(0,T+dv/k),_size.height-B-16); if(shift) nB=MIN(MAX(0,B+(nT-T)),_size.height-nT-16); }
            if(_handle&8){ nB=MIN(MAX(0,B-dv/k),_size.height-T-16); if(shift) nT=MIN(MAX(0,T+(nB-B)),_size.height-nB-16); }
            nL=round(nL); nR=round(nR); nT=round(nT); nB=round(nB);
            ox=(nL-L)*k; oy=(nT-T)*k; w=b.w-(nL-L+nR-R)*k; h=b.h-(nT-T+nB-B)*k;
            NSPoint o=corner(b,ox,oy); b.x=o.x; b.y=o.y; b.w=w; b.h=h;
            s=withBox(s,b); s[@"left"]=@(nL); s[@"right"]=@(nR); s[@"top"]=@(nT); s[@"bottom"]=@(nB);
            return s;
        }
        case BCDragPan: {
            // Alt: mueve el recorte dentro de la imagen sin mover la caja.
            double L=[s[@"left"] doubleValue], T=[s[@"top"] doubleValue], R=[s[@"right"] doubleValue], B=[s[@"bottom"] doubleValue];
            double k=b.w/MAX(1,_size.width-L-R); NSPoint m=toLocal(b,p), m0=toLocal(b,_start);
            double dx=-(m.x-m0.x)/k, dy=-(m.y-m0.y)/k;
            dx=MIN(MAX(dx,-L),R); dy=MIN(MAX(dy,-T),B);
            s[@"left"]=@(round(L+dx)); s[@"right"]=@(round(R-dx)); s[@"top"]=@(round(T+dy)); s[@"bottom"]=@(round(B-dy));
            return s;
        }
        default: return nil;
    }
}
- (void)mouseDragged:(NSEvent *)e {
    if(_drag==BCDragNone) return;
    NSDictionary *s=[self settingsFor:[self canvasPoint:e] event:e]; if(!s) return;
    [self replaceSelected:s]; if(_onChange) _onChange(_selectedSlot,s,NO);
}
- (void)mouseUp:(NSEvent *)e {
    if(_drag==BCDragNone) return;
    NSPoint p=[self canvasPoint:e]; BOOL moved=hypot(p.x-_start.x,p.y-_start.y)>0.5;
    NSDictionary *s=moved?[self settingsFor:p event:e]:nil;
    _drag=BCDragNone; _guides=nil; self.needsDisplay=YES;
    if(s){ [self replaceSelected:s]; if(_onChange) _onChange(_selectedSlot,s,YES); }
    if(_selectPending){ _selectPending=NO; if(_onSelect) _onSelect(_selectedSlot); }
}
- (void)replaceSelected:(NSDictionary *)s {
    NSMutableArray *a=[_layers mutableCopy];
    for(NSUInteger i=0;i<a.count;i++) if([a[i][@"slot"] integerValue]==_selectedSlot){ NSMutableDictionary *m=[a[i] mutableCopy]; m[@"settings"]=s; a[i]=m; }
    _layers=a; self.needsDisplay=YES;
}
- (void)setLayers:(NSArray *)layers { _layers=[layers copy]; self.needsDisplay=YES; }
- (void)setSelectedSlot:(NSInteger)slot { _selectedSlot=slot; self.needsDisplay=YES; }
- (void)setTool:(BCLayerTool)tool { _tool=tool; self.needsDisplay=YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor]; }
@end

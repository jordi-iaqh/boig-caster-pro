// Included in BCHighlights. The main thread owns the grant, player and export.
- (void)revokeShort {
    grant=nil;shortState=nil;share.state=NSControlStateValueOff;
}
- (void)shareShort:(id)sender {
    if(!share.state){[self revokeShort];status.stringValue=BCTr(@"Acceso MCP al clip retirado.");return;}
    NSDictionary *cut=[self cut];
    if(!cut || busy || isLive() || batch.count || ![cut[@"captions"] count] || [cut[@"out"] doubleValue]-[cut[@"in"] doubleValue]>90.001){
        [self revokeShort];status.stringValue=BCTr(@"Subtitula un clip de hasta 90 s, activa Incluir y vacía el lote.");return;
    }
    grant=cut;
    shortState=[@{@"id":NSUUID.UUID.UUIDString,@"status":@"shared",@"duration":@([cut[@"out"] doubleValue]-[cut[@"in"] doubleValue]),@"captions":cut[@"captions"]} mutableCopy];
    status.stringValue=BCTr(@"MCP comparte texto y tiempos con los asistentes conectados. Pide un Short en el chat. Desmarca para retirar el acceso.");
}
+ (NSDictionary *)shorts:(NSString *)tool args:(NSDictionary *)args {
    if(!shared || !shared->grant || shared->isLive() || !shared->panel.visible)
        return @{@"error":@YES,@"text":BCTr(@"En Clips destacados, subtitula el clip y activa Compartir MCP.")};
    return [shared handleShort:tool args:args];
}
- (NSDictionary *)handleShort:(NSString *)tool args:(NSDictionary *)args {
    if([tool isEqual:@"shorts_exportar"]){
        NSArray *parts=args[@"segmentos"];
        NSString *style=args[@"estilo"]?:@"marca";
        NSDictionary *bad=@{@"error":@YES,@"text":BCTr(@"Comprueba el ID, los segmentos, el estilo y el estado del clip.")};
        if(busy || batch.count || ![shortState[@"status"] isEqual:@"shared"] || ![shortState[@"id"] isEqual:args[@"id"]] ||
           ![@[@"marca",@"neutro",@"iaqh"] containsObject:style] || ![parts isKindOfClass:NSArray.class] || !parts.count || parts.count>100)return bad;
        double total=0;
        NSMutableArray *rows=[NSMutableArray array];
        for(NSDictionary *part in parts){
            if(![part isKindOfClass:NSDictionary.class])return bad;
            for(NSString *k in @[@"inicio",@"fin"])if(![part[k] isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)part[k])==CFBooleanGetTypeID())return bad;
            double a=[part[@"inicio"] doubleValue],b=[part[@"fin"] doubleValue];
            NSString *text=part[@"texto"];
            if(!isfinite(a)||!isfinite(b)||a<0||b-a<.12||b>[shortState[@"duration"] doubleValue]+.00001 ||
               ![text isKindOfClass:NSString.class] || text.length>100)return bad;
            if(text.length)[rows addObject:@{@"start":@(total),@"end":@(total+b-a),@"text":text}];
            total+=b-a;if(total>90.00001)return bad;
        }
        NSMutableDictionary *plan=grant.mutableCopy;
        plan[@"parts"]=parts;plan[@"portrait"]=@YES;plan[@"captions"]=rows.copy;
        NSColor *ink=NSColor.whiteColor;
        if([style isEqual:@"iaqh"])ink=[NSColor colorWithSRGBRed:246./255 green:1 blue:0 alpha:1];
#ifndef BC_CLIP_TEST
        if([style isEqual:@"marca"]){
            NSColor *c=[[BCBrandKit color:BCBrandKit.activeKit[@"colors"][@"accent"] fallback:NSColor.whiteColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            if(.213*c.redComponent+.715*c.greenComponent+.072*c.blueComponent>.62)ink=c;
        }
#endif
        plan[@"ink"]=ink;
        NSURL *dir=[NSURL fileURLWithPath:grant[@"folder"] isDirectory:YES];
        shortState[@"status"]=@"rendering";[shortState removeObjectForKey:@"captions"];
        [self start:@[plan] to:dir];
    }else if(![tool isEqual:@"shorts_clip"])return @{@"error":@YES,@"text":@"unknown_tool"};
    NSData *data=[NSJSONSerialization dataWithJSONObject:shortState options:0 error:nil];
    return @{@"text":[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding]};
}

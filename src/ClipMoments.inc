// Stateless transcript ranking. Indices always refer to the unedited source timeline.
static NSInteger BCMomentSignal(NSString *text) {
    static NSArray *patterns;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        NSMutableArray *list=[NSMutableArray array];
        for(NSString *p in @[
            @"[¿?]|\\b(como funciona|por que|que pasa si|sabias que|how (do|can|does)|why (is|do|does)|what if|did you know)\\b",
            @"\\b(error(es)?|problemas?|evita|peligro|riesgo|mistakes?|problems?|avoid|risk|warning)\\b",
            @"\\b(consejos?|trucos?|solucion(es)?|recomiendo|la clave|paso a paso|primer paso|tips?|tricks?|solutions?|recommend|the key|step by step|first step)\\b",
            @"\\b(por ejemplo|aprendi|descubri|me paso|for example|i learned|i discovered|it happened)\\b",
            @"\\b(resultados?|ahorramos|aumento|redujo|results?|saved|increased|reduced)\\b|[0-9]+[ ]*(%|por ciento|percent|veces|times)"]){
            [list addObject:[NSRegularExpression regularExpressionWithPattern:p options:0 error:NULL]];
        }
        patterns=list.copy;
    });
    NSString *s=[text.lowercaseString stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    for(NSUInteger i=0;i<patterns.count;i++)
        if([patterns[i] firstMatchInString:s options:0 range:NSMakeRange(0,s.length)])return i+1;
    return 0;
}
static NSArray *BCMoments(NSArray *rows){
    NSMutableArray *units=[NSMutableArray array],*candidates=[NSMutableArray array];
    NSMutableString *sentence=[NSMutableString string];
    NSUInteger first=0;
    for(NSUInteger i=0;i<rows.count;i++){@autoreleasepool{
        NSDictionary *r=rows[i];
        if(!sentence.length)first=i;
        if(sentence.length)[sentence appendString:@" "];
        [sentence appendString:r[@"text"]];
        double start=[rows[first][@"start"] doubleValue],end=[r[@"end"] doubleValue];
        BOOL punct=[sentence hasSuffix:@"."] || [sentence hasSuffix:@"?"] || [sentence hasSuffix:@"!"];
        double gap=i+1<rows.count?[rows[i+1][@"start"] doubleValue]-end:DBL_MAX;
        if(!punct && gap<.8 && end-start<14)continue;
        [units addObject:@{@"first":@(first),@"last":@(i),@"start":@(start),@"end":@(end),
            @"signal":@(BCMomentSignal(sentence)),@"complete":@(punct || gap>=.8),@"title":sentence.copy}];
        [sentence setString:@""];
    }}
    for(NSUInteger i=0;i<units.count;i++){@autoreleasepool{
        NSDictionary *u=units[i];
        NSInteger signal=[u[@"signal"] integerValue];
        if(!signal)continue;
        double a=[u[@"start"] doubleValue],last=a,best=-DBL_MAX;
        NSUInteger chars=0,signals=0;
        NSDictionary *choice=nil;
        for(NSUInteger j=i;j<units.count && j<i+24;j++){
            NSDictionary *v=units[j];
            double t=[v[@"end"] doubleValue],d=t-a;
            if(d>60 || [v[@"start"] doubleValue]-last>3)break;
            if(j>i && last-a>=12 && [v[@"signal"] integerValue]==1)break;
            last=t;chars+=[v[@"title"] length];
            if([v[@"signal"] integerValue])signals++;
            if(d<8 || chars<36 || ![v[@"complete"] boolValue] || [v[@"title"] hasSuffix:@"?"])continue;
            double score=(signal==1?4:signal==3?3:2)+MIN(signals,3)*1.5-fabs(d-28)/15.;
            if(score>best){
                best=score;
                choice=@{@"first":u[@"first"],@"last":v[@"last"],@"start":u[@"start"],@"end":v[@"end"],
                         @"score":@(score),@"signal":u[@"signal"],@"title":u[@"title"]};
            }
        }
        if(choice)[candidates addObject:choice];
    }}
    [candidates sortUsingComparator:^NSComparisonResult(NSDictionary *x,NSDictionary *y){
        NSComparisonResult byScore=[y[@"score"] compare:x[@"score"]];
        return byScore?:[x[@"start"] compare:y[@"start"]];
    }];
    NSMutableArray *result=[NSMutableArray array];
    for(NSDictionary *c in candidates){
        BOOL overlap=NO;
        for(NSDictionary *pick in result)
            if([c[@"start"] doubleValue]<[pick[@"end"] doubleValue] && [c[@"end"] doubleValue]>[pick[@"start"] doubleValue]){overlap=YES;break;}
        if(!overlap)[result addObject:c];
        if(result.count==5)break;
    }
    return result.copy;
}

#import <Foundation/Foundation.h>
#include "../src/ClipMoments.inc"
static NSDictionary *row(NSString *text,double start,double end){
    return @{@"text":text,@"start":@(start),@"end":@(end)};
}
int main(void){@autoreleasepool{
    assert(!BCMoments(@[]).count);
    assert(!BCMoments(@[row(@"Hola, estamos preparando la sala para grabar.",0,12)]).count);
    assert(!BCMoments(@[row(@"What if we leave the question unanswered?",0,10)]).count);
    assert(BCMomentSignal(@"La solución es comprobar el nivel.")==3);
    assert(BCMomentSignal(@"We reduced costs by 20 percent.")==5);
    assert(BCMomentSignal(@"Por ejemplo, una entrevista.")==4);
    NSMutableArray *rows=[NSMutableArray array];
    for(int i=0;i<8;i++){
        double t=i*30;
        [rows addObject:row(i%2?@"¿Cómo grabar mejor?":@"How do we record better sound?",t,t+5)];
        [rows addObject:row(i%2?@"Mi consejo es comprobar el micrófono antes de empezar.":@"The trick is to check the microphone before starting.",t+5,t+19)];
    }
    NSArray *picks=BCMoments(rows);
    assert(picks.count==5);
    NSMutableIndexSet *seen=[NSMutableIndexSet indexSet];
    for(NSDictionary *p in picks){
        NSUInteger a=[p[@"first"] unsignedIntegerValue],b=[p[@"last"] unsignedIntegerValue];
        assert(b==a+1 && a%2==0 && ![seen containsIndex:a]);
        [seen addIndex:a];
    }
    assert([picks isEqual:BCMoments(rows)]);
    puts("OK");
}}

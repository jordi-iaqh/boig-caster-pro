// Standalone app for a synthetic, isolated session. Never linked into Pro.
#import "../src/Highlights.m"
#import <mach/mach.h>
static double mem(void){
    task_vm_info_data_t info={0};
    mach_msg_type_number_t n=TASK_VM_INFO_COUNT;
    task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&info,&n);
    return info.phys_footprint/1048576.;
}
static double peak;
static void runFor(double t){
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:t];
    do { @autoreleasepool {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]];
        peak=MAX(peak,mem());
    }}while(end.timeIntervalSinceNow>0);
}
#define REQUIRE(x) if(!(x)){fprintf(stderr,"FAIL line %d\n",__LINE__);return 1;}
@implementation BCHighlights (Test)
- (int)verify:(NSString *)dir live:(BOOL *)flag {
    runFor(.5);
    NSLog(@"%@ / %@ / %@ · idle %.1f",panel.title,marks.title,sources.title,mem());
    if(markers.count==1){
        REQUIRE(readTime(begin.stringValue)==5 && readTime(finish.stringValue)==95 && lengths.selectedItem.tag==90)
        peak=0;[self play:nil];runFor(3);
        REQUIRE(viewer.player.currentItem.status==AVPlayerItemStatusReadyToPlay)
        NSLog(@"90s preview %.1f MiB",peak);
        peak=0;[self start:@[[self cut]] to:[NSURL fileURLWithPath:dir isDirectory:YES]];
        for(int i=0;i<2400 && busy;i++)runFor(.05);
        NSLog(@"90s export %.1f MiB · %@",peak,status.stringValue);
        REQUIRE(!busy && [NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:@"Clip-001-001.mp4"]])
        [panel close];runFor(1);NSLog(@"90s closed %.1f MiB",mem());
        return 0;
    }
    REQUIRE(keys.count==2 && markers.count==2 && [sources.title containsString:(BCUsesEnglish()?@"Program":@"Programa")])
    REQUIRE([panel.title isEqual:BCUsesEnglish()?@"Highlights":@"Clips destacados"])
    REQUIRE(lengths.numberOfItems==4 && lengths.selectedItem.tag==30 && readTime(begin.stringValue)==0)
    [lengths selectItemWithTag:90];[self rangeChanged:nil];REQUIRE(readTime(finish.stringValue)==9)
    begin.stringValue=@"5,5";finish.stringValue=@"4";REQUIRE(![self cut])
    begin.stringValue=@"00:00:04.500";finish.stringValue=@"8.5";
    NSDictionary *first=[self cut];REQUIRE(first)
    peak=0;[self play:nil];
    for(int n=0;n<100 && (busy || !viewer.player.rate);n++)runFor(.05);
    runFor(2.2);
    NSLog(@"preview %.1f MiB, position %.3f, %@",peak,CMTimeGetSeconds(viewer.player.currentTime),status.stringValue);
    REQUIRE(viewer.player.currentItem.status==AVPlayerItemStatusReadyToPlay && CMTimeGetSeconds(viewer.player.currentTime)>1.5)
    *flag=YES;runFor(.45);REQUIRE(!viewer.player)
    [self play:nil];REQUIRE(!busy && !viewer.player)
    *flag=NO;
    captions=[@[@{@"text":@"Prueba · Test",@"start":@0.4,@"end":@1.2}] mutableCopy];
    captionOn.state=NSControlStateValueOn;
    [self enqueue:nil];
    REQUIRE([batch[0][@"captions"] count]==1)
    [marks selectItemAtIndex:1];[self markChanged:nil];
    [sources selectItemAtIndex:1];[self rangeChanged:nil];
    REQUIRE(readTime(begin.stringValue)==2 && !captions.count && !captionOn.state)
    begin.stringValue=@"6.500";finish.stringValue=@"10.500";[self enqueue:nil];
    REQUIRE(batch.count==2)
    NSURL *url=[NSURL fileURLWithPath:dir isDirectory:YES];
    [@"existing" writeToURL:[url URLByAppendingPathComponent:@"Clip-001-001.mp4"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    peak=0;[self start:batch.copy to:url];
    for(int n=0;n<1200 && busy;n++)runFor(.05);
    NSLog(@"export %.1f MiB · %@",peak,status.stringValue);
    REQUIRE(!busy && batch.count==0)
    REQUIRE([[NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"Clip-001-001.mp4"] encoding:NSUTF8StringEncoding error:nil] isEqual:@"existing"])
    [self start:@[first] to:url];
    for(int n=0;n<100 && !job && busy;n++)runFor(.02);
    REQUIRE(job);[BCHighlights interrupt];runFor(.7);REQUIRE(!busy && !job)
    NSMutableDictionary *missing=first.mutableCopy;missing[@"files"]=@[[first[@"files"] firstObject]];
    NSString *reason=nil;
    REQUIRE(!assemble(missing,&reason) && reason)
    [panel close];runFor(1);NSLog(@"closed %.1f MiB · OK",mem());
    return 0;
}
@end
int main(int argc,char **argv){
    @autoreleasepool{
        if(argc<3 || ![NSHomeDirectory() containsString:@"isolated-qa"])return 2;
        [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];[NSApp finishLaunching];
        __block BOOL live=NO;
        runFor(.3);NSLog(@"baseline %.1f MiB",mem());
        [BCHighlights present:@(argv[1]) automatic:YES live:^BOOL{return live;}];
        return [shared verify:@(argv[2]) live:&live];
    }
}

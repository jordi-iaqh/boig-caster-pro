#import "Highlights.m"
#import "SystemStats.m"
#import <mach/mach.h>
static unsigned refs(mach_port_t p){
    mach_port_urefs_t n=0;mach_port_get_refs(mach_task_self(),p,MACH_PORT_RIGHT_SEND,&n);return n;
}
static unsigned long long footprint(void){
    task_vm_info_data_t info={0};mach_msg_type_number_t n=TASK_VM_INFO_COUNT;
    task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&info,&n);return info.phys_footprint;
}
int main(int argc,char **argv){@autoreleasepool{
    [NSApplication sharedApplication];
    BCSystemStats *stats=[BCSystemStats new];
    [stats sample:NSHomeDirectory()];
    mach_port_t host=mach_host_self();unsigned before=refs(host);
    for(int i=0;i<40;i++)@autoreleasepool{[stats sample:NSHomeDirectory()];}
    int delta=(int)refs(host)-(int)before;
    mach_port_deallocate(mach_task_self(),host);
    printf("hostDelta=%d RAM=%.1f\n",delta,stats.ramTotalGB);
    NSMutableArray *rows=[NSMutableArray array];
    int distinct=atoi(argv[1]);
    for(int i=0;i<80;i++)[rows addObject:@{@"start":@(i),@"end":@(i+1),@"text":[NSString stringWithFormat:@"Prueba %d · Microphone and camera",i%distinct]}];
    AVMutableVideoComposition *video=[AVMutableVideoComposition videoComposition];video.renderSize=CGSizeMake(3840,2160);
    unsigned long long start=footprint();
    double t=CACurrentMediaTime();
    BCClipOverlay(video,rows,NSColor.whiteColor);
    printf("unique=%d memoryMiB=%.2f seconds=%.4f\n",distinct,(footprint()-start)/1048576.,CACurrentMediaTime()-t);
    return (!video.animationTool || delta || stats.ramTotalGB<=0)?1:0;
}}

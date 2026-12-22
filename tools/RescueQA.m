#define BC_RESCUE_QA 1
#import "../src/RecordingRescue.m"
#define VERIFY(x) do{if(!(x)){fprintf(stderr,"FAIL %d\n",__LINE__);return 1;}}while(0)
int main(int argc,char **argv){@autoreleasepool{
    if(argc<4 || ![root() hasPrefix:@"/private/tmp/"] || ![root() hasSuffix:@"/ledger"])return 2;
    NSString *dir=@(argv[1]),*mode=@(argv[2]);
    NSArray *paths=[NSProcessInfo.processInfo.arguments subarrayWithRange:NSMakeRange(3,argc-5)];
    if([mode isEqual:@"begin"]){
        NSString *ticket=[BCRecordingRescue begin:paths blocks:YES];
        VERIFY(ticket && !BCRecordingRescue.notice);return 0;
    }
    [BCRecordingRescue scan];
    VERIFY(pending.count==1 && [BCRecordingRescue.notice containsString:BCUsesEnglish()?@"pending":@"pendientes"]);
    NSString *ticket=pending.anyObject;
    NSArray *files=[BCRecordingRescue recoverTickets:pending.allObjects directory:dir];
    if([mode isEqual:@"missing"]){
        VERIFY(!files.count && [NSFileManager.defaultManager fileExistsAtPath:ticket]);return 0;
    }
    VERIFY(files.count==paths.count && ![NSFileManager.defaultManager fileExistsAtPath:ticket]);
    [BCRecordingRescue finish:ticket failed:NO];VERIFY(!BCRecordingRescue.notice);
    ticket=[BCRecordingRescue begin:paths blocks:NO];
    [BCRecordingRescue finish:ticket failed:YES];VERIFY(BCRecordingRescue.notice);
    VERIFY(![BCRecordingRescue recoverTickets:pending.allObjects directory:dir].count);
    [BCRecordingRescue finish:ticket failed:NO];VERIFY(!BCRecordingRescue.notice);
    printf("OK %s %ld\n",BCUsesEnglish()?"en":"es",(long)files.count);
    return 0;
}}

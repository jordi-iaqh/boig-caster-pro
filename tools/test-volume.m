// clang -fobjc-arc -framework Foundation tools/test-volume.m -o /tmp/test-volume
// Run with the recording directory as the first argument.
#import "../src/VolumeSpace.h"
#import <sys/mount.h>
int main(int argc,const char **argv) {
    @autoreleasepool {
        if(argc!=2)return 2;
        NSString *dir=[NSString stringWithUTF8String:argv[1]];
        struct statfs st;
        if(statfs(dir.fileSystemRepresentation,&st))return 3;
        NSNumber *bytes=BCFreeBytes(dir);
        double reference=(double)st.f_bavail*st.f_bsize;
        printf("%s free=%.0f statfs=%.0f\n",st.f_fstypename,bytes.doubleValue,reference);
        if(!bytes || fabs(bytes.doubleValue-reference)>16*1024*1024)return 4;
        if(BCFreeBytes(nil) || BCFreeBytes(@"") || BCFreeBytes(@"/bin/ls") ||
           BCFreeBytes([dir stringByAppendingPathComponent:NSUUID.UUID.UUIDString]))return 5;
        puts("OK");
    }
    return 0;
}

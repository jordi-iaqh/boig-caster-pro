#import "LoadAlerts.h"
#import "BCLanguage.h"
#define CHECK(v) do {if(!(v)){fprintf(stderr,"FAIL %d %s\n",__LINE__,a.details.UTF8String?:"-");return 1;}}while(0)
int main(int argc,char **argv){@autoreleasepool{
    BOOL en=!strcmp(argv[1],"en");
    BCLoadAlerts *a=[BCLoadAlerts new];
    CHECK(BCUsesEnglish()==en);
    BCLoadSample s={.freeGB=-1,.gpu=-1,.reserve=10};
    #define tick(t) s.now=t;[a update:s encoder:@"Encoder" advice:@"Advice"]
    tick(1);CHECK(!a.first && !a.critical);
    s.cpu=89;tick(2);tick(4.9);CHECK(!a.first);
    s.cpu=10;tick(5);CHECK(!a.first);
    s.cpu=94;s.appCPU=12;tick(6);tick(9);CHECK([a.first containsString:en?@"outside":@"fuera"]);
    s.appCPU=73;s.multi=YES;tick(10);CHECK([a.first containsString:@"MultiCorder"]);
    s.multi=NO;tick(11);CHECK([a.first containsString:en?@"outputs":@"salidas"]);
    s.cpu=15;tick(12);CHECK(a.first);tick(13);CHECK(!a.first);
    s.memory=YES;s.render=YES;s.gpu=92;tick(14);tick(17);
    CHECK([a.first containsString:en?@"Memory":@"memoria"] && [a.details containsString:en?@"GPU":@"gráfica"] && [a.details containsString:@"Render"]);
    s.render=NO;tick(18);CHECK(![a.details containsString:@"Render"]);
    s.encoder=1;tick(19);CHECK([a.first isEqual:@"Encoder"] && !a.critical && [a.details containsString:@"Advice"]);
    s.encoder=2;tick(20);CHECK(a.critical);
    s.active=YES;s.freeGB=10;tick(21);CHECK([a.first containsString:@"10.0 GB"] && a.critical);
    s.stalled=YES;tick(22);CHECK([a.first containsString:en?@"stalled":@"no avanza"]);
    s.failed=YES;tick(23);CHECK([a.first containsString:en?@"failed":@"Fallo"]);
    s=(BCLoadSample){.freeGB=4,.active=YES,.generation=1};tick(26);CHECK(!a.first);
    s.hot=YES;tick(27);CHECK(a.critical && [a.first containsString:en?@"temperature":@"Temperatura"]);
    s.hot=NO;s.drops=3;tick(28);CHECK(a.critical && [a.first containsString:@": 3"]);
    tick(35);CHECK(!a.first);s.drops++;tick(36);CHECK(a.critical);
    s.generation++;s.drops=0;tick(37);CHECK(!a.first && !a.details);
    printf("%s OK\n",argv[1]);return 0;
}}

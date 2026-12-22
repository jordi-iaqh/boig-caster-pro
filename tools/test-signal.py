"""Compare production peak scanning with a scalar oracle, including irregular buffer tails."""
from pathlib import Path
import subprocess,tempfile
src=(Path(__file__).resolve().parents[1]/'src/RecordingJournal.m').read_text()
body=src[src.index('typedef struct {\n    size_t window'):src.index('static void analyze(')]
code=r'''
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>
#include <math.h>
#include <time.h>
#if defined(__aarch64__)
#include <arm_neon.h>
#endif
#define BOOL int
#define YES 1
#define MIN(a,b) ((a)<(b)?(a):(b))
''' + body + r'''
static void reference(BCSignal *s,const float *samples,size_t n){
    for(size_t i=0;i<n;i++){
        float level=fabsf(samples[i]);
        if(!isfinite(level))s->failed=YES;
        else if(level>s->current)s->current=level;
        if(++s->count==s->window)closeWindow(s);
    }
}
static int same(BCSignal a, BCSignal b){
 return a.peak==b.peak && a.current==b.current && a.failed==b.failed &&
 a.count==b.count && a.active==b.active && a.windows==b.windows;
}
static volatile double sink;
int main(void){
 const size_t n=96000*8;
 float *buf=calloc(n,sizeof(float));
 for(int trial=0;trial<10;trial++){
    for(size_t i=0;i<n;i++){
        float levels[]={0,0.001f,0.000999f,-0.001001f,0.25f,-0.999f,NAN,INFINITY,-INFINITY,0};
        buf[i]=trial==9?(float)rand()/(float)RAND_MAX-0.5f:(i%77?0:levels[trial]);
    }
    size_t windows[]={4410,4800,8820,9600,19200,13};
    for(int k=0;k<6;k++){
        BCSignal a={.window=windows[k]},b=a;
        for(size_t i=0;i<n;){
            size_t take=rand()%4096+1;
            if(take>n-i)take=n-i;
            reference(&a,buf+i,take);consumeSignal(&b,buf+i,take);i+=take;
            if(!same(a,b))return 1;
        }
        closeWindow(&a);closeWindow(&b);if(!same(a,b))return 2;
    }
 }
 puts("60 signal cases OK");
 for(int j=0;j<10;j++){
    clock_t start=clock();
    for(int k=0;k<64;k++){
        BCSignal s={.window=9600};
        for(size_t i=0;i<n;i+=2048){
            size_t len=MIN(2048,n-i);
            if(j%2)consumeSignal(&s,buf+i,len);else reference(&s,buf+i,len);
        }
        sink+=s.peak+s.active+s.failed;
    }
    printf("%s %.3f ms\n",j%2?"vector":"scalar",1000.*(clock()-start)/CLOCKS_PER_SEC);
 }
 free(buf);
}
'''
with tempfile.TemporaryDirectory() as d:
    binary=Path(d)/'check'
    subprocess.run(['clang','-O2','-x','c','-','-o',binary],input=code,text=True,check=True)
    subprocess.run([binary],check=True)

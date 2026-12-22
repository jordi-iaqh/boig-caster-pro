#!/bin/zsh
set -eu
cd "${0:A:h}/.."
root=$(mktemp -d /private/tmp/boig-podcast-policy.XXXXXX)
{
 echo '#import <Foundation/Foundation.h>'
 sed -n '/^\/\/ -1 = hold/,/^@interface BCPodcast/{ /^@interface BCPodcast/!p; }' src/Podcast.m
 cat <<'TEST'
#include <assert.h>
int main(void){
    BCVoiceSwitch sw={.candidate=-1};
    float db[]={-88,-80,-72,-66};
    #define sample(t,wide,fresh) chooseShot(&sw,db,t,-36,.5,2,3,wide,fresh)
    assert(sample(1,YES,NO)==-1);
    for(int n=0;n<40;n++)assert(sample(1.1+n*.1,YES,NO)==-1);
    db[3]=-22;
    assert(sample(6,YES,YES)==-1);
    assert(sample(7,YES,YES)==-1); // long sampling gap
    assert(sample(7.5,YES,YES)==3);
    sw.lastCut=7.5;
    db[2]=-12;
    for(int n=1;n<20;n++)assert(sample(7.5+.1*n,YES,YES)==-1);
    assert(sample(9.5,YES,YES)==2);
    db[1]=-13;
    for(int n=1;n<=10;n++)assert(sample(9.5+.1*n,NO,YES)==-1);
    db[2]=-60;db[3]=-60;
    assert(sample(11,YES,YES)==-1);
    assert(sample(11.5,YES,YES)==1);
    db[1]=-60;db[0]=-18;
    assert(sample(12,YES,YES)==-1);
    assert(sample(12.5,YES,YES)==0);
    for(int n=0;n<4;n++)db[n]=-INFINITY;
    for(int n=0;n<30;n++)assert(sample(13+n*.1,YES,YES)==-1);
    assert(sample(16,YES,YES)==4);
    puts("PODCAST POLICY OK");
}
TEST
} >"$root/policy.m"
clang -framework Foundation "$root/policy.m" -o "$root/test"
"$root/test"

#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <stdio.h>
#include <limits.h>
#include <sys/socket.h>
int main(int argc,char **argv){
    if (argc!=2 || strcmp(argv[1],"--remote-debugging-pipe")) return 11;
    if (getpgrp()!=getpid() || getenv("PULSE_TEST_SECRET") || getenv("GITHUB_TOKEN")) return 12;
    if (!getenv("HOME") || !getenv("PATH") || !getenv("TMPDIR")) return 13;
    for (int i=5;i<256;i++) if(fcntl(i,F_GETFD)!=-1) return 14;
    if ((fcntl(3,F_GETFL)&O_NONBLOCK)||(fcntl(4,F_GETFL)&O_NONBLOCK)) return 15;
    if(write(4,"R",1)!=1) return 16;
    char c;
    if(read(3,&c,1)!=1) return 17;
    if(c=='Q') return 0;
    if(c=='H'){
        assert(write(4,"HkeepUnread",11)==11);
        struct pollfd p={.fd=3, .events=POLLIN};
        int r=poll(&p,1,750);
        if(r!=0) return 18;
        return 0;
    }
    if(c=='D'){
        close(4);
        struct pollfd p={.fd=3, .events=POLLIN};
        if (poll(&p,1,400)!=0) return 19;
        return 0;
    }
    return 20;
}

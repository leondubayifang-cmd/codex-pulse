#include <assert.h>
#include <signal.h>
#include <errno.h>
#include <unistd.h>
#include <stdlib.h>
#include <stdio.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <string.h>
#include <sys/resource.h>
#include <PulseLaunch.h>
static int nfd(void){
    int n=0;
    for (int i=0;i<512;i++) if (fcntl(i,F_GETFD)>=0) n++;
    return n;
}
static char receive(int fd){
    struct pollfd p = {.fd=fd, .events=POLLIN};
    assert(poll(&p,1,2000)>0);
    char c=0;
    assert(read(fd,&c,1)==1);
    return c;
}
static void no_zombies(void){
    for(int i=0; i<200;i++){
        siginfo_t state = {0};
        if(waitid(P_ALL,0,&state,WNOHANG|WNOWAIT|WEXITED)==-1 && errno==ECHILD) return;
        usleep(10000);
    }
    assert(0 && "child PID still present");
}
static void wait_ok(pid_t pid){
    int status;
    assert(waitpid(pid,&status,0)==pid);
    assert(WIFEXITED(status) && WEXITSTATUS(status)==0);
}
int main(int argc,char **argv) {
    assert(argc==4);
    setenv("PULSE_TEST_SECRET","do-not-inherit",1);
    signal(SIGPIPE,SIG_DFL);
    char op=argv[3][0];
    if(op=='C'){
        close(0);close(1);close(2);close(3);close(4);close(5);
    }
    int junk=open("/dev/null",O_RDONLY);
    assert(junk>=0);
    assert(dup2(junk,127)==127);
    int before=nfd(), out=-5, in=-5;
    pid_t pid=-5;
    if(op=='F'){
        assert(pulse_spawn("/mock/missing",argv[2],&pid,&out,&in)==ENOENT);
        assert(pid==-1 && out==-1 && in==-1);
        assert(pulse_spawn(argv[1],"/mock/missing",&pid,&out,&in)==ENOENT);
        assert(pulse_spawn(argv[1],argv[1],&pid,&out,&in)!=0);
        assert(pulse_spawn(NULL,argv[2],&pid,&out,&in)==EINVAL);
        assert(pulse_spawn("",argv[2],&pid,&out,&in)==EINVAL);
        assert(pulse_spawn("relative-path",argv[2],&pid,&out,&in)==EINVAL);
        assert(pulse_spawn(argv[1],argv[2],&pid,&out,&out)==EINVAL);
        assert(pulse_spawn(argv[1],argv[2],&pid,NULL,&in)==EINVAL);
        assert(pulse_spawn(argv[1],argv[2],NULL,&out,&in)==EINVAL);
        assert(pid==-1 && out==-1 && in==-1);
        usleep(100000);
        no_zombies();
        assert(nfd()==before);
        return 0;
    }
    if(op=='E'){
        struct rlimit rl; getrlimit(RLIMIT_NOFILE,&rl); rl.rlim_cur=9; assert(setrlimit(RLIMIT_NOFILE,&rl)==0);
        int n=nfd();
        int rc=pulse_spawn(argv[1],argv[2],&pid,&out,&in);
        assert(rc==EMFILE && nfd()==n);
        return 0;
    }
    int rc=pulse_spawn(argv[1],argv[2],&pid,&out,&in);
    if(rc) fprintf(stderr,"pulse_spawn failed: %s\n", strerror(rc));
    assert(rc==0);
    assert(pid>0 && getpgid(pid)==pid);
    assert(out>=0 && in>=0 && in!=out);
    assert((fcntl(out,F_GETFL)&O_NONBLOCK) && (fcntl(in,F_GETFL)&O_NONBLOCK));
    assert((fcntl(out,F_GETFD)&FD_CLOEXEC) && (fcntl(in,F_GETFD)&FD_CLOEXEC));
    assert(receive(in)=='R');
    char command=(op=='H')?'H': op=='D'?'D':'Q';
    assert(write(out,&command,1)==1);
    if(command=='H'){
        assert(receive(in)=='H');
    }
    if(command=='Q'){
        wait_ok(pid);
        assert(write(out,"Z",1)==-1 && (errno==EPIPE || errno==ECONNRESET));
        char d; assert(read(in,&d,1)==0);
    }
    close(out);close(in);
    if(command!='Q') wait_ok(pid);
    usleep(100000);
    no_zombies();
    assert(nfd()==before);
    return 0;
}

#include <sys/stat.h>
#include <sys/wait.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <mach/mach.h>
#include <fenv.h>
#include <fcntl.h>
#include <pwd.h>
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define CHECK(test) do { if (!(test)) { printf("CONSOLE FAIL: %s line %d\n", #test, __LINE__); return 1; } } while (0)

/* Exercise disabled syscall entries without retaining socket runtime exports. */
static int missing_socket(long number, int family)
{
    int pair[2] = {-1, -1};
    register long r0 __asm__("x0") = family;
    register long r1 __asm__("x1") = SOCK_STREAM;
    register long r2 __asm__("x2") = 0;
    register long r3 __asm__("x3") = (long)pair;
    register long r16 __asm__("x16") = number;
    unsigned error;
    __asm__ volatile("svc #0x80\n cset %w[error], cs"
        : [error] "=r"(error), "+r"(r0), "+r"(r1), "+r"(r2), "+r"(r3), "+r"(r16)
        : : "memory", "cc");
    return error && r0 == ENOSYS;
}

static volatile sig_atomic_t continued;
static void on_continue(int sig) { (void)sig; continued = 1; }

static volatile sig_atomic_t mask_signal;
static void on_mask_signal(int sig)
{
    sigset_t all;
    mask_signal = sig;
    sigfillset(&all);
    (void)sigprocmask(SIG_BLOCK, &all, NULL);
}

static int check_suspend_mask(void)
{
    struct sigaction action = {.sa_handler = on_mask_signal}, saved_action;
    sigset_t saved, blocked, temporary, observed;
    sigemptyset(&action.sa_mask);
    CHECK(sigaction(SIGUSR1, &action, &saved_action) == 0);
    sigemptyset(&blocked);
    sigaddset(&blocked, SIGUSR1);
    CHECK(sigprocmask(SIG_SETMASK, &blocked, &saved) == 0);
    sigemptyset(&temporary);
    sigaddset(&temporary, SIGINT);
    for (int i = 0; i < 32; ++i) {
        mask_signal = 0;
        pid_t sender = -1, stopper = -1;
        if (i & 1) {
            stopper = fork();
            CHECK(stopper >= 0);
            if (!stopper) { usleep(1000); raise(SIGSTOP); _exit(0); }
        }
        if (i & 1) {
            sender = fork();
            CHECK(sender >= 0);
            if (!sender) { usleep(10000); kill(getppid(), SIGUSR1); _exit(0); }
        } else {
            CHECK(raise(SIGUSR1) == 0);
        }
        CHECK(sigsuspend(&temporary) == -1 && errno == EINTR);
        CHECK(mask_signal == SIGUSR1);
        CHECK(sigprocmask(SIG_BLOCK, NULL, &observed) == 0);
        if (observed != blocked)
            printf("CONSOLE mask expected=%x observed=%x\n", blocked, observed);
        CHECK(observed == blocked);
        if (stopper > 0) {
            int status;
            CHECK(waitpid(stopper, &status, WUNTRACED) == stopper && WIFSTOPPED(status));
            CHECK(kill(stopper, SIGCONT) == 0);
            CHECK(waitpid(stopper, &status, 0) == stopper && status == 0);
        }
        if (sender > 0) {
            int status;
            CHECK(waitpid(sender, &status, 0) == sender && status == 0);
        }
    }
    CHECK(sigprocmask(SIG_SETMASK, &saved, NULL) == 0);
    CHECK(sigaction(SIGUSR1, &saved_action, NULL) == 0);
    puts("CONSOLE sigsuspend mask PASS");
    return 0;
}

int main(int argc, char **argv)
{
    if (argc == 2 && !strcmp(argv[1], "--signal-mask")) return check_suspend_mask();
    if (argc == 2 && !strcmp(argv[1], "--no-sockets")) {
        /* DEVELOPMENT kernels may signal SIGSYS as well as returning ENOSYS. */
        CHECK(signal(SIGSYS, SIG_IGN) != SIG_ERR);
        CHECK(missing_socket(SYS_socket, AF_UNIX));
        CHECK(missing_socket(SYS_socket, AF_INET));
        CHECK(missing_socket(SYS_socket, AF_INET6));
        CHECK(missing_socket(SYS_socketpair, AF_UNIX));
        puts("SOCKETS disabled PASS: AF_UNIX/INET/INET6 and socketpair return ENOSYS");
        return 0;
    }
    if (argc == 3 && !strcmp(argv[1], "--gone")) {
        pid_t pid = (pid_t)strtol(argv[2], NULL, 10);
        CHECK(pid > 1);
        for (int i = 0; i < 1000; ++i) {
            if (kill(pid, 0) < 0 && errno == ESRCH) {
                puts("ORPHAN reaped PASS");
                return 0;
            }
            usleep(10000);
        }
        CHECK(0 && "orphan remains after 10 seconds");
    }
    if (argc == 2 && !strcmp(argv[1], "--wait")) {
        CHECK(signal(SIGCONT, on_continue) != SIG_ERR);
        printf("JOB ready pid=%d\n", getpid()); fflush(stdout);
        int last_foreground = 1;
        for (;;) {
            int foreground = tcgetpgrp(0) == getpgrp();
            if (continued || foreground != last_foreground) {
                continued = 0;
                printf("JOB %s resumed\n", foreground ? "foreground" : "background");
                fflush(stdout);
                last_foreground = foreground;
            }
            usleep(10000);
        }
    }
    if (argc == 2 && !strcmp(argv[1], "--orphan")) {
        pid_t child = fork();
        CHECK(child >= 0);
        if (!child) {
            pid_t orphan = fork();
            if (orphan < 0) _exit(1);
            if (orphan) _exit(0);
            for (int i = 0; i < 100 && getppid() != 1; ++i) usleep(10000);
            if (getppid() != 1) _exit(1);
            printf("ORPHAN adopted pid=%d ppid=1\n", getpid()); fflush(stdout);
            _exit(42);
        }
        int status;
        CHECK(waitpid(child, &status, 0) == child && status == 0);
        return 0;
    }
    struct stat console, fd;
    CHECK(stat("/dev/console", &console) == 0);
    for (int i = 0; i < 3; ++i) {
        CHECK(fstat(i, &fd) == 0 && S_ISCHR(fd.st_mode) && fd.st_rdev == console.st_rdev);
        CHECK(isatty(i));
    }
    CHECK(tcgetpgrp(0) == getpgrp());
    CHECK((fcntl(0, F_GETFL) & O_ACCMODE) == O_RDONLY);
    CHECK((fcntl(1, F_GETFL) & O_ACCMODE) == O_WRONLY);
    CHECK((fcntl(2, F_GETFL) & O_ACCMODE) == O_WRONLY);
    fprintf(stderr, "CONSOLE stderr PASS\n");
    struct passwd *pw = getpwnam("root");
    CHECK(pw && pw->pw_uid == 0 && !strcmp(pw->pw_dir, "/var/root"));
    CHECK(getgrgid(0) && !strcmp(getgrgid(0)->gr_name, "wheel"));
    setpwent();
    pw = getpwent();
    CHECK(pw && pw->pw_uid == 0);
    CHECK(getpwent() == NULL);
    endpwent();
    int file = open("/tmp/console-probe", O_RDWR | O_CREAT | O_EXCL, 0600);
    CHECK(file >= 0);
    CHECK(write(file, "darwin", 6) == 6 && lseek(file, 0, SEEK_SET) == 0);
    char data[6];
    CHECK(read(file, data, sizeof(data)) == sizeof(data) && !memcmp(data, "darwin", 6));
    CHECK(close(file) == 0 && unlink("/tmp/console-probe") == 0);
    fenv_t saved, changed, observed;
    CHECK(fegetenv(&saved) == 0);
    changed = saved;
    changed.__fpcr = (changed.__fpcr & ~FE_TOWARDZERO) | FE_DOWNWARD;
    CHECK(fesetenv(&changed) == 0 && fegetround() == FE_DOWNWARD);
    CHECK(fegetenv(&observed) == 0 && observed.__fpcr == changed.__fpcr);
    CHECK(fesetenv(&saved) == 0);
    pid_t child = fork();
    CHECK(child >= 0);
    if (!child) {
        execl("/bin/sh", "sh", "-c", "x=$(printf child); test \"$x\" = child && test $((6*7)) -eq 42; exit $?", NULL);
        _exit(127);
    }
    int status;
    CHECK(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    puts("CONSOLE probe PASS: fd0/1/2=console tty=foreground accounts fenv fork-exec-shell");
    return 0;
}

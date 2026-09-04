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

int main(int argc, char **argv)
{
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
        for (;;) {
            if (continued) {
                continued = 0;
                printf("JOB %s resumed\n", tcgetpgrp(0) == getpgrp() ? "foreground" : "background");
                fflush(stdout);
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

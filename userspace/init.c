/* Standalone PID 1. Startup policy lives in /etc/rc; no service registry. */
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include "hfs_mount.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define REQUEST "/var/run/init.request"
static volatile sig_atomic_t stopping;
static struct termios console_modes;
static int have_modes;

/* Session-leader exit revokes old console descriptors; open per PID-1 log. */
static void report(const char *format, ...)
{
    int fd = open("/dev/console", O_WRONLY | O_NOCTTY);
    if (fd < 0) return;
    va_list ap;
    va_start(ap, format);
    vdprintf(fd, format, ap);
    va_end(ap);
    close(fd);
}

static void stop(int sig) { stopping = sig; }
static double now(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts)) return 0;
    return ts.tv_sec + ts.tv_nsec / 1e9;
}
static void tick(void)
{
    struct timespec delay = {0, 100000000};
    nanosleep(&delay, NULL);
}

static int prepare_root(void)
{
    struct statfs fs;
    if (statfs("/", &fs)) { perror("init: statfs root"); return 1; }
    if (!(fs.f_flags & MNT_RDONLY)) return 0;
    /* Only the embedded HFS RAM disk is safe to remount without fsck. */
    struct stat root, device;
    if (stat("/", &root) || stat("/dev/md0", &device)) {
        perror("init: identify RAM root"); return 1;
    }
    if (strcmp(fs.f_fstypename, "hfs") || !S_ISBLK(device.st_mode) || root.st_dev != device.st_rdev) {
        fprintf(stderr, "init: unsupported read-only root %s (%s)\n", fs.f_mntfromname, fs.f_fstypename);
        return 1;
    }
    struct hfs_mount_args args = {
        .fspec = "/dev/md0", .hfs_uid = (uid_t)-1, .hfs_gid = (gid_t)-1,
        .hfs_mask = (mode_t)-1, .hfs_encoding = (u_int32_t)-1,
    };
    if (mount("hfs", "/", MNT_UPDATE, &args)) { perror("init: remount root"); return 1; }
    puts("init: HFS RAM root is writable");
    return 0;
}

static int request(char command)
{
    if (geteuid() != 0) { fprintf(stderr, "init: root required\n"); return 1; }
    int fd = open(REQUEST, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) { perror("init: shutdown request"); return 1; }
    int result = write(fd, &command, 1) != 1;
    if (close(fd)) result = 1;
    if (result) { unlink(REQUEST); perror("init: write request"); }
    return result;
}

static int requested(void)
{
    int fd = open(REQUEST, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return 0;
    struct stat st;
    char command[2];
    int result = 0;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_uid == 0 &&
        !(st.st_mode & 022) && read(fd, command, sizeof(command)) == 1) {
        if (command[0] == 'r' || command[0] == 'h') result = command[0];
    }
    close(fd);
    /* A writer can be preempted between create and write. Retry empty files. */
    if (result) unlink(REQUEST);
    return result;
}

static int console(void)
{
    for (int i = 0; i < 3; ++i) {
        int fd = open("/dev/console", (i ? O_WRONLY : O_RDONLY) | O_NOCTTY);
        if (fd < 0) return -1;
        if (fd != i) {
            int result = dup2(fd, i);
            close(fd);
            if (result < 0) return -1;
        }
    }
    return 0;
}

static pid_t launch(const char *mode)
{
    pid_t pid = fork();
    if (pid) { if (pid < 0) perror("init: fork"); return pid; }
    for (int sig = 1; sig < NSIG; ++sig) signal(sig, SIG_DFL);
    sigset_t empty;
    sigemptyset(&empty);
    sigprocmask(SIG_SETMASK, &empty, NULL);
    if (setsid() < 0 || console()) {
        perror("init: console session"); _exit(126);
    }
    /* rc stop runs while the shell may still own the console session. */
    if (strcmp(mode, "stop") &&
        (ioctl(0, TIOCSCTTY, 0) < 0 ||
         (have_modes && tcsetattr(0, TCSAFLUSH, &console_modes)) ||
         tcsetpgrp(0, getpgrp()))) {
        perror("init: console foreground"); _exit(126);
    }
    if (strcmp(mode, "stop")) {
        struct winsize size;
        if (ioctl(0, TIOCGWINSZ, &size) == 0 && (!size.ws_row || !size.ws_col)) {
            size.ws_row = 24;
            size.ws_col = 80;
            if (ioctl(0, TIOCSWINSZ, &size) < 0) {
                perror("init: console size"); _exit(126);
            }
        }
    }
    char *env[] = {"PATH=/bin:/sbin:/usr/bin:/usr/sbin", "HOME=/var/root", "TERM=vt100", "PS1=darwin# ", NULL};
    char *rc[] = {"sh", "/etc/rc", (char *)mode, NULL};
    char *rescue[] = {"sh", "-i", NULL};
    execve("/bin/sh", !strcmp(mode, "rescue") ? rescue : rc, env);
    perror("init: exec shell");
    _exit(127);
}

/* Reap every child, including adopted descendants, without a lost-SIGCHLD race. */
static int reap(pid_t watched, int *status)
{
    int found = 0, value;
    pid_t pid;
    while ((pid = waitpid(-1, &value, WNOHANG)) > 0) {
        if (pid == watched) { *status = value; found = 1; }
        else report("init: reaped orphan pid=%d status=%d\n", pid, value);
    }
    return found;
}

static void shutdown_system(int command)
{
    report("init: shutdown started\n");
    /* Policy gets a bounded opportunity before terminating all user processes. */
    pid_t child = launch("stop");
    double deadline = now() + 5;
    int status;
    while (child > 0 && !reap(child, &status) && now() < deadline) tick();
    kill(-1, SIGTERM);
    kill(-1, SIGCONT); /* Let stopped jobs run their termination handlers. */
    deadline = now() + 2;
    while (now() < deadline) { reap(-1, &status); tick(); }
    kill(-1, SIGKILL);
    deadline = now() + 2;
    while (now() < deadline) { reap(-1, &status); tick(); }
    sync();
    report("init: shutdown synced\n");
    if (command && reboot(command == 'h' ? RB_HALT : RB_AUTOBOOT)) perror("init: reboot");
    /* Never exit PID 1, even on a failed reboot or kernel-initiated shutdown. */
    for (;;) { reap(-1, &status); tick(); }
}

int main(int argc, char **argv)
{
    if (argc == 2 && !strcmp(argv[1], "--prepare-root")) return prepare_root();
    if (argc == 2 && !strcmp(argv[1], "--reboot")) return request('r');
    if (argc == 2 && !strcmp(argv[1], "--halt")) return request('h');
    if (getpid() != 1) { fprintf(stderr, "usage: launchd --prepare-root | --reboot | --halt\n"); return 1; }
    signal(SIGINT, SIG_IGN); signal(SIGQUIT, SIG_IGN); signal(SIGHUP, SIG_IGN);
    signal(SIGPIPE, SIG_IGN); signal(SIGTSTP, SIG_IGN); signal(SIGTTIN, SIG_IGN); signal(SIGTTOU, SIG_IGN);
    struct sigaction action = {.sa_handler = stop};
    sigemptyset(&action.sa_mask);
    sigaction(SIGTERM, &action, NULL);
    while (console()) tick();
    setvbuf(stdout, NULL, _IONBF, 0);
    have_modes = tcgetattr(0, &console_modes) == 0;
    chdir("/");
    puts("init: PID 1 ready");
    const char *mode = "start";
    pid_t child = -1;
    double next = 0, started = 0;
    int startup_ok = 0;
    for (;;) {
        int command = requested();
        if (command || stopping) shutdown_system(command);
        int status;
        if (reap(child, &status)) {
            report("init: %s pid=%d status=%d\n", mode, child, status);
            /* Remove background jobs left in the supervised process group. */
            kill(-child, SIGKILL);
            child = -1;
            if (!strcmp(mode, "start")) {
                startup_ok = WIFEXITED(status) && WEXITSTATUS(status) == 0;
                mode = startup_ok ? "console" : "rescue";
                report("%s\n", startup_ok ? "init: startup PASS" : "init: startup FAILED; recovery shell");
            } else mode = startup_ok ? "console" : "start";
            next = started + 2; /* Cap all immediate exits and exec failures. */
        }
        if (child < 0 && now() >= next) {
            started = now();
            child = launch(mode);
            next = started + 2;
        }
        if (child > 0 && !strcmp(mode, "start") && now() - started > 30) kill(-child, SIGKILL);
        tick();
    }
}

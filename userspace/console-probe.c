#include <sys/stat.h>
#include <sys/wait.h>
#include <mach/mach.h>
#include <fenv.h>
#include <fcntl.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "bootstrap.h"

#define CHECK(test) do { if (!(test)) { printf("CONSOLE FAIL: %s line %d\n", #test, __LINE__); return 1; } } while (0)

int main(void)
{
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
    mach_port_t service = MACH_PORT_NULL, found = MACH_PORT_NULL;
    CHECK(bootstrap_port != MACH_PORT_NULL);
    CHECK(mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &service) == KERN_SUCCESS);
    CHECK(mach_port_insert_right(mach_task_self(), service, service, MACH_MSG_TYPE_MAKE_SEND) == KERN_SUCCESS);
    CHECK(bootstrap_register(bootstrap_port, "org.xnu-on-pi.console-probe", service) == KERN_SUCCESS);
    CHECK(bootstrap_look_up(bootstrap_port, "org.xnu-on-pi.console-probe", &found) == KERN_SUCCESS);
    CHECK(found == service);
    CHECK(mach_port_deallocate(mach_task_self(), found) == KERN_SUCCESS);
    CHECK(mach_port_destroy(mach_task_self(), service) == KERN_SUCCESS);
    pid_t child = fork();
    CHECK(child >= 0);
    if (!child) {
        execl("/bin/sh", "sh", "-c", "x=$(printf child); test \"$x\" = child && test $((6*7)) -eq 42; exit $?", NULL);
        _exit(127);
    }
    int status;
    CHECK(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    puts("CONSOLE probe PASS: fd0/1/2=console tty=foreground accounts fenv Mach-bootstrap fork-exec-shell");
    return 0;
}

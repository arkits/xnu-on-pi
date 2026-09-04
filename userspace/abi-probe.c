/* Dynamic stages for the macOS 26.4 ARM64 runtime. No host libraries are staged. */
#include <errno.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <mach-o/dyld_priv.h>
#include <mach-o/loader.h>
#include <os/tsd.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define SELF "/usr/libexec/abi-probe"
#define WORKERS 4
#define CYCLES 256

static _Thread_local uint64_t tls_word = UINT64_C(0x123456789abcdef0);
static pthread_key_t key;
static unsigned destructors;
static volatile sig_atomic_t delivered;
static unsigned char signal_stack[65536] __attribute__((aligned(16)));

static void message(const char *s)
{
    size_t left = strlen(s);
    while (left) {
        ssize_t n = write(STDOUT_FILENO, s, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) _exit(120);
        s += n;
        left -= (size_t)n;
    }
}

static void fail(const char *what)
{
    message("ABI FAIL: ");
    message(what);
    message("\n");
    _exit(121);
}

#define REQUIRE(test) do { if (!(test)) fail(#test); } while (0)

static void dyld_files_gate(void)
{
    size_t cache_length = 0;
    REQUIRE(_dyld_get_shared_cache_range(&cache_length) == NULL);
    REQUIRE(cache_length == 0);
    uuid_t cache_uuid;
    REQUIRE(!_dyld_get_shared_cache_uuid(cache_uuid));
    const char *expected[] = {
        SELF, "/usr/lib/libSystem.B.dylib",
        "/usr/lib/system/libsystem_kernel.dylib",
        "/usr/lib/system/libsystem_platform.dylib",
        "/usr/lib/system/libsystem_pthread.dylib",
        "/usr/lib/system/libsystem_malloc.dylib",
        "/usr/lib/system/libsystem_c.dylib",
        "/usr/lib/system/libsystem_blocks.dylib",
        "/usr/lib/system/libdyld.dylib",
    };
    const uint32_t count = sizeof(expected) / sizeof(expected[0]);
    REQUIRE(_dyld_image_count() == count);
    uint32_t seen = 0;
    for (uint32_t i = 0; i < count; ++i) {
        const char *name = _dyld_get_image_name(i);
        const struct mach_header *loaded = _dyld_get_image_header(i);
        REQUIRE(name != NULL && loaded != NULL);
        uint32_t match = 0;
        while (match < count && strcmp(name, expected[match]) != 0) ++match;
        REQUIRE(match < count && !(seen & (1u << match)));
        seen |= 1u << match;
        int fd = open(name, O_RDONLY | O_NOFOLLOW);
        struct stat status;
        struct mach_header_64 file;
        REQUIRE(fd >= 0 && fstat(fd, &status) == 0 && S_ISREG(status.st_mode));
        REQUIRE(read(fd, &file, sizeof(file)) == sizeof(file));
        REQUIRE(file.magic == MH_MAGIC_64 && file.cputype == CPU_TYPE_ARM64);
        REQUIRE(file.filetype == loaded->filetype && file.ncmds == loaded->ncmds);
        REQUIRE(!(loaded->flags & MH_DYLIB_IN_CACHE));
        REQUIRE(close(fd) == 0);
        message("ABI loaded file: ");
        message(name);
        message("\n");
    }
    int fd = open("/usr/lib/dyld", O_RDONLY | O_NOFOLLOW);
    struct stat loader_status;
    struct mach_header_64 loader;
    REQUIRE(fd >= 0 && fstat(fd, &loader_status) == 0 && S_ISREG(loader_status.st_mode));
    REQUIRE(read(fd, &loader, sizeof(loader)) == sizeof(loader));
    REQUIRE(loader.magic == MH_MAGIC_64 && loader.cputype == CPU_TYPE_ARM64 && loader.filetype == MH_DYLINKER);
    REQUIRE(close(fd) == 0);
    message("ABI dyld files PASS: cache=none images=9\n");
}

static int reap(pid_t child)
{
    int status;
    pid_t result;
    do result = waitpid(child, &status, 0); while (result < 0 && errno == EINTR);
    REQUIRE(result == child);
    return status;
}

static void key_destructor(void *value)
{
    REQUIRE(value == (void *)(uintptr_t)0x7654);
    ++destructors; /* Workers are joined one at a time. */
}

static void *thread_probe(void *parent_tls)
{
    REQUIRE(&tls_word != parent_tls);
    REQUIRE(tls_word == UINT64_C(0x123456789abcdef0));
    tls_word = 42;
    REQUIRE(pthread_getspecific(key) == NULL);
    REQUIRE(pthread_setspecific(key, (void *)(uintptr_t)0x7654) == 0);
    void *memory = malloc(8193);
    REQUIRE(memory != NULL);
    memset(memory, 0xa5, 8193);
    free(memory);
    REQUIRE(tls_word == 42);
    return (void *)(uintptr_t)0x5678;
}

static void signal_probe(int signo, siginfo_t *info, void *context)
{
    unsigned char local;
    uintptr_t address = (uintptr_t)&local;
    ucontext_t *uc = context;
    if (signo != SIGUSR1 || info->si_signo != SIGUSR1 ||
        address < (uintptr_t)signal_stack ||
        address >= (uintptr_t)(signal_stack + sizeof(signal_stack)) ||
        !uc || !uc->uc_mcontext || !uc->uc_mcontext->__ss.__pc ||
        (uc->uc_mcontext->__ss.__pc & 3)) {
        delivered = -100;
        return;
    }
    ++delivered;
}

struct coverage {
    uint32_t magic;
    uint32_t before[WORKERS];
    uint32_t after[WORKERS];
};

static void bind_cpu(int cpu)
{
    REQUIRE(sysctlbyname("kern.sched_thread_bind_cpu", NULL, NULL,
                        &cpu, sizeof(cpu)) == 0);
    REQUIRE(_os_cpu_number() == (unsigned)cpu);
}

static void smp_worker(int output, int bound_cpu)
{
    struct coverage coverage = {.magic = 0x41424934};
    if (bound_cpu >= 0) bind_cpu(bound_cpu);
    for (unsigned iteration = 0; iteration < CYCLES; ++iteration) {
        unsigned cpu = _os_cpu_number();
        REQUIRE(cpu < WORKERS);
        if (bound_cpu >= 0) REQUIRE(cpu == (unsigned)bound_cpu);
        pid_t child = fork();
        REQUIRE(child >= 0);
        if (child == 0) {
            /* Exercise fork on one CPU and invoke exec on the next. */
            if (bound_cpu >= 0) bind_cpu((bound_cpu + 1) % WORKERS);
            char target[16];
            snprintf(target, sizeof(target), "%d", bound_cpu < 0 ? -1 : (bound_cpu + 1) % WORKERS);
            char *argv[] = {SELF, "--cpu-child", target, NULL};
            char *envp[] = {NULL};
            execve(SELF, argv, envp);
            _exit(122);
        }
        int status = reap(child);
        REQUIRE(WIFEXITED(status));
        unsigned exec_cpu = (unsigned)WEXITSTATUS(status) - 64;
        REQUIRE(exec_cpu < WORKERS);
        if (bound_cpu >= 0) REQUIRE(exec_cpu == (unsigned)(bound_cpu + 1) % WORKERS);
        ++coverage.before[cpu];
        ++coverage.after[exec_cpu];
    }
    /* One atomic pipe record per worker, well below PIPE_BUF. */
    REQUIRE(write(output, &coverage, sizeof(coverage)) == sizeof(coverage));
    _exit(0);
}

static void smp_gate(int bound)
{
    int results[2];
    REQUIRE(pipe(results) == 0);
    REQUIRE(fcntl(results[1], F_SETFD, FD_CLOEXEC) == 0);
    pid_t workers[WORKERS];
    for (unsigned i = 0; i < WORKERS; ++i) {
        workers[i] = fork();
        REQUIRE(workers[i] >= 0);
        if (workers[i] == 0) {
            close(results[0]);
            smp_worker(results[1], bound ? (int)i : -1);
        }
    }
    close(results[1]);
    struct coverage total = {0};
    for (unsigned i = 0; i < WORKERS; ++i) {
        struct coverage one;
        size_t received = 0;
        while (received < sizeof(one)) {
            ssize_t n = read(results[0], (char *)&one + received, sizeof(one) - received);
            if (n < 0 && errno == EINTR) continue;
            REQUIRE(n > 0);
            received += (size_t)n;
        }
        REQUIRE(one.magic == 0x41424934);
        for (unsigned cpu = 0; cpu < WORKERS; ++cpu) {
            total.before[cpu] += one.before[cpu];
            total.after[cpu] += one.after[cpu];
        }
    }
    close(results[0]);
    for (unsigned i = 0; i < WORKERS; ++i) {
        int status = reap(workers[i]);
        REQUIRE(WIFEXITED(status) && WEXITSTATUS(status) == 0);
    }
    for (unsigned cpu = 0; cpu < WORKERS; ++cpu) {
        char line[128];
        snprintf(line, sizeof(line), "ABI %s CPU %u: before-fork=%u after-exec=%u\n",
                 bound ? "bound" : "unbound", cpu, total.before[cpu], total.after[cpu]);
        message(line);
        if (bound) REQUIRE(total.before[cpu] == CYCLES && total.after[cpu] == CYCLES);
    }
    message(bound ? "ABI bound fork/exec PASS: cycles=1024 per-cpu=256\n" :
                    "ABI unbound fork/exec PASS: cycles=1024\n");
}

int main(int argc, char **argv)
{
    if (argc == 3 && strcmp(argv[1], "--cpu-child") == 0) {
        /* Exec replaces the thread, so its development binding is not inherited.
         * Rebind here to cover post-exec execution; dyld startup is unbound. */
        int target = atoi(argv[2]);
        REQUIRE(target >= -1 && target < WORKERS);
        if (target >= 0) bind_cpu(target);
        unsigned cpu = _os_cpu_number();
        return cpu < WORKERS ? (int)(64 + cpu) : 123;
    }
    if (argc == 2 && strcmp(argv[1], "--exit-child") == 0) return 23;
    if (argc == 4 && strcmp(argv[1], "--fd-child") == 0) {
        int inherited = atoi(argv[2]), closed = atoi(argv[3]);
        REQUIRE(fcntl(closed, F_GETFD) == -1 && errno == EBADF);
        REQUIRE(write(inherited, "pipe", 4) == 4);
        return 0;
    }

    int console = open("/dev/console", O_RDWR);
    REQUIRE(console >= 0);
    for (int fd = 0; fd < 3; ++fd) REQUIRE(dup2(console, fd) == fd);
    if (console > 2) close(console);
    dyld_files_gate();
    message("ABI stage 2 PASS: dynamically linked hello world\n");

    REQUIRE(getpagesize() == 4096 && sysconf(_SC_PAGESIZE) == 4096);
    /* The legacy and read-only commpage copies must agree with the VM map. */
    REQUIRE(*(volatile const uint8_t *)(uintptr_t)0xfffffc025 == 12);
    REQUIRE(*(volatile const uint8_t *)(uintptr_t)0xfffff4025 == 12);
    char *pages = mmap(NULL, 3 * 4096, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANON, -1, 0);
    REQUIRE(pages != MAP_FAILED && ((uintptr_t)pages & 4095) == 0);
    REQUIRE(mprotect(pages + 4096, 4096, PROT_NONE) == 0);
    pages[4095] = 1;
    pages[8192] = 2;
    REQUIRE(pages[4095] == 1 && pages[8192] == 2);
    unsigned char *memory = malloc(8193);
    REQUIRE(memory != NULL);
    for (unsigned i = 0; i < 8193; ++i) memory[i] = (unsigned char)i;
    memory = realloc(memory, 32769);
    REQUIRE(memory != NULL);
    for (unsigned i = 0; i < 8193; ++i) REQUIRE(memory[i] == (unsigned char)i);
    free(memory);
    REQUIRE(tls_word == UINT64_C(0x123456789abcdef0));
    tls_word = 99;
    message("ABI stage 3 PASS: malloc, TLS, 4 KiB user VM and commpage\n");

    REQUIRE(pthread_key_create(&key, key_destructor) == 0);
    for (unsigned i = 0; i < 2; ++i) {
        pthread_t thread;
        void *result;
        REQUIRE(pthread_create(&thread, NULL, thread_probe, &tls_word) == 0);
        REQUIRE(pthread_join(thread, &result) == 0);
        REQUIRE(result == (void *)(uintptr_t)0x5678);
        REQUIRE(tls_word == 99 && pthread_getspecific(key) == NULL);
    }
    REQUIRE(destructors == 2);
    REQUIRE(pthread_key_delete(key) == 0);
    message("ABI stage 4 PASS: pthread creation, TLS isolation and TSD destructors\n");

    pid_t child = fork();
    REQUIRE(child >= 0);
    if (child == 0) {
        char *args[] = {SELF, "--exit-child", NULL};
        char *env[] = {NULL};
        execve(SELF, args, env);
        _exit(124);
    }
    int status = reap(child);
    REQUIRE(WIFEXITED(status) && WEXITSTATUS(status) == 23);
    child = fork();
    REQUIRE(child >= 0);
    if (child == 0) {
        *(volatile char *)(pages + 4096) = 3;
        _exit(125);
    }
    status = reap(child);
    /* XNU maps KERN_PROTECTION_FAILURE outside the stack to SIGBUS. */
    REQUIRE(WIFSIGNALED(status) && WTERMSIG(status) == SIGBUS);
    REQUIRE(munmap(pages, 3 * 4096) == 0);
    message("ABI stage 5 PASS: fork, exec, wait and 4 KiB protection fault\n");

    stack_t stack = {.ss_sp = signal_stack, .ss_size = sizeof(signal_stack)};
    REQUIRE(sigaltstack(&stack, NULL) == 0);
    struct sigaction action = {.sa_sigaction = signal_probe, .sa_flags = SA_SIGINFO | SA_ONSTACK};
    sigemptyset(&action.sa_mask);
    REQUIRE(sigaction(SIGUSR1, &action, NULL) == 0);
    for (int i = 0; i < 16; ++i) {
        REQUIRE(raise(SIGUSR1) == 0);
        REQUIRE(delivered == i + 1 && tls_word == 99);
    }
    message("ABI stage 6 PASS: signal delivery, alternate stack and ARM64 context return\n");

    int pipefd[2];
    REQUIRE(pipe(pipefd) == 0);
    int inherited = fcntl(pipefd[1], F_DUPFD, 10);
    REQUIRE(inherited >= 10);
    int cloexec = fcntl(pipefd[1], F_DUPFD_CLOEXEC, inherited + 1);
    REQUIRE(cloexec > inherited);
    close(pipefd[1]);
    child = fork();
    REQUIRE(child >= 0);
    if (child == 0) {
        close(pipefd[0]);
        char fdstr[16], closedstr[16];
        snprintf(fdstr, sizeof(fdstr), "%d", inherited);
        snprintf(closedstr, sizeof(closedstr), "%d", cloexec);
        char *args[] = {SELF, "--fd-child", fdstr, closedstr, NULL};
        char *env[] = {NULL};
        execve(SELF, args, env);
        _exit(126);
    }
    close(inherited);
    close(cloexec);
    char contents[4];
    REQUIRE(read(pipefd[0], contents, sizeof(contents)) == sizeof(contents));
    REQUIRE(memcmp(contents, "pipe", 4) == 0);
    REQUIRE(read(pipefd[0], contents, sizeof(contents)) == 0);
    close(pipefd[0]);
    status = reap(child);
    REQUIRE(WIFEXITED(status) && WEXITSTATUS(status) == 0);
    message("ABI stage 7 PASS: pipes, descriptor inheritance and close-on-exec\n");

    mach_timebase_info_data_t timebase;
    REQUIRE(mach_timebase_info(&timebase) == 0 && timebase.numer && timebase.denom);
    uint64_t previous = mach_absolute_time(), continuous = mach_continuous_time();
    struct timeval tv;
    for (unsigned i = 0; i < 10000; ++i) {
        uint64_t now = mach_absolute_time(), next = mach_continuous_time();
        REQUIRE(now >= previous && next >= continuous);
        REQUIRE(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) > 0);
        REQUIRE(gettimeofday(&tv, NULL) == 0 && tv.tv_usec >= 0 && tv.tv_usec < 1000000);
        previous = now;
        continuous = next;
    }
    message("ABI stage 8 PASS: commpage absolute, continuous and wall time routines\n");
    smp_gate(0);
    smp_gate(1);
    message("ABI SMP fork/exec PASS: mask=0xf cycles=2048 unbound=1024 bound=1024\n");
    /* This probe replaces launchd; keep PID 1 alive after reporting the gate. */
    if (getpid() == 1) for (;;) pause();
    return 0;
}

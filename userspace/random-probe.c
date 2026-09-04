/* Random API integration checks, not a statistical entropy-quality claim. */
#include <sys/random.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#define CHECK(x) do { if (!(x)) { printf("RANDOM FAIL: %s line %d errno=%d\n", #x, __LINE__, errno); return 1; } } while (0)

static unsigned char threaded[4][512];
static void *worker(void *arg)
{
    size_t index = (size_t)arg;
    for (int i = 0; i < 128; ++i) arc4random_buf(threaded[index], sizeof(threaded[index]));
    return NULL;
}
int main(int argc, char **argv)
{
    unsigned char a[1024], b[1024];
    CHECK(getentropy(a, 256) == 0);
    CHECK(getentropy(b, 256) == 0 && memcmp(a, b, 256));
    CHECK(getentropy(a, 257) == -1 && errno == EINVAL);
    CHECK(getentropy(NULL, 1) == -1 && errno == EFAULT);
    CHECK(getentropy(NULL, 0) == 0);
    arc4random_buf(NULL, 0);
    (void)arc4random();
    arc4random_buf(a, sizeof(a)); arc4random_buf(b, sizeof(b));
    CHECK(memcmp(a, b, sizeof(a)));
    const uint32_t bounds[] = {0, 1, 2, 3, 255, 256, 257, 0x80000001U, UINT32_MAX};
    for (unsigned i = 0; i < sizeof(bounds)/sizeof(bounds[0]); ++i) {
        for (int n = 0; n < 256; ++n) {
            uint32_t value = arc4random_uniform(bounds[i]);
            CHECK(bounds[i] < 2 ? value == 0 : value < bounds[i]);
        }
    }
    for (int i = 0; i < 2; ++i) {
        int fd = open(i ? "/dev/urandom" : "/dev/random", O_RDONLY);
        CHECK(fd >= 0);
        CHECK(read(fd, b, sizeof(b)) == sizeof(b));
        CHECK(memcmp(a, b, sizeof(a)));
        CHECK(close(fd) == 0);
    }
    int fds[2]; CHECK(pipe(fds) == 0);
    pid_t child = fork(); CHECK(child >= 0);
    if (!child) {
        close(fds[0]); arc4random_buf(b, 256);
        _exit(write(fds[1], b, 256) == 256 ? 0 : 1);
    }
    close(fds[1]); arc4random_buf(a, 256);
    CHECK(read(fds[0], b, 256) == 256); close(fds[0]);
    int status; CHECK(waitpid(child, &status, 0) == child && status == 0);
    CHECK(memcmp(a, b, 256));
    pthread_t threads[4];
    for (size_t i = 0; i < 4; ++i) CHECK(pthread_create(&threads[i], NULL, worker, (void *)i) == 0);
    for (int i = 0; i < 4; ++i) CHECK(pthread_join(threads[i], NULL) == 0);
    for (int i = 0; i < 4; ++i)
        for (int j = i + 1; j < 4; ++j) CHECK(memcmp(threaded[i], threaded[j], sizeof(threaded[i])));
    if (argc == 2 && !strcmp(argv[1], "--hardware")) {
        uint64_t before, after; size_t length = sizeof(before);
        CHECK(sysctlbyname("kern.bcm2712_entropy_batches", &before, &length, NULL, 0) == 0);
        after = before;
        for (int i = 0; i < 60 && after == before; ++i) {
            usleep(100000); CHECK(getentropy(a, 256) == 0);
            length = sizeof(after);
            CHECK(sysctlbyname("kern.bcm2712_entropy_batches", &after, &length, NULL, 0) == 0);
        }
        CHECK(after > before);
        printf("RANDOM hardware reseed PASS: batches=%llu -> %llu\n", (unsigned long long)before, (unsigned long long)after);
    }
    puts("RANDOM APIs PASS: getentropy, random/urandom, arc4random, bounds, fork and threads");
    return 0;
}

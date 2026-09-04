/* Host services used only to compile the production runtime entropy driver tests. */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdatomic.h>
#include <setjmp.h>
typedef uintptr_t vm_offset_t;
typedef uintptr_t vm_size_t;
#define LCK_GRP_DECLARE(name, label) static int name
#define LCK_MTX_DECLARE(name, group) static int name
static bool lock_busy;
static inline void lck_mtx_lock(int *lock) { (void)lock; assert(!lock_busy); lock_busy = true; }
static inline void lck_mtx_unlock(int *lock) { (void)lock; assert(lock_busy); lock_busy = false; }
static inline bool lck_mtx_try_lock(int *lock) { (void)lock; if (lock_busy) return false; lock_busy = true; return true; }
#define os_atomic_store(p, v, order) atomic_store_explicit(p, v, memory_order_##order)
#define os_atomic_load(p, order) atomic_load_explicit(p, memory_order_##order)
#define NSEC_PER_SEC 1000000000
static uint64_t test_time;
static inline uint64_t mach_absolute_time(void) { return test_time; }
static inline void clock_interval_to_absolutetime_interval(unsigned n, unsigned scale, uint64_t *value)
{ *value = (uint64_t)n * scale; }
static inline void cc_clear(size_t size, void *data) { volatile unsigned char *p = data; while (size--) *p++ = 0; }
uint32_t entropy_test_read(void *, unsigned);
void entropy_test_write(void *, unsigned, uint32_t);
__attribute__((noreturn)) void panic(const char *, ...);

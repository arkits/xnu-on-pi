/* Host substitutes for kernel services; the provider source is not modified. */
#pragma once
#include <sys/types.h>
#include <stdbool.h>
#include <pthread.h>
#include <stdatomic.h>
#include <assert.h>
typedef pthread_mutex_t lck_mtx_t;
typedef int lck_grp_t;
#define LCK_GRP_DECLARE(name, label) static lck_grp_t name
#define LCK_ATTR_NULL NULL
extern atomic_uint test_lock_count;
extern bool test_force_contention;
static inline void lck_mtx_init(lck_mtx_t *lock, lck_grp_t *group, void *attr)
{ (void)group; (void)attr; assert(pthread_mutex_init(lock, NULL) == 0); }
static inline void lck_mtx_lock(lck_mtx_t *lock)
{ atomic_fetch_add(&test_lock_count, 1); assert(pthread_mutex_lock(lock) == 0); }
static inline void lck_mtx_unlock(lck_mtx_t *lock)
{ assert(pthread_mutex_unlock(lock) == 0); }
static inline bool lck_mtx_try_lock(lck_mtx_t *lock)
{ atomic_fetch_add(&test_lock_count, 1); return !test_force_contention && pthread_mutex_trylock(lock) == 0; }

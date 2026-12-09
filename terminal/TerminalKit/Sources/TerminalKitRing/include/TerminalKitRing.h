#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

// Atomics on memory shared between processes (the session's output ring, `SharedRing`). Swift's own atomics need
// storage they own; these work on any aligned address in a mapping.

static inline uint64_t tk_load_acquire_u64(const void *p) {
    return atomic_load_explicit((const _Atomic uint64_t *)p, memory_order_acquire);
}

static inline void tk_store_release_u64(void *p, uint64_t v) {
    atomic_store_explicit((_Atomic uint64_t *)p, v, memory_order_release);
}

static inline uint32_t tk_load_acquire_u32(const void *p) {
    return atomic_load_explicit((const _Atomic uint32_t *)p, memory_order_acquire);
}

static inline void tk_store_release_u32(void *p, uint32_t v) {
    atomic_store_explicit((_Atomic uint32_t *)p, v, memory_order_release);
}

/// Stores `v` and returns what was there.
static inline uint32_t tk_exchange_u32(void *p, uint32_t v) {
    return atomic_exchange_explicit((_Atomic uint32_t *)p, v, memory_order_acq_rel);
}

/// A full fence: orders a waiting flag's store before the next load of the other side's counter.
static inline void tk_fence(void) {
    atomic_thread_fence(memory_order_seq_cst);
}

/// A new POSIX shared memory object of `size` bytes, read-write, owner only, that no name reaches: created under a
/// random name with O_EXCL and unlinked at once. Returns the fd (close-on-exec), or -1 with errno set.
int tk_shm_create_anonymous(size_t size);

/// sendmsg of `len` bytes with `nfds` fds attached (SCM_RIGHTS). Returns bytes sent, or -1 with errno set.
ssize_t tk_send_with_fds(int sock, const void *buf, size_t len, const int *fds, int nfds);

/// recvmsg into `buf`; fds that came with it are stored in `fds` (up to `maxfds`, the rest closed), marked
/// close-on-exec, and counted in *nfds. Returns bytes read (0 at EOF), or -1 with errno set.
ssize_t tk_recv_with_fds(int sock, void *buf, size_t len, int *fds, int maxfds, int *nfds);

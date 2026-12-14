#ifndef NIB_HANG_PROBE_H
#define NIB_HANG_PROBE_H

#include <stdint.h>
#include <mach/mach.h>

/// The calling thread's mach port. Call it on the main thread once, to sample the main thread later.
mach_port_t nib_hang_current_thread(void);

/// Suspends `thread`, copies at most `max` code addresses of its call stack into `out` (the program counter first,
/// then the link register, then the return address of every frame on the frame pointer chain), and resumes it.
/// Pointer authentication bits are stripped. Returns the number of addresses written, or -1 when the thread could
/// not be suspended or its registers not read (it is resumed either way).
///
/// Safe against a thread stopped anywhere: while it is suspended this takes no lock and allocates nothing, and every
/// frame is read with `vm_read_overwrite`, which fails instead of faulting on a bad frame pointer. No signals.
/// Never call it on the calling thread.
int nib_hang_sample(mach_port_t thread, uintptr_t *out, int max);

/// The LC_UUID of the Mach-O image whose header is at `header` (as `dladdr`'s `dli_fbase`). Returns 1 when found.
int nib_hang_image_uuid(const void *header, uint8_t out[16]);

#endif

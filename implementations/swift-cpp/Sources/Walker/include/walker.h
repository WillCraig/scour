#ifndef SCOUR_WALKER_H
#define SCOUR_WALKER_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Walk `path` without following symlinks and without crossing the starting
// device. Returns a malloc'd, NUL-separated list of paths that could not be
// read (double-NUL terminated; empty string when there were none). Caller
// frees. *errors_len receives the byte length of the returned buffer.
// threads <= 0 means "choose from hardware_concurrency, bounded".
char *scour_walk(const char *path, int threads,
                 uint64_t *bytes_out, uint64_t *file_count_out,
                 int64_t *newest_mtime_out, uint64_t *errors_len_out);

// Optional throttled progress callback for long walks. Invoked from
// worker threads after at least ~2048 newly counted files or ~100ms
// elapsed (whichever comes first), with cumulative bytes/files so far
// and the directory most recently processed. `progress` may be NULL.
typedef void (*scour_progress_fn)(void *ctx, const char *current_path,
                                  uint64_t bytes_so_far, uint64_t files_so_far);

char *scour_walk_progress(const char *path, int threads,
                          scour_progress_fn progress, void *progress_ctx,
                          uint64_t *bytes_out, uint64_t *file_count_out,
                          int64_t *newest_mtime_out, uint64_t *errors_len_out);

#ifdef __cplusplus
}
#endif

#endif

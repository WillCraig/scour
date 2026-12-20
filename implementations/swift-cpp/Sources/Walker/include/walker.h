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
//
// Fail-closed device boundary: an entry whose device id is absent or cannot be
// determined is not counted and not descended into. Entries on a different
// device than the walk root (mount points) are likewise skipped entirely.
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

// Extended walk used by the Swift bridge.
//
// `test_device_overrides` is a test-seam-only string of `prefix=value` entries
// separated by `;` (`value` is an unsigned synthetic device id or `unknown`).
// Production callers pass NULL; the environment is only consulted by Swift
// under the compile-time SCOUR_TEST_SEAMS gate.
//
// *excluded_out receives a malloc'd, NUL-separated list of `code\tpath`
// entries (double-NUL style terminator; empty when none) for paths excluded by
// the device boundary: code "mount" for a different-device/mount entry and
// "unknown-device" for a missing/unavailable device id. Excluded paths are
// never walked, never counted, and never contribute to newest-mtime. Caller
// frees both returned buffers.
char *scour_walk_ex(const char *path, int threads,
                    scour_progress_fn progress, void *progress_ctx,
                    const char *test_device_overrides,
                    uint64_t *bytes_out, uint64_t *file_count_out,
                    int64_t *newest_mtime_out, uint64_t *errors_len_out,
                    char **excluded_out, uint64_t *excluded_len_out);

#ifdef __cplusplus
}
#endif

#endif

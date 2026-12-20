// C++20 directory walker: getattrlistbulk + bounded thread pool.
//
// Design notes (see docs/ARCHITECTURE.md):
// - getattrlistbulk(2) fetches name/type/mtime/devid/allocated-size for a
//   whole directory per syscall. Falls back to opendir/readdir/lstat per
//   directory if bulk reading fails, so correctness never depends on it.
// - Bounded thread pool (default: hardware concurrency, capped at 8) with a
//   work queue of directories; entries are aggregated into atomics.
// - Symlinks are never followed (objtype VLNK is counted for size but never
//   enqueued).
// - Fail-closed device boundary (#30): entries on a different device than the
//   walk root are excluded (not counted, not descended, no mtime), and if an
//   entry's device id is absent/unavailable it is also excluded fail-closed.
//   Excluded paths are returned to Swift so reporting can explain them. The
//   newest-mtime aggregate is only updated for entries that stay on-device.
// - Sizes are allocated bytes (ATTR_FILE_ALLOCSIZE), not apparent size.

#include "walker.h"

#include <sys/attr.h>
#include <sys/stat.h>
#include <sys/sysctl.h>

#include <dirent.h>
#include <fcntl.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {

constexpr uint32_t kObjReg = 1;  // VREG
constexpr uint32_t kObjDir = 2;  // VDIR
constexpr uint32_t kObjLnk = 5;  // VLNK

struct DevOverride {
    std::string prefix;
    bool unknown = false;
    dev_t dev = 0;
};

struct Task {
    std::string path;
    bool in_git_admin = false;  // under a .git directory: counts bytes, not age
};

struct Shared {
    std::deque<Task> queue;
    std::mutex mutex;
    std::condition_variable cv;
    uint64_t pending = 0;  // queued + in-flight tasks
    bool done = false;
    dev_t root_dev = 0;
    std::atomic<uint64_t> bytes{0};
    std::atomic<uint64_t> files{0};
    std::atomic<int64_t> newest{0};
    std::mutex errors_mutex;
    std::vector<std::string> errors;
    // Excluded device-boundary entries: (code, path) where code is "mount"
    // (different device / mount point) or "unknown-device" (device id not
    // available; failed closed).
    std::vector<std::pair<std::string, std::string>> excluded;
    std::vector<DevOverride> overrides;
    // Optional progress reporting (see walker.h). Emission is serialized
    // and throttled here so the callback can never measurably slow a walk.
    scour_progress_fn progress = nullptr;
    void *progress_ctx = nullptr;
    std::mutex progress_mutex;
    uint64_t last_emit_files = 0;
    std::chrono::steady_clock::time_point last_emit_time = std::chrono::steady_clock::now();
};

void note_error(Shared &s, const std::string &path) {
    std::lock_guard<std::mutex> lock(s.errors_mutex);
    if (s.errors.size() < 256) s.errors.push_back(path);
}

void note_excluded(Shared &s, const std::string &path, const char *code) {
    std::lock_guard<std::mutex> lock(s.errors_mutex);
    if (s.excluded.size() < 4096) s.excluded.emplace_back(code, path);
}

bool prefix_matches(const std::string &path, const std::string &prefix) {
    if (prefix == "/") return true;
    if (path == prefix) return true;
    return path.size() > prefix.size() && path.compare(0, prefix.size(), prefix) == 0 &&
           path[prefix.size()] == '/';
}

const DevOverride *find_override(const Shared &s, const std::string &path) {
    const DevOverride *best = nullptr;
    for (const auto &ov : s.overrides) {
        if (!prefix_matches(path, ov.prefix)) continue;
        if (best == nullptr || ov.prefix.size() >= best->prefix.size()) best = &ov;
    }
    return best;
}

void parse_overrides(Shared &s, const char *spec) {
    if (spec == nullptr || *spec == '\0') return;
    std::string str(spec);
    size_t start = 0;
    while (start <= str.size()) {
        size_t semi = str.find(';', start);
        std::string part = str.substr(start, semi == std::string::npos ? std::string::npos : semi - start);
        if (semi == std::string::npos) start = str.size() + 1;
        else start = semi + 1;
        if (part.empty()) continue;
        auto eq = part.find('=');
        if (eq == std::string::npos) continue;
        std::string prefix = part.substr(0, eq);
        std::string value = part.substr(eq + 1);
        if (prefix.empty()) continue;
        DevOverride ov;
        ov.prefix = prefix;
        if (value == "unknown") {
            ov.unknown = true;
        } else {
            char *end = nullptr;
            unsigned long long v = std::strtoull(value.c_str(), &end, 10);
            if (end == value.c_str() || (end != nullptr && *end != '\0')) continue;
            ov.dev = static_cast<dev_t>(v);
        }
        s.overrides.push_back(std::move(ov));
    }
}

void note_mtime(Shared &s, int64_t t) {
    int64_t cur = s.newest.load(std::memory_order_relaxed);
    while (t > cur && !s.newest.compare_exchange_weak(cur, t, std::memory_order_relaxed)) {
    }
}

// Emit at most one callback per ~2048 newly counted files or ~100ms
// (with new files counted), whichever comes first. Called by workers
// after each directory; the mutex serializes the check + callback, and
// the callback itself is a single formatted line on the Swift side.
void maybe_emit_progress(Shared &s, const std::string &current_dir) {
    if (!s.progress) return;
    std::lock_guard<std::mutex> lock(s.progress_mutex);
    uint64_t files = s.files.load(std::memory_order_relaxed);
    auto now = std::chrono::steady_clock::now();
    uint64_t since_files = files - s.last_emit_files;
    auto since_time = std::chrono::duration_cast<std::chrono::milliseconds>(now - s.last_emit_time).count();
    if (since_files >= 2048 || (since_time >= 100 && since_files > 0)) {
        s.last_emit_files = files;
        s.last_emit_time = now;
        s.progress(s.progress_ctx, current_dir.c_str(),
                   s.bytes.load(std::memory_order_relaxed), files);
    }
}

bool enqueue(Shared &s, std::string path, bool in_git_admin = false) {
    {
        std::lock_guard<std::mutex> lock(s.mutex);
        if (s.done) return false;
        s.queue.push_back(Task{std::move(path), in_git_admin});
        ++s.pending;
    }
    s.cv.notify_one();
    return true;
}

// Process one directory with getattrlistbulk. Returns false to request the
// lstat fallback for this directory.
bool process_bulk(Shared &s, const std::string &dir, bool in_git_admin) {
    int fd = ::open(dir.c_str(), O_RDONLY | O_DIRECTORY | O_NONBLOCK);
    if (fd < 0) {
        note_error(s, dir);
        return true;  // handled (as an error), no fallback useful
    }
    struct attrlist al{};
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_NAME | ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_OBJTYPE |
                    ATTR_CMN_MODTIME | ATTR_CMN_DEVID;
    al.fileattr = ATTR_FILE_ALLOCSIZE;
    // getattrlistbulk is incremental on the fd: repeated calls read the next
    // batch until it returns 0.
    std::vector<char> buf(256 * 1024);
    bool ok = true;
    for (;;) {
        int count = ::getattrlistbulk(fd, &al, buf.data(), buf.size(), 0);
        if (count < 0) {
            ok = false;
            break;
        }
        if (count == 0) break;
        char *p = buf.data();
        for (int i = 0; i < count; ++i) {
            uint32_t len = *reinterpret_cast<uint32_t *>(p);
            if (len < 32) { ok = false; break; }
            const uint32_t *ret = reinterpret_cast<const uint32_t *>(p + 4);
            const uint32_t returned_file = ret[3];
            const auto *ref = reinterpret_cast<const struct attrreference *>(p + 24);
            const char *name = reinterpret_cast<const char *>(ref) + ref->attr_dataoffset;
            // Common fields in bit order after name ref: DEVID(u32), OBJTYPE(u32), MODTIME(timespec)
            const uint32_t *w = reinterpret_cast<const uint32_t *>(p + 32);
            bool dev_known = (ret[0] & ATTR_CMN_DEVID) != 0;
            dev_t devid = dev_known ? static_cast<dev_t>(w[0]) : static_cast<dev_t>(0);
            uint32_t objtype = (ret[0] & ATTR_CMN_OBJTYPE) ? w[1] : 0;
            int64_t mtime = 0;
            if (ret[0] & ATTR_CMN_MODTIME) {
                const auto *ts = reinterpret_cast<const struct timespec *>(p + 40);
                mtime = static_cast<int64_t>(ts->tv_sec);
            }
            uint64_t alloc = 0;
            if (returned_file & ATTR_FILE_ALLOCSIZE) {
                alloc = *reinterpret_cast<const uint64_t *>(p + 56);
            }
            std::string childPath;
            bool haveChild = false;
            auto ensureChild = [&]() -> const std::string & {
                if (!haveChild) {
                    childPath = dir + "/" + name;
                    haveChild = true;
                }
                return childPath;
            };
            if (!s.overrides.empty()) {
                const DevOverride *ov = find_override(s, ensureChild());
                if (ov != nullptr) {
                    if (ov->unknown) {
                        dev_known = false;
                    } else {
                        dev_known = true;
                        devid = ov->dev;
                    }
                }
            }
            if (!dev_known) {
                // Fail closed: device identity unavailable — do not count,
                // do not descend, do not update newest mtime.
                note_excluded(s, ensureChild(), "unknown-device");
                p += len;
                continue;
            }
            if (devid != s.root_dev) {
                // Cross-device entry (mount point/firmlink): exclude entirely;
                // no mtime, no count, no descend.
                note_excluded(s, ensureChild(), "mount");
                p += len;
                continue;
            }
            if (!in_git_admin && std::strcmp(name, ".git") != 0) note_mtime(s, mtime);
            if (objtype == kObjReg) {
                s.bytes.fetch_add(alloc, std::memory_order_relaxed);
                s.files.fetch_add(1, std::memory_order_relaxed);
            } else if (objtype == kObjLnk) {
                s.bytes.fetch_add(alloc, std::memory_order_relaxed);
                // Symlinks are never followed and are not regular files.
            } else if (objtype == kObjDir) {
                enqueue(s, ensureChild(), in_git_admin || std::strcmp(name, ".git") == 0);
            }
            p += len;
        }
        if (!ok) break;
    }
    ::close(fd);
    return ok;
}

void process_fallback(Shared &s, const std::string &dir, bool in_git_admin) {
    DIR *d = ::opendir(dir.c_str());
    if (!d) {
        note_error(s, dir);
        return;
    }
    while (auto *ent = ::readdir(d)) {
        if (std::strcmp(ent->d_name, ".") == 0 || std::strcmp(ent->d_name, "..") == 0) continue;
        std::string child = dir + "/" + ent->d_name;
        struct stat st {};
        if (::lstat(child.c_str(), &st) != 0) {
            note_error(s, child);
            continue;
        }
        bool dev_known = true;
        dev_t dev = st.st_dev;
        if (!s.overrides.empty()) {
            const DevOverride *ov = find_override(s, child);
            if (ov != nullptr) {
                if (ov->unknown) {
                    dev_known = false;
                } else {
                    dev = ov->dev;
                }
            }
        }
        if (!dev_known) {
            note_excluded(s, child, "unknown-device");
            continue;
        }
        if (dev != s.root_dev) {
            note_excluded(s, child, "mount");
            continue;
        }
        if (!in_git_admin && std::strcmp(ent->d_name, ".git") != 0) {
            note_mtime(s, static_cast<int64_t>(st.st_mtime));
        }
        if (S_ISREG(st.st_mode)) {
            s.bytes.fetch_add(static_cast<uint64_t>(st.st_blocks) * 512, std::memory_order_relaxed);
            s.files.fetch_add(1, std::memory_order_relaxed);
        } else if (S_ISDIR(st.st_mode)) {
            enqueue(s, std::move(child), in_git_admin || std::strcmp(ent->d_name, ".git") == 0);
        } else if (S_ISLNK(st.st_mode)) {
            s.bytes.fetch_add(static_cast<uint64_t>(st.st_blocks) * 512, std::memory_order_relaxed);
        }
    }
    ::closedir(d);
}

void worker(Shared &s) {
    for (;;) {
        Task task;
        {
            std::unique_lock<std::mutex> lock(s.mutex);
            s.cv.wait(lock, [&] { return s.done || !s.queue.empty(); });
            if (s.queue.empty()) return;
            task = std::move(s.queue.front());
            s.queue.pop_front();
        }
        if (!process_bulk(s, task.path, task.in_git_admin)) process_fallback(s, task.path, task.in_git_admin);
        maybe_emit_progress(s, task.path);
        {
            std::lock_guard<std::mutex> lock(s.mutex);
            if (--s.pending == 0) {
                s.done = true;
                s.cv.notify_all();
            }
        }
    }
}

int choose_threads(int requested) {
    long n = 0;
    size_t sz = sizeof(n);
    if (::sysctlbyname("hw.perflevel0.physicalcpu", &n, &sz, nullptr, 0) != 0 || n <= 0) {
        unsigned hc = std::thread::hardware_concurrency();
        n = hc ? static_cast<long>(hc) : 4;
    }
    if (requested > 0) n = requested;
    if (n < 1) n = 1;
    if (n > 8) n = 8;
    return static_cast<int>(n);
}

char *pack_errors(Shared &s, uint64_t *len_out) {
    size_t total = 1;
    for (auto &e : s.errors) total += e.size() + 1;
    char *out = static_cast<char *>(std::malloc(total + 1));
    char *p = out;
    for (auto &e : s.errors) {
        std::memcpy(p, e.c_str(), e.size() + 1);
        p += e.size() + 1;
    }
    *p++ = '\0';
    *len_out = static_cast<uint64_t>(p - out);
    return out;
}

char *pack_excluded(Shared &s, uint64_t *len_out) {
    size_t total = 1;
    for (auto &e : s.excluded) total += e.first.size() + 1 + e.second.size() + 1;
    char *out = static_cast<char *>(std::malloc(total + 1));
    char *p = out;
    for (auto &e : s.excluded) {
        std::memcpy(p, e.first.c_str(), e.first.size());
        p += e.first.size();
        *p++ = '\t';
        std::memcpy(p, e.second.c_str(), e.second.size());
        p += e.second.size();
        *p++ = '\0';
    }
    *p++ = '\0';
    *len_out = static_cast<uint64_t>(p - out);
    return out;
}

}  // namespace

namespace {

char *walk_impl(const char *path, int threads, scour_progress_fn progress,
                void *progress_ctx, const char *test_device_overrides,
                uint64_t *bytes_out, uint64_t *file_count_out,
                int64_t *newest_mtime_out, uint64_t *errors_len_out,
                char **excluded_out, uint64_t *excluded_len_out) {
    Shared s;
    s.progress = progress;
    s.progress_ctx = progress_ctx;
    parse_overrides(s, test_device_overrides);
    struct stat st {};
    if (::lstat(path, &st) != 0) {
        note_error(s, path);
        *bytes_out = 0;
        *file_count_out = 0;
        *newest_mtime_out = 0;
        *excluded_out = pack_excluded(s, excluded_len_out);
        return pack_errors(s, errors_len_out);
    }
    bool root_dev_known = true;
    dev_t root_dev = st.st_dev;
    if (!s.overrides.empty()) {
        const DevOverride *ov = find_override(s, std::string(path));
        if (ov != nullptr) {
            if (ov->unknown) {
                root_dev_known = false;
            } else {
                root_dev = ov->dev;
            }
        }
    }
    if (!root_dev_known) {
        // Fail closed on an unknown root device identity: no walk, no count.
        note_error(s, path);
        *bytes_out = 0;
        *file_count_out = 0;
        *newest_mtime_out = 0;
        *excluded_out = pack_excluded(s, excluded_len_out);
        return pack_errors(s, errors_len_out);
    }
    s.root_dev = root_dev;
    note_mtime(s, static_cast<int64_t>(st.st_mtime));
    if (S_ISREG(st.st_mode)) {
        s.bytes.fetch_add(static_cast<uint64_t>(st.st_blocks) * 512, std::memory_order_relaxed);
        s.files.fetch_add(1, std::memory_order_relaxed);
    } else if (S_ISDIR(st.st_mode)) {
        int nthreads = choose_threads(threads);
        enqueue(s, path);
        std::vector<std::thread> pool;
        pool.reserve(nthreads);
        for (int i = 0; i < nthreads; ++i) pool.emplace_back(worker, std::ref(s));
        for (auto &t : pool) t.join();
    } else if (S_ISLNK(st.st_mode)) {
        s.bytes.fetch_add(static_cast<uint64_t>(st.st_blocks) * 512, std::memory_order_relaxed);
    }
    *bytes_out = s.bytes.load();
    *file_count_out = s.files.load();
    *newest_mtime_out = s.newest.load();
    *excluded_out = pack_excluded(s, excluded_len_out);
    return pack_errors(s, errors_len_out);
}

}  // namespace

extern "C" char *scour_walk(const char *path, int threads, uint64_t *bytes_out,
                            uint64_t *file_count_out, int64_t *newest_mtime_out,
                            uint64_t *errors_len_out) {
    char *excluded = nullptr;
    uint64_t excluded_len = 0;
    char *out = walk_impl(path, threads, nullptr, nullptr, nullptr, bytes_out,
                          file_count_out, newest_mtime_out, errors_len_out,
                          &excluded, &excluded_len);
    std::free(excluded);
    return out;
}

extern "C" char *scour_walk_progress(const char *path, int threads,
                                     scour_progress_fn progress, void *progress_ctx,
                                     uint64_t *bytes_out, uint64_t *file_count_out,
                                     int64_t *newest_mtime_out, uint64_t *errors_len_out) {
    char *excluded = nullptr;
    uint64_t excluded_len = 0;
    char *out = walk_impl(path, threads, progress, progress_ctx, nullptr, bytes_out,
                          file_count_out, newest_mtime_out, errors_len_out,
                          &excluded, &excluded_len);
    std::free(excluded);
    return out;
}

extern "C" char *scour_walk_ex(const char *path, int threads,
                               scour_progress_fn progress, void *progress_ctx,
                               const char *test_device_overrides,
                               uint64_t *bytes_out, uint64_t *file_count_out,
                               int64_t *newest_mtime_out, uint64_t *errors_len_out,
                               char **excluded_out, uint64_t *excluded_len_out) {
    return walk_impl(path, threads, progress, progress_ctx, test_device_overrides,
                     bytes_out, file_count_out, newest_mtime_out, errors_len_out,
                     excluded_out, excluded_len_out);
}

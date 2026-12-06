#include "ft_log.h"

#include <chrono>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <unordered_map>

#include <fcntl.h>
#include <unistd.h>

namespace ftorig {

namespace {
std::mutex g_log_mutex;
int g_log_fd = -1;
std::chrono::steady_clock::time_point g_log_t0 = std::chrono::steady_clock::now();
std::unordered_map<std::string, int> g_log_counts;

// Guest text arrives as CP949 (or with a 0x01 marker byte); keep the log valid UTF-8 by masking anything that is not.
std::string sanitize_utf8(const char* msg, size_t len) {
    std::string out;
    out.reserve(len);
    size_t i = 0;
    while (i < len) {
        unsigned char c = (unsigned char)msg[i];
        size_t n = c < 0x80 ? 1 : (c >> 5) == 6 ? 2 : (c >> 4) == 14 ? 3 : (c >> 3) == 30 ? 4 : 0;
        bool ok = n > 0 && i + n <= len;
        for (size_t k = 1; ok && k < n; ++k) ok = ((unsigned char)msg[i + k] & 0xC0) == 0x80;
        if (ok && n == 1 && c == '\n') {
            out += "\\n";
            ++i;
        } else if (!ok || (n == 1 && c < 0x20 && c != '\t')) {
            out.push_back(c == 0x01 ? '|' : '?');
            ++i;
        } else {
            out.append(msg + i, n);
            i += n;
        }
    }
    return out;
}

void write_locked(int level, const char* tag, const char* msg) {
    if (g_log_fd < 0) return;
    static const char kLv[] = {'D', 'I', 'W', 'E'};
    double t = std::chrono::duration<double>(std::chrono::steady_clock::now() - g_log_t0).count();
    char head[96];
    int n = std::snprintf(head, sizeof(head), "[%9.3f][%c][%s] ", t, kLv[level & 3], tag ? tag : "orig");
    std::string line(head, size_t(n > 0 ? n : 0));
    size_t len = std::strlen(msg);
    if (len > 3000) len = 3000;
    line += sanitize_utf8(msg, len);
    line.push_back('\n');
    ssize_t r = ::write(g_log_fd, line.data(), line.size());
    (void)r;
}
}  // namespace

void log_set_path(const char* path) {
    std::lock_guard<std::mutex> lk(g_log_mutex);
    if (g_log_fd >= 0) { ::close(g_log_fd); g_log_fd = -1; }
    g_log_counts.clear();
    if (!path || !*path) return;
    g_log_fd = ::open(path, O_WRONLY | O_APPEND | O_CREAT, 0644);
    g_log_t0 = std::chrono::steady_clock::now();
}

bool log_enabled() { return g_log_fd >= 0; }

void log_line(int level, const char* tag, const char* fmt, ...) {
    if (g_log_fd < 0) return;
    char buf[3200];
    va_list ap;
    va_start(ap, fmt);
    std::vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    std::lock_guard<std::mutex> lk(g_log_mutex);
    write_locked(level, tag, buf);
}

void log_limited(const char* tag, const std::string& key, int max_times, int level, const std::string& msg) {
    if (g_log_fd < 0) return;
    std::lock_guard<std::mutex> lk(g_log_mutex);
    int& c = g_log_counts[std::string(tag) + "|" + key];
    ++c;
    if (c <= max_times) {
        write_locked(level, tag, msg.c_str());
        if (c == max_times) write_locked(level, tag, ("(같은 종류 로그는 더 이상 쓰지 않아요: " + key + ")").c_str());
    }
}

}  // namespace ftorig

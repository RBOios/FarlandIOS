// Session log file shared with the Swift side (both append to the same file; every line is one write() on an O_APPEND fd).
#ifndef FT_LOG_H
#define FT_LOG_H

#include <cstdarg>
#include <string>

namespace ftorig {

enum LogLevel { LOG_DEBUG = 0, LOG_INFO = 1, LOG_WARN = 2, LOG_ERROR = 3 };

// Empty path / nullptr closes the log. The file is created when missing and appended to otherwise.
void log_set_path(const char* path);
bool log_enabled();
void log_line(int level, const char* tag, const char* fmt, ...) __attribute__((format(printf, 3, 4)));
// Like log_line, but the same (tag, key) is only written the first `max_times` times (then once "suppressed" note).
void log_limited(const char* tag, const std::string& key, int max_times, int level, const std::string& msg);

}  // namespace ftorig

#endif

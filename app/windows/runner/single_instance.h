#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

#include <cstddef>
#include <cstdint>
#include <set>
#include <string>
#include <vector>

// Single-instance handoff constants and wire codec for Windows SendTo (#490).
// Kept free of Windows headers so runner unit tests compile standalone.

inline constexpr const wchar_t* kSingleInstanceMutexName = L"Local\\Exansial.medXfer.SingleInstance";
inline constexpr const wchar_t* kMainWindowClassName = L"FLUTTER_RUNNER_WIN32_WINDOW";
inline constexpr const wchar_t* kMainWindowTitle = L"medXfer";
inline constexpr uintptr_t kCopyDataSharePathsMagic = 0x4D584652u;  // "MXFR"
inline constexpr size_t kMaxSharedPayloadBytes = 256 * 1024;
inline constexpr size_t kMaxSharedPaths = 1024;

inline std::vector<std::string> FilterForwardPaths(const std::vector<std::string>& args) {
  std::vector<std::string> out;
  std::set<std::string> seen;
  for (const auto& raw : args) {
    const auto first = raw.find_first_not_of(" \t\r\n");
    if (first == std::string::npos) continue;
    const auto last = raw.find_last_not_of(" \t\r\n");
    const std::string trimmed = raw.substr(first, last - first + 1);
    if (trimmed.empty() || trimmed[0] == '-') continue;
    if (seen.insert(trimmed).second) {
      out.push_back(trimmed);
      if (out.size() >= kMaxSharedPaths) break;
    }
  }
  return out;
}

// Encodes UTF-8 paths as NUL-terminated entries bounded by kMaxSharedPayloadBytes.
// Stops before appending any path that would exceed the cap so entries are never split.
inline std::vector<char> EncodeSharedPathsPayload(const std::vector<std::string>& paths) {
  std::vector<char> buf;
  for (const auto& path : FilterForwardPaths(paths)) {
    if (path.find('\0') != std::string::npos) continue;
    const size_t needed = path.size() + 1;
    if (needed > kMaxSharedPayloadBytes || buf.size() > kMaxSharedPayloadBytes - needed) {
      break;
    }
    buf.insert(buf.end(), path.begin(), path.end());
    buf.push_back('\0');
  }
  return buf;
}

inline std::vector<std::string> DecodeSharedPathsPayload(const void* data, size_t size) {
  if (data == nullptr || size == 0 || size > kMaxSharedPayloadBytes) return {};
  const auto* bytes = static_cast<const char*>(data);
  std::vector<std::string> raw;
  size_t start = 0;
  for (size_t i = 0; i < size; ++i) {
    if (bytes[i] == '\0') {
      if (i > start) raw.emplace_back(bytes + start, i - start);
      start = i + 1;
    }
  }
  if (start < size) raw.emplace_back(bytes + start, size - start);
  return FilterForwardPaths(raw);
}

#endif  // RUNNER_SINGLE_INSTANCE_H_

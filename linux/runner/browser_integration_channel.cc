#include "browser_integration_channel.h"

#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#include <string>

namespace {

// Retain the lock across the lifetime of the Linux runner. After a crash, the
// next runner can remove its predecessor's socket without disturbing a live app.
class BrowserEndpoint {
 public:
  ~BrowserEndpoint() {
    if (lock_fd_ < 0) return;
    unlink(path_.c_str());
    close(lock_fd_);
  }

  const std::string& Prepare() {
    if (lock_fd_ >= 0) return path_;
    const char* runtime = g_getenv("XDG_RUNTIME_DIR");
    if (runtime == nullptr || !g_path_is_absolute(runtime) ||
        !IsPrivateDirectory(runtime)) {
      return path_;
    }

    const std::string directory = std::string(runtime) + "/keestone-browser";
    if ((mkdir(directory.c_str(), 0700) != 0 && errno != EEXIST) ||
        !IsPrivateDirectory(directory.c_str())) {
      return path_;
    }

    const std::string path = directory + "/browser-v1.sock";
    if (path.size() >= sizeof(sockaddr_un::sun_path)) return path_;
    const std::string lock_path = directory + "/browser-v1.lock";
    const int fd = open(lock_path.c_str(), O_CREAT | O_NOFOLLOW | O_CLOEXEC |
                                              O_RDWR | O_NONBLOCK, 0600);
    if (fd < 0) return path_;
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) ||
        info.st_uid != getuid() || (info.st_mode & 0777) != 0600 ||
        flock(fd, LOCK_EX | LOCK_NB) != 0 ||
        (unlink(path.c_str()) != 0 && errno != ENOENT)) {
      close(fd);
      return path_;
    }
    lock_fd_ = fd;
    path_ = path;
    return path_;
  }

 private:
  static bool IsPrivateDirectory(const char* path) {
    struct stat info;
    return lstat(path, &info) == 0 && S_ISDIR(info.st_mode) &&
           info.st_uid == getuid() && (info.st_mode & 0777) == 0700;
  }

  int lock_fd_ = -1;
  std::string path_;
};

void HandleMethod(FlMethodChannel*, FlMethodCall* call, gpointer) {
  if (g_strcmp0(fl_method_call_get_name(call), "prepareEndpoint") != 0) {
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
    fl_method_call_respond(call, response, nullptr);
    return;
  }
  static BrowserEndpoint endpoint;
  const auto& path = endpoint.Prepare();
  if (path.empty()) {
    fl_method_call_respond_error(call, "endpoint_unavailable", nullptr, nullptr,
                                 nullptr);
    return;
  }
  g_autoptr(FlValue) result = fl_value_new_string(path.c_str());
  fl_method_call_respond_success(call, result, nullptr);
}

}  // namespace

void register_browser_integration_channel(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      messenger, "keestone/browser_integration", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, HandleMethod, nullptr,
                                            nullptr);
}

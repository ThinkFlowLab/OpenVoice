#include <atomic>
#include <cerrno>
#include <chrono>
#include <csignal>
#include <dlfcn.h>
#include <fcntl.h>
#include <map>
#include <spawn.h>
#include <stdexcept>
#include <string>
#include <sys/wait.h>
#include <thread>
#include <unistd.h>
#include <vector>
#include "node_api.h"

extern char **environ;
namespace {
std::atomic<pid_t> host_pid{0};
std::atomic<int> last_exit{-1};
int lifetime_write = -1;
std::thread reaper;

std::string String(napi_env env, napi_value value) {
    size_t size;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &size) != napi_ok || size == 0 || size > 4096)
        throw std::invalid_argument("Expected a non-empty application path");
    std::vector<char> text(size + 1);
    napi_get_value_string_utf8(env, value, text.data(), text.size(), &size);
    std::string result(text.data(), size);
    if (result[0] != '/' || result.find('\0') != std::string::npos)
        throw std::invalid_argument("Expected an absolute path without NUL");
    return result;
}

void Stop() {
    const pid_t pid = host_pid.load();
    if (pid > 0) kill(pid, SIGTERM);  // Python shuts down/reaps its workers before leaving the group.
    if (lifetime_write >= 0) { close(lifetime_write); lifetime_write = -1; }
}

void Cleanup(void *) {
    Stop();
    for (int i = 0; host_pid.load() > 0 && i < 70; ++i)
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
    const pid_t pid = host_pid.load();
    if (pid > 0) kill(-pid, SIGKILL);
    if (reaper.joinable()) reaper.join();
}

napi_value Start(napi_env env, napi_callback_info info) {
    try {
        napi_value args[2];
        size_t count = 2;
        if (napi_get_cb_info(env, info, &count, args, nullptr, nullptr) != napi_ok || count != 2)
            throw std::invalid_argument("Expected data directory and runtime directory");
        if (host_pid.load() != 0) throw std::runtime_error("Local Host is already running");
        if (reaper.joinable()) reaper.join();
        if (lifetime_write >= 0) { close(lifetime_write); lifetime_write = -1; }
        const std::string data = String(env, args[0]), runtime = String(env, args[1]);
        Dl_info location{};
        if (!dladdr(reinterpret_cast<void *>(&Start), &location)) throw std::runtime_error("Native library location unavailable");
        std::string native(location.dli_fname);
        if (native.empty() || native[0] != '/' || native.rfind('/') == std::string::npos)
            throw std::runtime_error("Native library path is not absolute");
        native = native.substr(0, native.rfind('/'));
        const int log = open((data + "/host.log").c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
        if (log < 0) throw std::runtime_error("Cannot open Host log");
        int lifetime[2];
        if (pipe2(lifetime, O_CLOEXEC) != 0) { close(log); throw std::runtime_error("Cannot create lifetime pipe"); }
        // Only the read end survives exec; EOF tells Python that the app process has gone away.
        if (fcntl(lifetime[0], F_SETFD, 0) == -1) {
            close(log); close(lifetime[0]); close(lifetime[1]);
            throw std::runtime_error("Cannot prepare lifetime pipe");
        }
        std::vector<std::string> arguments{native + "/openvoice-python", "-s", "-B", "-u",
            runtime + "/app/host/harmonyos/bootstrap.py", "--native-dir", native, "--data-dir", data,
            "--lifetime-fd", std::to_string(lifetime[0])};
        std::vector<char *> argv;
        for (auto &arg : arguments) argv.push_back(arg.data());
        argv.push_back(nullptr);
        std::map<std::string, std::string> vars;
        for (char **p = environ; *p; ++p) {
            std::string value(*p);
            const auto equal = value.find('=');
            vars[value.substr(0, equal)] = value.substr(equal + 1);
        }
        vars["PYTHONHOME"] = runtime + "/python";
        vars["PYTHONPATH"] = native;
        vars["LD_LIBRARY_PATH"] = native;
        vars["TMPDIR"] = data;
        std::vector<std::string> environment;
        for (auto &item : vars) environment.push_back(item.first + "=" + item.second);
        std::vector<char *> envp;
        for (auto &item : environment) envp.push_back(item.data());
        envp.push_back(nullptr);
        posix_spawn_file_actions_t actions;
        posix_spawnattr_t attr;
        int rc = posix_spawn_file_actions_init(&actions);
        bool have_actions = rc == 0, have_attr = false;
        if (!rc) rc = posix_spawnattr_init(&attr);
        have_attr = have_actions && rc == 0;
        if (!rc) rc = posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);
        if (!rc) rc = posix_spawnattr_setpgroup(&attr, 0);
        if (!rc) rc = posix_spawn_file_actions_adddup2(&actions, log, STDOUT_FILENO);
        if (!rc) rc = posix_spawn_file_actions_adddup2(&actions, log, STDERR_FILENO);
        if (!rc) rc = posix_spawn_file_actions_addclose(&actions, log);
        if (!rc) rc = posix_spawn_file_actions_addclose(&actions, lifetime[1]);
        // Models never read the app's stdin.
        if (!rc) rc = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
        pid_t pid = 0;
        if (!rc) rc = posix_spawn(&pid, arguments[0].c_str(), &actions, &attr, argv.data(), envp.data());
        if (have_attr) posix_spawnattr_destroy(&attr);
        if (have_actions) posix_spawn_file_actions_destroy(&actions);
        close(log);
        close(lifetime[0]);
        if (rc) {
            close(lifetime[1]);
            throw std::runtime_error("OHOS CPython posix_spawn failed: " + std::to_string(rc));
        }
        lifetime_write = lifetime[1];
        last_exit.store(-1);
        host_pid.store(pid);
        try {
          reaper = std::thread([pid]() {
            int status = 0;
            pid_t result;
            do { result = waitpid(pid, &status, 0); } while (result < 0 && errno == EINTR);
            // Reap our direct child; terminate any surviving model process in its dedicated group.
            kill(-pid, SIGKILL);
            last_exit.store(result < 0 ? -2 : WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status));
            host_pid.store(0);
          });
        } catch (...) {
            kill(-pid, SIGKILL);
            int status;
            while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
            close(lifetime_write);
            lifetime_write = -1;
            host_pid.store(0);
            throw;
        }
        napi_value result;
        napi_create_int32(env, pid, &result);
        return result;
    } catch (const std::exception &error) {
        napi_throw_error(env, nullptr, error.what());
        return nullptr;
    }
}

napi_value Status(napi_env env, napi_callback_info) {
    napi_value result, pid, code;
    napi_create_object(env, &result);
    napi_create_int32(env, host_pid.load(), &pid);
    napi_create_int32(env, last_exit.load(), &code);
    napi_set_named_property(env, result, "pid", pid);
    napi_set_named_property(env, result, "exitCode", code);
    return result;
}
napi_value StopHost(napi_env env, napi_callback_info) {
    Stop();
    napi_value result;
    napi_get_undefined(env, &result);
    return result;
}
napi_value Initialize(napi_env env, napi_value exports) {
    napi_property_descriptor properties[] = {
        {"startHost", nullptr, Start, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stopHost", nullptr, StopHost, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"hostStatus", nullptr, Status, nullptr, nullptr, nullptr, napi_default, nullptr}};
    napi_define_properties(env, exports, 3, properties);
    napi_add_env_cleanup_hook(env, Cleanup, nullptr);
    return exports;
}
napi_module module{1, 0, nullptr, Initialize, "hostruntime", nullptr, {nullptr, nullptr, nullptr, nullptr}};
}
extern "C" __attribute__((constructor)) void RegisterHostRuntimeModule() { napi_module_register(&module); }

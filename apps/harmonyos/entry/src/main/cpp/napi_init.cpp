#include <chrono>
#include <cstdint>
#include <mutex>

#include "multimodalinput/oh_input_manager.h"
#include "node_api.h"

namespace {

std::mutex authorizationMutex;
napi_threadsafe_function authorizationCallback = nullptr;
napi_env authorizationOwner = nullptr;

void ClearAuthorizationCallback(void* owner)
{
    std::lock_guard<std::mutex> lock(authorizationMutex);
    if (authorizationCallback && authorizationOwner == owner) {
        napi_release_threadsafe_function(authorizationCallback, napi_tsfn_abort);
        authorizationCallback = nullptr;
        authorizationOwner = nullptr;
    }
}

void OnInjectionAuthorization(Input_InjectionStatus status)
{
    std::lock_guard<std::mutex> lock(authorizationMutex);
    if (!authorizationCallback) { return; }
    auto* value = new int32_t(status);
    if (napi_call_threadsafe_function(authorizationCallback, value, napi_tsfn_nonblocking) != napi_ok) {
        delete value;
    }
}

napi_value Int32(napi_env env, int32_t value)
{
    napi_value result = nullptr;
    napi_create_int32(env, value, &result);
    return result;
}

napi_value RequestInjectionAuthorization(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value callback = nullptr;
    napi_get_cb_info(env, info, &argc, &callback, nullptr, nullptr);
    napi_valuetype type = napi_undefined;
    if (argc != 1 || napi_typeof(env, callback, &type) != napi_ok || type != napi_function) {
        napi_throw_type_error(env, nullptr, "An authorization callback is required");
        return nullptr;
    }
    napi_value name = nullptr;
    napi_create_string_utf8(env, "InputInjectionAuthorization", NAPI_AUTO_LENGTH, &name);
    {
        std::lock_guard<std::mutex> lock(authorizationMutex);
        if (authorizationCallback) {
            napi_release_threadsafe_function(authorizationCallback, napi_tsfn_abort);
            authorizationCallback = nullptr;
            authorizationOwner = nullptr;
        }
        const napi_status result = napi_create_threadsafe_function(env, callback, nullptr, name, 0, 1,
            nullptr, nullptr, nullptr,
            [](napi_env callbackEnv, napi_value function, void*, void* data) {
                auto* status = static_cast<int32_t*>(data);
                if (callbackEnv && function) {
                    napi_value value = Int32(callbackEnv, *status);
                    napi_value receiver = nullptr;
                    napi_get_undefined(callbackEnv, &receiver);
                    napi_call_function(callbackEnv, receiver, function, 1, &value, nullptr);
                }
                delete status;
            }, &authorizationCallback);
        if (result != napi_ok) {
            napi_throw_error(env, nullptr, "Unable to create input authorization callback");
            return nullptr;
        }
        authorizationOwner = env;
        napi_unref_threadsafe_function(env, authorizationCallback);
    }
    return Int32(env, OH_Input_RequestInjection(OnInjectionAuthorization));
}

napi_value GetInjectionStatus(napi_env env, napi_callback_info info)
{
    (void)info;
    Input_InjectionStatus injectionStatus = UNAUTHORIZED;
    const Input_Result result = OH_Input_QueryAuthorizedStatus(&injectionStatus);
    napi_value value = nullptr;
    napi_create_object(env, &value);
    napi_set_named_property(env, value, "result", Int32(env, result));
    napi_set_named_property(env, value, "status", Int32(env, injectionStatus));
    return value;
}

int32_t InjectKey(int32_t keyCode, Input_KeyEventAction action)
{
    Input_KeyEvent* event = OH_Input_CreateKeyEvent();
    if (event == nullptr) {
        return INPUT_SERVICE_EXCEPTION;
    }

    const auto now = std::chrono::steady_clock::now().time_since_epoch();
    const int64_t actionTime = std::chrono::duration_cast<std::chrono::microseconds>(now).count();
    OH_Input_SetKeyEventKeyCode(event, keyCode);
    OH_Input_SetKeyEventAction(event, action);
    OH_Input_SetKeyEventActionTime(event, actionTime);
    const int32_t result = OH_Input_InjectKeyEvent(event);
    OH_Input_DestroyKeyEvent(&event);
    return result;
}

napi_value InjectCtrlV(napi_env env, napi_callback_info info)
{
    (void)info;
    const int32_t controlDown = InjectKey(KEYCODE_CTRL_LEFT, KEY_ACTION_DOWN);
    if (controlDown != INPUT_SUCCESS) {
        return Int32(env, controlDown);
    }

    const int32_t vDown = InjectKey(KEYCODE_V, KEY_ACTION_DOWN);
    const int32_t vUp = vDown == INPUT_SUCCESS ? InjectKey(KEYCODE_V, KEY_ACTION_UP) : vDown;
    const int32_t controlUp = InjectKey(KEYCODE_CTRL_LEFT, KEY_ACTION_UP);
    if (vDown != INPUT_SUCCESS) {
        return Int32(env, vDown);
    }
    if (vUp != INPUT_SUCCESS) {
        return Int32(env, vUp);
    }
    return Int32(env, controlUp);
}

napi_value Initialize(napi_env env, napi_value exports)
{
    napi_add_env_cleanup_hook(env, ClearAuthorizationCallback, env);
    const napi_property_descriptor properties[] = {
        { "requestInjectionAuthorization", nullptr, RequestInjectionAuthorization, nullptr, nullptr, nullptr,
          napi_default, nullptr },
        { "getInjectionStatus", nullptr, GetInjectionStatus, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "injectCtrlV", nullptr, InjectCtrlV, nullptr, nullptr, nullptr, napi_default, nullptr }
    };
    napi_define_properties(env, exports, sizeof(properties) / sizeof(properties[0]), properties);
    return exports;
}

napi_module module = {
    1,
    0,
    nullptr,
    Initialize,
    "textinject",
    nullptr,
    { nullptr, nullptr, nullptr, nullptr }
};

} // namespace

extern "C" __attribute__((constructor)) void RegisterTextInjectModule()
{
    napi_module_register(&module);
}

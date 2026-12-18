// Compile on Linux with the public OHOS SDK include directory supplied via -idirafter.
// Include production code directly; only the N-API/InputKit boundary is simulated.
#define __availability__(...)
#include <cassert>
#include <cstdio>
#include <vector>
#include "../entry/src/main/cpp/napi_init.cpp"

struct napi_env__ { void (*cleanup)(void*) = nullptr; void* token = nullptr; int updates = 0; int last = -1; };
struct napi_value__ { int32_t value = 0; };
struct napi_threadsafe_function__ {
    napi_env owner;
    napi_threadsafe_function_call_js deliver;
    int releases = 0;
};
static napi_value__ callbackValue, integerValue;
static std::vector<napi_threadsafe_function> functions;
static Input_InjectAuthorizeCallback authorizationUpdate;

napi_status napi_add_env_cleanup_hook(napi_env env, void (*hook)(void*), void* data)
{ env->cleanup = hook; env->token = data; return napi_ok; }
napi_status napi_define_properties(napi_env, napi_value, size_t, const napi_property_descriptor*) { return napi_ok; }
void napi_module_register(napi_module*) {}
napi_status napi_get_cb_info(napi_env, napi_callback_info, size_t* argc, napi_value* argv, napi_value*, void**)
{ *argc = 1; *argv = &callbackValue; return napi_ok; }
napi_status napi_typeof(napi_env, napi_value, napi_valuetype* type) { *type = napi_function; return napi_ok; }
napi_status napi_create_string_utf8(napi_env, const char*, size_t, napi_value* result)
{ *result = &callbackValue; return napi_ok; }
napi_status napi_create_int32(napi_env, int32_t value, napi_value* result)
{ integerValue.value = value; *result = &integerValue; return napi_ok; }
napi_status napi_get_undefined(napi_env, napi_value* result) { *result = nullptr; return napi_ok; }
napi_status napi_create_object(napi_env, napi_value* result) { *result = &callbackValue; return napi_ok; }
napi_status napi_set_named_property(napi_env, napi_value, const char*, napi_value) { return napi_ok; }
napi_status napi_throw_error(napi_env, const char*, const char*) { assert(false); return napi_ok; }
napi_status napi_throw_type_error(napi_env, const char*, const char*) { assert(false); return napi_ok; }
napi_status napi_call_function(napi_env env, napi_value, napi_value, size_t argc, const napi_value* argv, napi_value*)
{ assert(argc == 1); env->updates++; env->last = argv[0]->value; return napi_ok; }
napi_status napi_create_threadsafe_function(napi_env env, napi_value, napi_value, napi_value, size_t, size_t,
    void*, napi_finalize, void*, napi_threadsafe_function_call_js deliver, napi_threadsafe_function* result)
{ *result = new napi_threadsafe_function__{env, deliver}; functions.push_back(*result); return napi_ok; }
napi_status napi_unref_threadsafe_function(napi_env env, napi_threadsafe_function fn)
{ assert(env == fn->owner); return napi_ok; }
napi_status napi_release_threadsafe_function(napi_threadsafe_function fn, napi_threadsafe_function_release_mode mode)
{ assert(mode == napi_tsfn_abort); assert(++fn->releases == 1); return napi_ok; }
napi_status napi_call_threadsafe_function(napi_threadsafe_function fn, void* data, napi_threadsafe_function_call_mode)
{ assert(fn->releases == 0); fn->deliver(fn->owner, &callbackValue, nullptr, data); return napi_ok; }
Input_Result OH_Input_RequestInjection(Input_InjectAuthorizeCallback callback)
{ authorizationUpdate = callback; return INPUT_SUCCESS; }
Input_Result OH_Input_QueryAuthorizedStatus(Input_InjectionStatus* status) { *status = UNAUTHORIZED; return INPUT_SUCCESS; }
Input_KeyEvent* OH_Input_CreateKeyEvent() { return nullptr; }
void OH_Input_DestroyKeyEvent(Input_KeyEvent**) {}
void OH_Input_SetKeyEventKeyCode(Input_KeyEvent*, int32_t) {}
void OH_Input_SetKeyEventAction(Input_KeyEvent*, int32_t) {}
void OH_Input_SetKeyEventActionTime(Input_KeyEvent*, int64_t) {}
int32_t OH_Input_InjectKeyEvent(const Input_KeyEvent*) { return INPUT_SUCCESS; }

static void verify(bool replace, bool sameOwner)
{
    napi_env__ a, b;
    Initialize(&a, nullptr);
    Initialize(&b, nullptr);
    const auto first = functions.size();
    if (replace) RequestInjectionAuthorization(sameOwner ? &b : &a, nullptr);
    RequestInjectionAuthorization(&b, nullptr);
    const auto current = functions.back();
    if (replace) assert(functions[first]->releases == 1);
    a.cleanup(a.token);
    assert(current->releases == 0);
    authorizationUpdate(static_cast<Input_InjectionStatus>(2));
    assert(a.updates == 0 && b.updates == 1 && b.last == 2);
    b.cleanup(b.token);
    assert(current->releases == 1 && authorizationCallback == nullptr);
    b.cleanup(b.token);  // Cleanup is idempotent; no double release.
    authorizationUpdate(static_cast<Input_InjectionStatus>(0));
    assert(b.updates == 1 && current->releases == 1);
    for (size_t i = first; i < functions.size(); ++i) {
        assert(functions[i]->releases == 1);
        delete functions[i];
    }
    functions.resize(first);
}

int main()
{
    verify(false, false); // A's cleanup must not release B's callback.
    verify(true, false);  // Replacing A with B releases A and transfers ownership.
    verify(true, true);   // Repeated registration in B releases only the replaced callback.
    std::puts("3 native callback ownership scenarios passed");
}

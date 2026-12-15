// Per-stream Silero v5 state, matching host/sessions/vad.py exactly.
#include <onnxruntime_cxx_api.h>
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
thread_local std::string last_error;
struct Vad {
    Ort::Env env{ORT_LOGGING_LEVEL_WARNING, "OpenVoiceVAD"};
    Ort::Session session{nullptr};
    Ort::MemoryInfo memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    std::array<float, 576> input{};
    std::array<float, 256> state{};
    explicit Vad(const char *path) {
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(1);
        options.SetInterOpNumThreads(1);
        session = Ort::Session(env, std::filesystem::u8path(path).c_str(), options);
    }
};
}

extern "C" {
const char *openvoice_vad_error() { return last_error.c_str(); }
void *openvoice_vad_create(const char *path) {
    try {
        if (!path || !*path) throw std::invalid_argument("Missing Silero model path");
        return new Vad(path);
    } catch (const std::exception &e) { last_error = e.what(); return nullptr; }
}
void openvoice_vad_destroy(void *handle) { delete static_cast<Vad *>(handle); }
int openvoice_vad_reset(void *handle) {
    if (!handle) { last_error = "Invalid VAD handle"; return -1; }
    auto &vad = *static_cast<Vad *>(handle);
    vad.input.fill(0);
    vad.state.fill(0);
    return 0;
}
int openvoice_vad_score(void *handle, const unsigned char *pcm, size_t bytes, float *score) {
    try {
        if (!handle || !pcm || bytes != 1024 || !score)
            throw std::invalid_argument("Expected one 512-sample PCM16 LE chunk");
        auto &vad = *static_cast<Vad *>(handle);
        for (size_t i = 0; i < 512; ++i) {
            const auto sample = static_cast<int16_t>(uint16_t(pcm[i*2]) | (uint16_t(pcm[i*2+1]) << 8));
            vad.input[64+i] = sample / 32768.0f;
        }
        const std::array<int64_t, 2> input_shape{1, 576};
        const std::array<int64_t, 3> state_shape{2, 1, 128};
        int64_t sr = 16000;
        std::array<Ort::Value, 3> inputs{
            Ort::Value::CreateTensor<float>(vad.memory, vad.input.data(), vad.input.size(), input_shape.data(), 2),
            Ort::Value::CreateTensor<float>(vad.memory, vad.state.data(), vad.state.size(), state_shape.data(), 3),
            Ort::Value::CreateTensor<int64_t>(vad.memory, &sr, 1, nullptr, 0)};
        const char *names[] = {"input", "state", "sr"};
        const char *outputs[] = {"output", "stateN"};
        auto result = vad.session.Run(Ort::RunOptions{nullptr}, names, inputs.data(), 3, outputs, 2);
        if (result[0].GetTensorTypeAndShapeInfo().GetShape() != std::vector<int64_t>{1, 1} ||
            result[1].GetTensorTypeAndShapeInfo().GetShape() != std::vector<int64_t>{2, 1, 128})
            throw std::runtime_error("Unexpected Silero output shape");
        *score = result[0].GetTensorData<float>()[0];
        std::copy_n(result[1].GetTensorData<float>(), 256, vad.state.data());
        std::copy_n(vad.input.data()+512, 64, vad.input.data());
        return 0;
    } catch (const std::exception &e) { last_error = e.what(); return -1; }
}
}

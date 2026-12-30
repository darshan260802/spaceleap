#include "onnx.h"
#include "onnxruntime/onnxruntime_c_api.h"
#include <dlfcn.h>

enum { MOST = 8 };
static const OrtApi *api;
static OrtEnv *env;
static OrtMemoryInfo *memory;

/// True when it went well.
static bool ok(OrtStatus *status) {
    if (!status) return true;
    api->ReleaseStatus(status);
    return false;
}

bool onnx_open(const char *library) {
    if (memory) return true;
    void *handle = dlopen(library, RTLD_NOW | RTLD_LOCAL);
    if (!handle) return false;
    const OrtApiBase *(*base)(void) = (const OrtApiBase *(*)(void))dlsym(handle, "OrtGetApiBase");
    api = base ? base()->GetApi(ORT_API_VERSION) : NULL;
    return api && ok(api->CreateEnv(ORT_LOGGING_LEVEL_FATAL, "voice", &env)) && ok(api->DisableTelemetryEvents(env))
        && ok(api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memory));
}

void *onnx_load(const char *model, int threads) {
    OrtSessionOptions *options = NULL;
    OrtSession *session = NULL;
    if (!memory || !ok(api->CreateSessionOptions(&options))) return NULL;
    bool ready = ok(api->SetIntraOpNumThreads(options, threads)) && ok(api->SetInterOpNumThreads(options, 1))
        // Waiting threads would otherwise keep the processor busy between two sentences.
        && ok(api->AddSessionConfigEntry(options, "session.intra_op.allow_spinning", "0"))
        && ok(api->CreateSession(env, model, options, &session));
    api->ReleaseSessionOptions(options);
    return ready ? session : NULL;
}

void onnx_unload(void *session) {
    if (session) api->ReleaseSession(session);
}

static bool copy(OrtValue *value, onnx_output *output) {
    OrtTensorTypeAndShapeInfo *info = NULL;
    float *data = NULL;
    if (!ok(api->GetTensorTypeAndShape(value, &info))) return false;
    ONNXTensorElementDataType type = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED;
    bool ready = ok(api->GetTensorElementType(info, &type)) && type == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT
        && ok(api->GetTensorShapeElementCount(info, &output->count)) && ok(api->GetTensorMutableData(value, (void **)&data));
    api->ReleaseTensorTypeAndShapeInfo(info);
    if (!ready || !(output->data = malloc(output->count * sizeof(float) + 1))) return false;
    memcpy(output->data, data, output->count * sizeof(float));
    return true;
}

bool onnx_run(void *session, const onnx_input *inputs, size_t input_count, const char *const *output_names, onnx_output *outputs, size_t output_count) {
    if (!session || input_count > MOST || output_count > MOST) return false;
    OrtValue *in[MOST] = {0}, *out[MOST] = {0};
    const char *names[MOST];
    bool ready = true;
    for (size_t i = 0; i < output_count; i++) outputs[i] = (onnx_output){0};
    for (size_t i = 0; ready && i < input_count; i++) {
        size_t bytes = inputs[i].is_integer ? sizeof(int64_t) : sizeof(float);
        for (size_t d = 0; d < inputs[i].rank; d++) bytes *= (size_t)inputs[i].shape[d];
        names[i] = inputs[i].name;
        ready = ok(api->CreateTensorWithDataAsOrtValue(memory, (void *)inputs[i].data, bytes, inputs[i].shape, inputs[i].rank,
                                                       inputs[i].is_integer ? ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64 : ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[i]));
    }
    ready = ready && ok(api->Run(session, NULL, names, (const OrtValue *const *)in, input_count, output_names, output_count, out));
    for (size_t i = 0; ready && i < output_count; i++) ready = copy(out[i], &outputs[i]);
    for (size_t i = 0; i < input_count; i++) if (in[i]) api->ReleaseValue(in[i]);
    for (size_t i = 0; i < output_count; i++) {
        if (out[i]) api->ReleaseValue(out[i]);
        if (!ready) { free(outputs[i].data); outputs[i] = (onnx_output){0}; }
    }
    return ready;
}

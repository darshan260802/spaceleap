// The few calls of ONNX Runtime that the voices of Indian languages need. The library is loaded when the first of them speaks.
#ifndef SPACELEAP_ONNX_H
#define SPACELEAP_ONNX_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    const char *name;
    /// `float`, or `int64_t` with `is_integer`.
    const void *data;
    const int64_t *shape;
    size_t rank;
    bool is_integer;
} onnx_input;

typedef struct {
    /// Give it back with `free`.
    float *data;
    size_t count;
} onnx_output;

/// Loads the library. False when it is missing or another version.
bool onnx_open(const char *library);
/// Null when the model can't be read.
void *onnx_load(const char *model, int threads);
void onnx_unload(void *session);
bool onnx_run(void *session, const onnx_input *inputs, size_t input_count, const char *const *output_names, onnx_output *outputs, size_t output_count);
#endif

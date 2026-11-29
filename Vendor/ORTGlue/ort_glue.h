// ort_glue.h  (PhotoLab P22 spike) - a small C door to onnxruntime's C API, for Swift.
// Asks for API version 8 (onnxruntime 1.8): 1.8.1 itself on Intel (10.13), newer runtimes on arm64
// answer the same version. CPU only.
#ifndef PL_ORT_GLUE_H
#define PL_ORT_GLUE_H
#include <stdint.h>

/// The runtime's version ("1.8.1"), or NULL when it can't give API version 8.
const char *pl_ort_version(void);
/// A session for one model file; NULL + err on failure.
void *pl_ort_open(const char *path, int threads, char *err, int errlen);
/// Inputs / outputs of a session.
int pl_ort_input_count(void *s);
int pl_ort_output_count(void *s);
/// Run with one float input (NCHW). Each output is copied into a malloc'd buffer (outs[i],
/// sizes[i] floats); free them with pl_ort_free. Returns 0, or -1 + err.
int pl_ort_run(void *s, const float *input, const int64_t *shape, int ndim,
               float **outs, int64_t *sizes, int maxouts, char *err, int errlen);
void pl_ort_free(float *p);
void pl_ort_close(void *s);
#endif

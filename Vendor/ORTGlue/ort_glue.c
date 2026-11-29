// ort_glue.c  (PhotoLab P22) - see ort_glue.h.
// Built with -DPL_NO_ORT when onnxruntime is not there (tools/fetch_onnxruntime.sh not run): every
// call then says "no engine" and PhotoLab works without faces.
#include "ort_glue.h"
#ifdef PL_NO_ORT
#include <stdio.h>
const char *pl_ort_version(void) { return 0; }
void *pl_ort_open(const char *path, int threads, char *err, int errlen) { (void)path; (void)threads; if (err && errlen > 0) snprintf(err, (size_t)errlen, "this build has no face engine (onnxruntime)"); return 0; }
int pl_ort_input_count(void *s) { (void)s; return 0; }
int pl_ort_output_count(void *s) { (void)s; return 0; }
int pl_ort_run(void *s, const float *i, const int64_t *sh, int nd, float **o, int64_t *z, int m, char *err, int errlen) { (void)s; (void)i; (void)sh; (void)nd; (void)o; (void)z; (void)m; if (err && errlen > 0) snprintf(err, (size_t)errlen, "no face engine"); return -1; }
void pl_ort_free(float *p) { (void)p; }
void pl_ort_close(void *s) { (void)s; }
#else
#include "onnxruntime_c_api.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#define PL_ORT_API 8

static const OrtApi *api = NULL;
static OrtEnv *env = NULL;

typedef struct {
    OrtSession *session;
    char **inNames; size_t nIn;
    char **outNames; size_t nOut;
} PLSession;

/// A status we can only drop (it is released).
static void ignore(OrtStatus *st) { if (st) api->ReleaseStatus(st); }

static int fail(OrtStatus *st, char *err, int errlen) {
    if (!st) return 0;
    if (err && errlen > 0) snprintf(err, (size_t)errlen, "%s", api->GetErrorMessage(st));
    api->ReleaseStatus(st);
    return -1;
}

static int setup(char *err, int errlen) {
    if (api && env) return 0;
    const OrtApiBase *base = OrtGetApiBase();
    if (!base) { if (err) snprintf(err, (size_t)errlen, "no onnxruntime"); return -1; }
    api = base->GetApi(PL_ORT_API);
    if (!api) { if (err) snprintf(err, (size_t)errlen, "onnxruntime %s does not offer API version %d", base->GetVersionString(), PL_ORT_API); return -1; }
    return fail(api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "photolab", &env), err, errlen);
}

const char *pl_ort_version(void) {
    const OrtApiBase *base = OrtGetApiBase();
    if (!base || !base->GetApi(PL_ORT_API)) return NULL;
    return base->GetVersionString();
}

void *pl_ort_open(const char *path, int threads, char *err, int errlen) {
    if (setup(err, errlen) != 0) return NULL;
    OrtSessionOptions *o = NULL;
    if (fail(api->CreateSessionOptions(&o), err, errlen)) return NULL;
    if (threads > 0) ignore(api->SetIntraOpNumThreads(o, threads));
    ignore(api->SetSessionGraphOptimizationLevel(o, ORT_ENABLE_ALL));
    PLSession *s = calloc(1, sizeof(PLSession));
    OrtStatus *st = api->CreateSession(env, path, o, &s->session);
    api->ReleaseSessionOptions(o);
    if (fail(st, err, errlen)) { free(s); return NULL; }
    OrtAllocator *al = NULL;
    ignore(api->GetAllocatorWithDefaultOptions(&al));
    ignore(api->SessionGetInputCount(s->session, &s->nIn));
    ignore(api->SessionGetOutputCount(s->session, &s->nOut));
    s->inNames = calloc(s->nIn, sizeof(char *));
    s->outNames = calloc(s->nOut, sizeof(char *));
    for (size_t i = 0; i < s->nIn; i++) {
        char *n = NULL; ignore(api->SessionGetInputName(s->session, i, al, &n));
        s->inNames[i] = strdup(n ? n : ""); if (n) ignore(api->AllocatorFree(al, n));
    }
    for (size_t i = 0; i < s->nOut; i++) {
        char *n = NULL; ignore(api->SessionGetOutputName(s->session, i, al, &n));
        s->outNames[i] = strdup(n ? n : ""); if (n) ignore(api->AllocatorFree(al, n));
    }
    return s;
}

int pl_ort_input_count(void *p) { return p ? (int)((PLSession *)p)->nIn : 0; }
int pl_ort_output_count(void *p) { return p ? (int)((PLSession *)p)->nOut : 0; }

int pl_ort_run(void *p, const float *input, const int64_t *shape, int ndim,
               float **outs, int64_t *sizes, int maxouts, char *err, int errlen) {
    PLSession *s = (PLSession *)p;
    if (!s || s->nIn < 1) { if (err) snprintf(err, (size_t)errlen, "no session"); return -1; }
    size_t count = 1;
    for (int i = 0; i < ndim; i++) count *= (size_t)shape[i];
    OrtMemoryInfo *mi = NULL;
    if (fail(api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &mi), err, errlen)) return -1;
    OrtValue *in = NULL;
    OrtStatus *st = api->CreateTensorWithDataAsOrtValue(mi, (void *)input, count * sizeof(float), shape, (size_t)ndim,
                                                        ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in);
    api->ReleaseMemoryInfo(mi);
    if (fail(st, err, errlen)) return -1;
    size_t n = s->nOut < (size_t)maxouts ? s->nOut : (size_t)maxouts;
    OrtValue **ov = calloc(n, sizeof(OrtValue *));
    st = api->Run(s->session, NULL, (const char *const *)s->inNames, (const OrtValue *const *)&in, 1,
                  (const char *const *)s->outNames, n, ov);
    api->ReleaseValue(in);
    if (fail(st, err, errlen)) { free(ov); return -1; }
    int rc = 0;
    for (size_t i = 0; i < n; i++) {
        float *d = NULL; size_t elems = 0;
        OrtTensorTypeAndShapeInfo *info = NULL;
        if (api->GetTensorMutableData(ov[i], (void **)&d) == NULL && api->GetTensorTypeAndShape(ov[i], &info) == NULL) {
            ignore(api->GetTensorShapeElementCount(info, &elems));
            api->ReleaseTensorTypeAndShapeInfo(info);
            outs[i] = malloc(elems * sizeof(float));
            memcpy(outs[i], d, elems * sizeof(float));
            sizes[i] = (int64_t)elems;
        } else {
            outs[i] = NULL; sizes[i] = 0; rc = -1;
            if (err) snprintf(err, (size_t)errlen, "output %zu could not be read", i);
        }
        api->ReleaseValue(ov[i]);
    }
    free(ov);
    return rc;
}

void pl_ort_free(float *p) { free(p); }

void pl_ort_close(void *p) {
    PLSession *s = (PLSession *)p;
    if (!s) return;
    for (size_t i = 0; i < s->nIn; i++) free(s->inNames[i]);
    for (size_t i = 0; i < s->nOut; i++) free(s->outNames[i]);
    free(s->inNames); free(s->outNames);
    api->ReleaseSession(s->session);
    free(s);
}
#endif

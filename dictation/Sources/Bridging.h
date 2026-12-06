// Мост к движку Whisper (whisper.cpp). Движок НЕ вшит в программу: человек ставит его в «Компонентах»
// (официальный whisper-<версия>-xcframework.zip с GitHub ggml-org/whisper.cpp, проверка SHA-256), программа
// подгружает whisper.framework через dlopen. Заголовки в whisper/ — из ТОЙ ЖЕ версии (MIT, ggml-org), поэтому
// раскладка структур параметров совпадает. Здесь — тонкая прослойка на C: структуры передаются по значению,
// Swift этого через dlsym сам не умеет.
#pragma once
#include <dlfcn.h>
#include <string.h>
#include <stdlib.h>
#include "whisper/whisper.h"

typedef struct {
    void *lib;
    struct whisper_context *ctx;
    __typeof__(whisper_version) *version;
    __typeof__(whisper_context_default_params_by_ref) *cparams;
    __typeof__(whisper_full_default_params_by_ref) *fparams;
    __typeof__(whisper_free_context_params) *free_cparams;
    __typeof__(whisper_free_params) *free_fparams;
    __typeof__(whisper_init_from_file_with_params) *init;
    __typeof__(whisper_free) *free_ctx;
    __typeof__(whisper_full) *full;
    __typeof__(whisper_full_n_segments) *n_segments;
    __typeof__(whisper_full_get_segment_text) *segment_text;
    __typeof__(whisper_pcm_to_mel) *pcm_to_mel;
    __typeof__(whisper_lang_auto_detect) *auto_detect;
    __typeof__(whisper_lang_max_id) *lang_max;
    __typeof__(whisper_lang_id) *lang_id;
    __typeof__(whisper_lang_str) *lang_str;
    __typeof__(whisper_full_lang_id) *full_lang;
    __typeof__(whisper_log_set) *log_set;
    __typeof__(ggml_log_set) *ggml_log;
} ds_whisper_t;

// хранилище — внутри функций: статические переменные заголовка Swift не создаёт сам
static inline ds_whisper_t *ds_state(void) { static ds_whisper_t w; return &w; }
static inline volatile int *ds_abort_ptr(void) { static volatile int f = 0; return &f; }
#define ds_w (*ds_state())
#define ds_abort_flag (*ds_abort_ptr())

static void ds_quiet(enum ggml_log_level level, const char *text, void *user) { (void)level; (void)text; (void)user; }
static bool ds_should_abort(void *user) { (void)user; return ds_abort_flag != 0; }

/// 0 — движок загружен; -1 — файл не открылся (текст ошибки в err); -2 — в файле нет нужных функций (другая версия)
static inline int ds_whisper_open(const char *path, char *err, int errcap) {
    if (ds_w.lib) return 0;
    void *h = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!h) { const char *e = dlerror(); if (err && errcap > 0) { strncpy(err, e ? e : "dlopen", errcap - 1); err[errcap - 1] = 0; } return -1; }
    ds_whisper_t w; memset(&w, 0, sizeof w);
    w.lib = h;
#define DS_SYM(field, name) w.field = (__typeof__(w.field))dlsym(h, #name); if (!w.field) { if (err && errcap > 0) { strncpy(err, #name, errcap - 1); err[errcap - 1] = 0; } dlclose(h); return -2; }
    DS_SYM(version, whisper_version)
    DS_SYM(cparams, whisper_context_default_params_by_ref)
    DS_SYM(fparams, whisper_full_default_params_by_ref)
    DS_SYM(free_cparams, whisper_free_context_params)
    DS_SYM(free_fparams, whisper_free_params)
    DS_SYM(init, whisper_init_from_file_with_params)
    DS_SYM(free_ctx, whisper_free)
    DS_SYM(full, whisper_full)
    DS_SYM(n_segments, whisper_full_n_segments)
    DS_SYM(segment_text, whisper_full_get_segment_text)
    DS_SYM(pcm_to_mel, whisper_pcm_to_mel)
    DS_SYM(auto_detect, whisper_lang_auto_detect)
    DS_SYM(lang_max, whisper_lang_max_id)
    DS_SYM(lang_id, whisper_lang_id)
    DS_SYM(lang_str, whisper_lang_str)
    DS_SYM(full_lang, whisper_full_lang_id)
    DS_SYM(log_set, whisper_log_set)
#undef DS_SYM
    w.ggml_log = (__typeof__(w.ggml_log))dlsym(h, "ggml_log_set");
    w.log_set(ds_quiet, NULL);
    if (w.ggml_log) w.ggml_log(ds_quiet, NULL);
    ds_w = w;
    return 0;
}

static inline int ds_whisper_is_open(void) { return ds_w.lib != NULL; }
static inline const char *ds_whisper_version(void) { return ds_w.version ? ds_w.version() : ""; }

/// Загрузить модель (прежняя выгружается). 0 — готово.
static inline int ds_whisper_load(const char *model, bool gpu) {
    if (!ds_w.lib) return -1;
    if (ds_w.ctx) { ds_w.free_ctx(ds_w.ctx); ds_w.ctx = NULL; }
    struct whisper_context_params *cp = ds_w.cparams();
    cp->use_gpu = gpu;
    cp->flash_attn = gpu;
    ds_w.ctx = ds_w.init(model, *cp);
    ds_w.free_cparams(cp);
    return ds_w.ctx ? 0 : -2;
}

static inline void ds_whisper_unload(void) { if (ds_w.ctx) { ds_w.free_ctx(ds_w.ctx); ds_w.ctx = NULL; } }
static inline void ds_whisper_abort(int on) { ds_abort_flag = on; }

/// Распознать звук 16 кГц моно float.
/// langs — коды языков через запятую («uk,ru»): один — распознаём на нём; несколько — сначала определяем,
/// какой из них звучит (только среди выбранных), пусто — любой язык. prompt — подсказка (названия из словаря).
/// В out — текст (UTF-8), в lang_out — код языка. 0 — готово, <0 — ошибка.
static inline int ds_whisper_run(const float *pcm, int n, const char *langs, const char *prompt, int threads,
                                 char *out, int outcap, char *lang_out, int langcap) {
    if (!ds_w.ctx) return -1;
    ds_abort_flag = 0;
    char chosen[16] = "";
    if (langs && *langs) {
        char buf[256]; strncpy(buf, langs, sizeof buf - 1); buf[sizeof buf - 1] = 0;
        int count = 0; for (const char *c = buf; *c; c++) if (*c == ',') count++;
        if (count == 0) {
            strncpy(chosen, buf, sizeof chosen - 1);
        } else {
            if (ds_w.pcm_to_mel(ds_w.ctx, pcm, n, threads) != 0) return -3;
            int maxid = ds_w.lang_max();
            float *probs = (float *)calloc((size_t)maxid + 1, sizeof(float));
            if (!probs) return -4;
            if (ds_w.auto_detect(ds_w.ctx, 0, threads, probs) < 0) { free(probs); return -5; }
            float best = -1;
            char *save = NULL;
            for (char *tok = strtok_r(buf, ",", &save); tok; tok = strtok_r(NULL, ",", &save)) {
                int id = ds_w.lang_id(tok);
                if (id >= 0 && id <= maxid && probs[id] > best) { best = probs[id]; strncpy(chosen, tok, sizeof chosen - 1); }
            }
            free(probs);
        }
    }
    struct whisper_full_params *p = ds_w.fparams(WHISPER_SAMPLING_GREEDY);
    p->n_threads = threads;
    p->translate = false;
    p->no_context = true;
    p->no_timestamps = true;
    p->single_segment = false;
    p->print_special = false;
    p->print_progress = false;
    p->print_realtime = false;
    p->print_timestamps = false;
    p->suppress_blank = true;
    p->suppress_nst = true;
    p->language = chosen[0] ? chosen : "auto";
    p->detect_language = false;
    p->initial_prompt = (prompt && *prompt) ? prompt : NULL;
    p->abort_callback = ds_should_abort;
    p->abort_callback_user_data = NULL;
    int rc = ds_w.full(ds_w.ctx, *p, pcm, n);
    ds_w.free_fparams(p);
    if (rc != 0) return ds_abort_flag ? -9 : -6;
    size_t used = 0;
    if (out && outcap > 0) out[0] = 0;
    int segs = ds_w.n_segments(ds_w.ctx);
    for (int i = 0; i < segs && out; i++) {
        const char *t = ds_w.segment_text(ds_w.ctx, i);
        if (!t) continue;
        size_t len = strlen(t);
        if (used + len + 1 >= (size_t)outcap) break;
        memcpy(out + used, t, len); used += len; out[used] = 0;
    }
    if (lang_out && langcap > 0) {
        const char *l = chosen[0] ? chosen : ds_w.lang_str(ds_w.full_lang(ds_w.ctx));
        strncpy(lang_out, l ? l : "", langcap - 1); lang_out[langcap - 1] = 0;
    }
    return 0;
}

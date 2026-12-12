// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef CASSINI_SHERPA_H
#define CASSINI_SHERPA_H
#include <stdint.h>
#include <stddef.h>
typedef struct CassiniSherpa CassiniSherpa;
typedef struct CassiniSherpaResult CassiniSherpaResult;
typedef struct CassiniDiarizer CassiniDiarizer;
typedef struct CassiniDiarizerSegment {
    float start;
    float end;
    int32_t speaker;
} CassiniDiarizerSegment;
typedef struct CassiniVoiceExtractor CassiniVoiceExtractor;
// Inputs are verified by the Swift asset capability before this call. No
// direct sherpa/ORT symbols are linked, so importing the module loads no engine.
CassiniSherpa *cassini_sherpa_create(const char *library, const char *ort, const char *model, char *error, size_t capacity);
void cassini_sherpa_destroy(CassiniSherpa *engine);
CassiniSherpaResult *cassini_sherpa_decode(CassiniSherpa *engine, const float *samples, int32_t count);
void cassini_sherpa_result_destroy(CassiniSherpa *engine, CassiniSherpaResult *result);
const char *cassini_sherpa_text(const CassiniSherpaResult *result);
int32_t cassini_sherpa_count(const CassiniSherpaResult *result);
const char *cassini_sherpa_token(const CassiniSherpaResult *result, int32_t index);
float cassini_sherpa_timestamp(const CassiniSherpaResult *result, int32_t index);
float cassini_sherpa_duration(const CassiniSherpaResult *result, int32_t index);
int cassini_voice_embedding(const char *library, const char *ort, const char *model, const float *samples, int32_t count, float *output);
// Nemotron/Sortformer speaker diarization (streaming chunk or full-track PCM at 16 kHz).
CassiniDiarizer *cassini_diarizer_create(const char *library, const char *ort, const char *model, int32_t num_threads, float min_duration_on, float min_duration_off, char *error, size_t capacity);
void cassini_diarizer_destroy(CassiniDiarizer *diarizer);
typedef void (*CassiniDiarizerProgressCallback)(int32_t processed_chunks, int32_t total_chunks, void *user_data);
int32_t cassini_diarizer_process(CassiniDiarizer *diarizer, const float *samples, int32_t count, CassiniDiarizerSegment **segments_out);
int32_t cassini_diarizer_process_with_progress(CassiniDiarizer *diarizer, const float *samples, int32_t count, CassiniDiarizerProgressCallback callback, void *user_data, CassiniDiarizerSegment **segments_out);
void cassini_diarizer_free_segments(CassiniDiarizerSegment *segments);
// Reusable CAM++ speaker embedding extractor for opportunistic live voiceprint matching.
CassiniVoiceExtractor *cassini_voice_extractor_create(const char *library, const char *ort, const char *model, int32_t num_threads, char *error, size_t capacity);
void cassini_voice_extractor_destroy(CassiniVoiceExtractor *extractor);
int cassini_voice_extractor_compute(CassiniVoiceExtractor *extractor, const float *samples, int32_t count, float *output);
#endif

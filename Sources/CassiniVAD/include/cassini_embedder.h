// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct CassiniEmbedder CassiniEmbedder;

CassiniEmbedder *cassini_embedder_create(const char *library, const char *model,
                                         int intra_op_threads, char *error, size_t capacity);

int cassini_embedder_embed(CassiniEmbedder *embedder,
                           const int64_t *input_ids,
                           const int64_t *attention_mask,
                           size_t seq_len,
                           float *output_768,
                           char *error,
                           size_t capacity);

void cassini_embedder_destroy(CassiniEmbedder *embedder);

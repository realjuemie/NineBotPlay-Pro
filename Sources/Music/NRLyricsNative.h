#pragma once
#include <stddef.h>
#include <stdint.h>

uint64_t nr_lyrics_start(const uint8_t * _Nullable data, size_t len);
char * _Nullable nr_lyrics_poll(uint64_t token);
void nr_lyrics_cancel(uint64_t token);
void nr_lyrics_free(char * _Nullable value);

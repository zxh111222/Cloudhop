#ifndef SKY_PIXELS_H
#define SKY_PIXELS_H
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

// Capture owns and locks the BGRA buffer for the entire synchronous call.
// Both luma arrays contain exactly SKY_COLUMNS * SKY_ROWS bytes.
enum { SKY_COLUMNS = 256, SKY_ROWS = 160 };
typedef struct { uint16_t left, top, right, bottom; } SkyBounds;
bool sky_luma(const uint8_t *bgra, size_t width, size_t height, size_t stride, uint8_t *grid);
bool sky_change(const uint8_t *before, const uint8_t *after, uint8_t threshold, SkyBounds *out);
#endif

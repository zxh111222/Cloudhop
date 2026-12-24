// Exercise the C boundary without a window server or capture permission.
#include "SkyPixels.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { COUNT = SKY_ROWS * SKY_COLUMNS };
static uint32_t seed = 3482701;
static uint32_t next_number(void) {
    seed = seed * 1664525u + 1013904223u;
    return seed >> 8;
}

int main(void) {
    uint8_t a[COUNT] = {0}, b[COUNT] = {0};
    SkyBounds bounds = {0};
    assert(!sky_luma(NULL, 1, 1, 4, b));
    assert(!sky_luma(a, 1, 1, 4, NULL));
    assert(!sky_luma(a, 0, 1, 0, b));
    assert(!sky_luma(a, 1, 0, 4, b));
    assert(!sky_luma(a, 5, 2, 19, b));
    assert(!sky_luma(a, SIZE_MAX, 2, SIZE_MAX, b));
    assert(!sky_luma(a, 2, SIZE_MAX, 8, b));
    assert(!sky_luma(a, 1, 2, SIZE_MAX, b));
    assert(!sky_change(NULL, a, 0, &bounds));
    assert(!sky_change(a, NULL, 0, &bounds));
    assert(!sky_change(a, b, 0, NULL));
    assert(!sky_change(a, a, 0, &bounds));
    for (size_t trial = 0; trial < 256; ++trial) {
        size_t w = trial == 0 ? 1 : 1 + next_number() % 814;
        size_t h = trial == 0 ? 1 : 1 + next_number() % 551;
        size_t stride = 4 * w + next_number() % 32;
        uint8_t *source = malloc(stride * h);
        assert(source);
        for (size_t j = 0; j < h * stride; ++j) source[j] = (uint8_t)next_number();
        assert(sky_luma(source, w, h, stride, a));
        for (size_t y = 0; y < SKY_ROWS; ++y) {
            for (size_t x = 0; x < SKY_COLUMNS; ++x) {
                size_t sx = (2*x + 1) * w / (2 * SKY_COLUMNS);
                size_t sy = (2*y + 1) * h / (2 * SKY_ROWS);
                uint8_t *p = source + sy * stride + 4 * sx;
                assert(a[y * SKY_COLUMNS + x] == (29*p[0] + 150*p[1] + 77*p[2]) / 256);
            }
        }
        free(source);
        memcpy(b, a, COUNT);
        for (size_t i = 0; i < trial % 65; ++i)
            b[next_number() % COUNT] = (uint8_t)next_number();
        int left = SKY_COLUMNS, right = 0, top = SKY_ROWS, bottom = 0;
        uint32_t expected[SKY_TILE_ROWS] = {0}, actual[SKY_TILE_ROWS];
        memset(actual, 0xff, sizeof actual);
        for (int i = 0; i < COUNT; ++i) {
            if (abs(a[i] - b[i]) <= (int)trial) continue;
            int x = i % SKY_COLUMNS, y = i / SKY_COLUMNS;
            expected[y / 4] |= 1u << (x / 8);
            if (x < left) left = x;
            if (x >= right) right = x + 1;
            if (y < top) top = y;
            if (y >= bottom) bottom = y + 1;
        }
        bool different = sky_change(a, b, (uint8_t)trial, &bounds);
        assert(different == (bottom > 0));
        SkyBounds tiled = {0};
        assert(sky_change_tiles(a, b, (uint8_t)trial, &tiled, actual) == different);
        assert(memcmp(expected, actual, sizeof expected) == 0);
        if (different) assert(memcmp(&bounds, &tiled, sizeof tiled) == 0);
        if (different) {
            assert(bounds.left == left && bounds.right == right);
            assert(bounds.top == top && bounds.bottom == bottom);
        }
    }
    memset(a, 0, COUNT);
    memset(b, 255, COUNT);
    uint32_t full[SKY_TILE_ROWS] = {0};
    assert(sky_change_tiles(a, b, 254, &bounds, full));
    for (int i = 0; i < SKY_TILE_ROWS; ++i) assert(full[i] == UINT32_MAX);
    puts("SkyPixels passed 256 randomized samples, bounds and invalid-argument checks.");
    return 0;
}

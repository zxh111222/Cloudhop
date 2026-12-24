#include "SkyPixels.h"
#if defined(__ARM_NEON) && defined(__aarch64__)
#include <arm_neon.h>
_Static_assert(SKY_COLUMNS % 16 == 0, "NEON requires full 16-byte blocks");
#endif

// Preserve the Swift sampler's cell centres and integer Rec.601 coefficients.
// No intermediate RGB bitmap, no retained pointers or shared writable state.
bool sky_luma(const uint8_t *restrict bgra, size_t width, size_t height, size_t stride,
              uint8_t *restrict grid) {
    if (!bgra || !grid || !width || !height || width > UINT32_MAX / 4 ||
        height > UINT32_MAX || width > SIZE_MAX / SKY_COLUMNS || height > SIZE_MAX / SKY_ROWS ||
        stride < 4 * width || height > SIZE_MAX / stride) return false;
    uint32_t offsets[SKY_COLUMNS];
    for (size_t x = 0; x < SKY_COLUMNS; ++x)
        offsets[x] = (uint32_t)(4 * ((width * x + width / 2) / SKY_COLUMNS));
    for (size_t y = 0; y < SKY_ROWS; ++y) {
        const uint8_t *row = bgra + ((height * y + height / 2) / SKY_ROWS) * stride;
        for (size_t x = 0; x < SKY_COLUMNS; ++x) {
            const uint8_t *p = row + offsets[x];
            grid[x] = (uint8_t)((29 * p[0] + 150 * p[1] + 77 * p[2]) >> 8);
        }
        grid += SKY_COLUMNS;
    }
    return true;
}

static inline bool changed(uint8_t a, uint8_t b, uint8_t t) {
    return a > b + t || b > a + t;
}

// On Apple silicon reject whole blocks with one unsigned absolute difference.
// Exact outermost cells are determined only on the edges of a changed row.
bool sky_change(const uint8_t *before, const uint8_t *after, uint8_t t, SkyBounds *out) {
    if (!before || !after || !out) return false;
    SkyBounds b = {SKY_COLUMNS, SKY_ROWS, 0, 0};
    for (int y = 0; y < SKY_ROWS; ++y, before += SKY_COLUMNS, after += SKY_COLUMNS) {
        int left = 0, right = SKY_COLUMNS;
#if defined(__ARM_NEON) && defined(__aarch64__)
        while (left < SKY_COLUMNS &&
               vmaxvq_u8(vabdq_u8(vld1q_u8(before + left), vld1q_u8(after + left))) <= t) left += 16;
        if (left == SKY_COLUMNS) continue;
        while (right > left + 16 &&
               vmaxvq_u8(vabdq_u8(vld1q_u8(before + right - 16), vld1q_u8(after + right - 16))) <= t) right -= 16;
#endif
        while (left < right && !changed(before[left], after[left], t)) ++left;
        if (left == right) continue;
        while (right > left + 1 && !changed(before[right - 1], after[right - 1], t)) --right;
        if (left < b.left) b.left = (uint16_t)left;
        if (right > b.right) b.right = (uint16_t)right;
        if (y < b.top) b.top = (uint16_t)y;
        b.bottom = (uint16_t)(y + 1);
    }
    if (!b.bottom) return false;
    *out = b;
    return true;
}

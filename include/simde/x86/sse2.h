// Sustituto mínimo de simde para compilar contra las cabeceras públicas de libobs en arm64.
// Solo cubre las operaciones que usan esas cabeceras (vec3/vec4/matrix).
#pragma once
typedef float __m128 __attribute__((vector_size(16), aligned(16)));
#define _MM_SHUFFLE(z, y, x, w) (((z) << 6) | ((y) << 4) | ((x) << 2) | (w))
static inline __m128 _mm_add_ps(__m128 a, __m128 b) { return a + b; }
static inline __m128 _mm_sub_ps(__m128 a, __m128 b) { return a - b; }
static inline __m128 _mm_mul_ps(__m128 a, __m128 b) { return a * b; }
static inline __m128 _mm_div_ps(__m128 a, __m128 b) { return a / b; }
static inline __m128 _mm_set1_ps(float f) { return (__m128){f, f, f, f}; }
static inline __m128 _mm_set_ps(float e3, float e2, float e1, float e0) { return (__m128){e0, e1, e2, e3}; }
static inline __m128 _mm_setzero_ps(void) { return (__m128){0, 0, 0, 0}; }
static inline __m128 _mm_min_ps(__m128 a, __m128 b) { return (__m128){a[0]<b[0]?a[0]:b[0], a[1]<b[1]?a[1]:b[1], a[2]<b[2]?a[2]:b[2], a[3]<b[3]?a[3]:b[3]}; }
static inline __m128 _mm_max_ps(__m128 a, __m128 b) { return (__m128){a[0]>b[0]?a[0]:b[0], a[1]>b[1]?a[1]:b[1], a[2]>b[2]?a[2]:b[2], a[3]>b[3]?a[3]:b[3]}; }
static inline __m128 _mm_movehl_ps(__m128 a, __m128 b) { return (__m128){b[2], b[3], a[2], a[3]}; }
#define _mm_shuffle_ps(a, b, imm) \
    ((__m128){(a)[(imm) & 3], (a)[((imm) >> 2) & 3], (b)[((imm) >> 4) & 3], (b)[((imm) >> 6) & 3]})

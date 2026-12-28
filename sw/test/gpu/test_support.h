/*
 * Shared GPU test surfaces and scene
 *
 * Two flat-colored triangles split an inset rectangle along its diagonal
 * The scene has an exact pixel-center reference for both renderers
 */
#ifndef GPU_TEST_SUPPORT_H
#define GPU_TEST_SUPPORT_H

#include "driver/GPU.h"

namespace GpuTest {

constexpr uint32_t WIDTH = 320;
constexpr uint32_t HEIGHT = 240;
constexpr uint32_t FRAME_BYTES = WIDTH * HEIGHT * 3 / 2;
constexpr uint32_t FRAME_WORDS = FRAME_BYTES / sizeof(uint32_t);
constexpr uint32_t DDR_BASE = 0x80000000;
constexpr uint32_t GUARD = 0xcafe4a11;
constexpr uint16_t BACKGROUND = 0x123;
constexpr uint16_t LOWER_COLOR = 0xf43;
constexpr uint16_t UPPER_COLOR = 0x4bf;

constexpr int LEFT = 40;
constexpr int RIGHT = 280;
constexpr int TOP = 30;
constexpr int BOTTOM = 210;

struct alignas(16) Surface {
    uint32_t before[4];
    uint32_t words[FRAME_WORDS];
    uint32_t after[4];
};

extern Surface renderSurface;
extern Surface displaySurface;

bool check(bool passed, const char* message);
uint32_t cycles();
void clear(Surface& surface, uint16_t color = BACKGROUND);
bool guardsIntact(const Surface& surface);
uint16_t pixel(const Surface& surface, uint32_t x, uint32_t y);

GPU::Vertex vertex(int32_t x, int32_t y, int32_t z, uint16_t rgb);
void packScene(GPU::TriangleRecord (&records)[2], uint16_t lower, uint16_t upper, bool flipY = false);
bool configure(GPU& gpu, Surface& surface);
bool finishDirect(const GPU& gpu, uint32_t expectedTriangles);

bool validateScene(const Surface& surface, uint16_t lower, uint16_t upper);

int runFunctional();
int runBenchmark();
int runPipeline();
int runDemo();
int runMesh();

}

#endif

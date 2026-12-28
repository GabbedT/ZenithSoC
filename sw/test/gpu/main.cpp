/*
 * SoC GPU suite entry point and shared rendering helpers
 *
 * Manages guarded RGB444 surfaces, configures the QVGA engines and checks
 * the scene with an independent integer edge test at each pixel center
 */
#include "test_support.h"

#include "Serial_IO.h"

namespace GpuTest {

Surface renderSurface;
Surface displaySurface;


//===== Test diagnostics ===========================================================

bool check(bool passed, const char* message) {
    if (!passed) {
        GPU gpu;

        Serial_IO::write("FAIL ");
        Serial_IO::write(message);
        Serial_IO::write('\n');
        Serial_IO::printf("GE feeder=%x status=%x IRQ=%x RE status=%x IRQ=%x\n",
                          gpu.geometry->feederStatus, gpu.geometry->status,
                          gpu.geometry->interruptPending, gpu.raster->status,
                          gpu.raster->interruptPending);
    }

    return passed;
}

uint32_t cycles() {
    uint32_t value;

    asm volatile ("csrr %0, mcycle" : "=r"(value) :: "memory");

    return value;
}


//===== Packed RGB444 surface ======================================================

void clear(Surface& surface, uint16_t color) {
    for (uint32_t i = 0; i < 4; ++i) {
        surface.before[i] = GUARD;
        surface.after[i] = GUARD;
    }

    /* Eight repeated RGB444 pixels form three aligned 32-bit words */
    const uint32_t pattern = color | (static_cast<uint32_t>(color) << 12);
    const uint32_t first = pattern | (pattern << 24);
    const uint32_t second = (pattern >> 8) | (pattern << 16);
    const uint32_t third = (pattern >> 16) | (pattern << 8);

    for (uint32_t i = 0; i < FRAME_WORDS; i += 3) {
        surface.words[i] = first;
        surface.words[i + 1] = second;
        surface.words[i + 2] = third;
    }
}

bool guardsIntact(const Surface& surface) {
    for (uint32_t i = 0; i < 4; ++i) {
        if (surface.before[i] != GUARD || surface.after[i] != GUARD) {
            return false;
        }
    }

    return true;
}

uint16_t pixel(const Surface& surface, uint32_t x, uint32_t y) {
    const uint32_t bit = (y * WIDTH + x) * 12;
    const auto* bytes = reinterpret_cast<volatile const uint8_t*>(surface.words);
    const uint32_t index = bit / 8;
    const uint32_t field = bytes[index] | (static_cast<uint32_t>(bytes[index + 1]) << 8);

    return (field >> (bit % 8)) & 0x0fff;
}


//===== Input and configuration ====================================================

GPU::Vertex vertex(int32_t x, int32_t y, int32_t z, uint16_t rgb) {
    constexpr uint16_t OPAQUE = 15;

    return {x, y, z, GPU::FIXED_ONE, 0, 0, static_cast<uint16_t>((rgb << 4) | OPAQUE)};
}

void packScene(GPU::TriangleRecord (&records)[2], uint16_t lower, uint16_t upper, bool flipY) {
    constexpr int32_t EDGE = 3 * GPU::FIXED_ONE / 4;
    constexpr int32_t DEPTH = GPU::FIXED_ONE / 2;
    const int32_t vertical = flipY ? -EDGE : EDGE;
    const GPU::Vertex lowerTriangle[] = {
        vertex(-EDGE,  vertical, DEPTH, lower),
        vertex( EDGE,  vertical, DEPTH, lower),
        vertex(-EDGE, -vertical, DEPTH, lower)
    };
    const GPU::Vertex upperTriangle[] = {
        vertex( EDGE,  vertical, DEPTH, upper),
        vertex( EDGE, -vertical, DEPTH, upper),
        vertex(-EDGE, -vertical, DEPTH, upper)
    };

    GPU::packTriangle(records[0], lowerTriangle);
    GPU::packTriangle(records[1], upperTriangle);
}

bool configure(GPU& gpu, Surface& surface) {
    if (!check(gpu.reset(), "GPU reset drain timeout")) {
        return false;
    }

    gpu.setGeometryInterrupts(0)
       .setRasterInterrupts(0)
       .identityMatrix()
       .setFrameBuffer(surface.words, GPU::QVGA_320x240)
       .setShading(false)
       .disableTexture()
       .disableScissor()
       .disableDepthTest()
       .disableBlend();

    return true;
}

bool finishDirect(const GPU& gpu, uint32_t expectedTriangles) {
    if (!check(gpu.waitDirect() == GPU::Completion::Done, "direct stream completion")) {
        return false;
    }

    const uint32_t produced = gpu.geometry->trianglesOut;
    const uint32_t accepted = gpu.raster->trianglesIn;
    const uint32_t retired = gpu.raster->trianglesDone;

    return check(produced == expectedTriangles && accepted == produced && retired == accepted,
                 "direct triangle counts");
}

bool validateScene(const Surface& surface, uint16_t lower, uint16_t upper) {
    for (int y = 0; y < static_cast<int>(HEIGHT); ++y) {
        for (int x = 0; x < static_cast<int>(WIDTH); ++x) {
            uint16_t expected = BACKGROUND;
            const bool insideX = x >= LEFT && x < RIGHT;
            const bool insideY = y >= TOP && y < BOTTOM;

            if (insideX && insideY) {
                /* Double the pixel-center coordinates to keep the edge test integral */
                const int horizontal = 2 * (RIGHT - x) - 1;
                const int vertical = 2 * (y - TOP) + 1;
                const bool onLeft = horizontal * (BOTTOM - TOP) > vertical * (RIGHT - LEFT);

                expected = onLeft ? lower : upper;
            }

            const uint16_t actual = pixel(surface, x, y);
            if (actual != expected) {
                Serial_IO::printf("Pixel (%u,%u) expected=%xh actual=%xh\n", x, y, expected, actual);
                return false;
            }
        }
    }

    return guardsIntact(surface);
}

}


extern "C" int main() {
    Serial_IO::init(6'250'000, false, UART::EVEN, UART::STOP1, UART::BIT8);

#if defined(GPU_TEST_functional)
    const int result = GpuTest::runFunctional();
#elif defined(GPU_TEST_benchmark)
    const int result = GpuTest::runBenchmark();
#elif defined(GPU_TEST_pipeline)
    const int result = GpuTest::runPipeline();
#elif defined(GPU_TEST_MESH)
    const int result = GpuTest::runMesh();
#elif defined(GPU_TEST_demo)
    const int result = GpuTest::runDemo();
#else
#error Unknown GPU test case
#endif

    Serial_IO::write(result == 0 ? "GPU PASS\n" : "GPU FAIL\n");

    /* Give the UART time to shift the last queued report before tohost */
    constexpr uint32_t DRAIN_CYCLES = 10'000;
    const uint32_t start = GpuTest::cycles();
    while (GpuTest::cycles() - start < DRAIN_CYCLES) {
    }

    return result;
}

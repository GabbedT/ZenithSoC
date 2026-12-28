/*
 * Compare CPU and GPU rendering with CPU and DMA display copies
 *
 * Every mode draws the same two triangles into a QVGA RGB444 surface, then
 * copies the entire packed framebuffer to a second DDR surface. The stream
 * comparison includes CPU preparation, pipeline fill and the last DMA drain
 */
#include "frame_stream.h"

#include "Serial_IO.h"
#include "driver/DMA.h"

namespace GpuTest {

namespace {

//===== CPU scan conversion and copy ===============================================

void storePixel(Surface& target, uint32_t x, uint32_t y, uint16_t color) {
    auto* bytes = reinterpret_cast<volatile uint8_t*>(target.words);
    const uint32_t bit = (y * WIDTH + x) * 12;
    const uint32_t index = bit / 8;
    const uint32_t shift = bit % 8;
    const uint32_t mask = 0xfff << shift;
    const uint32_t previous = bytes[index] | (static_cast<uint32_t>(bytes[index + 1]) << 8);
    const uint32_t updated = (previous & ~mask) | (static_cast<uint32_t>(color) << shift);

    bytes[index] = updated;
    bytes[index + 1] = updated >> 8;
}

void fillSpan(Surface& target, uint32_t y, uint32_t first, uint32_t end, uint16_t color) {
    /* Write full RGB444 groups as words and preserve neighbors at span edges */
    constexpr uint32_t PIXELS_PER_GROUP = 8;
    const uint32_t packed = color | (static_cast<uint32_t>(color) << 12);
    const uint32_t word0 = packed | (packed << 24);
    const uint32_t word1 = (packed >> 8) | (packed << 16);
    const uint32_t word2 = (packed >> 16) | (packed << 8);
    uint32_t x = first;

    while (x < end && x % PIXELS_PER_GROUP != 0) {
        storePixel(target, x, y, color);
        ++x;
    }

    auto* words = target.words + (y * WIDTH + x) * 3 / PIXELS_PER_GROUP;
    while (x + PIXELS_PER_GROUP <= end) {
        words[0] = word0;
        words[1] = word1;
        words[2] = word2;
        words += 3;
        x += PIXELS_PER_GROUP;
    }

    while (x < end) {
        storePixel(target, x, y, color);
        ++x;
    }
}

void renderCpu(Surface& target, const Scene& scene) {
    constexpr int WIDTH_PIXELS = RIGHT - LEFT;
    constexpr int HEIGHT_PIXELS = BOTTOM - TOP;
    constexpr int EDGE_DENOMINATOR = 2 * HEIGHT_PIXELS;

    /* Round the diagonal crossing to a pixel boundary on each scanline */
    int edge = EDGE_DENOMINATOR * RIGHT - WIDTH_PIXELS + HEIGHT_PIXELS;
    for (int y = TOP; y < BOTTOM; ++y) {
        const int split = edge / EDGE_DENOMINATOR;

        const int row = scene.flipY ? HEIGHT - 1 - y : y;

        fillSpan(target, row, LEFT, split, scene.lower);
        fillSpan(target, row, split, RIGHT, scene.upper);
        edge -= 2 * WIDTH_PIXELS;
    }
}

void copyCpu(const Surface& source, Surface& destination) {
    const volatile uint32_t* input = source.words;
    volatile uint32_t* output = destination.words;

    for (uint32_t i = 0; i < FRAME_WORDS; ++i) {
        output[i] = input[i];
    }
}

//===== Timed workloads ============================================================

struct Mode {
    const char* name;
    bool useGpu;
    bool useDma;
};

bool runMode(const Mode& mode, const GPU::TriangleRecord (&records)[2]) {
    GPU gpu;

    clear(renderSurface);
    clear(displaySurface, 0xddd);
    if (!configure(gpu, renderSurface)) {
        return false;
    }

    /* Handoff initialized surfaces and cold data-cache state to each run */
    GPU::memoryFence();

    /* Each stage has its own handoff fence below */
    DMA dma(false);
    DMA::error_e error = DMA::NO_ERROR;

    const uint32_t begin = cycles();

    if (mode.useGpu) {
        gpu.startDirect(records, 2);
        if (!finishDirect(gpu, 2)) {
            return false;
        }
    } else {
        renderCpu(renderSurface, {LOWER_COLOR, UPPER_COLOR, false});
    }

    GPU::memoryFence();
    const uint32_t afterRender = cycles();

    if (mode.useDma) {
        dma.copy(GPU::address(renderSurface.words), GPU::address(displaySurface.words),
                 DMA::WORD, FRAME_WORDS, &error, GPU::POLL_LIMIT);
    } else {
        copyCpu(renderSurface, displaySurface);
    }

    GPU::memoryFence();
    const uint32_t end = cycles();

    Serial_IO::write("BENCH ");
    Serial_IO::write(mode.name);
    Serial_IO::write(" render=");
    Serial_IO::write(afterRender - begin, Serial_IO::DEC);
    Serial_IO::write(" copy=");
    Serial_IO::write(end - afterRender, Serial_IO::DEC);
    Serial_IO::write(" total=");
    Serial_IO::write(end - begin, Serial_IO::DEC);
    Serial_IO::write(" cycles\n");

    if (!check(error == DMA::NO_ERROR, "benchmark DMA copy")) {
        return false;
    }

    if (!check(guardsIntact(renderSurface), "benchmark source guards")) {
        return false;
    }

    return check(validateScene(displaySurface, LOWER_COLOR, UPPER_COLOR), "benchmark output pixels");
}

//===== Multi-frame throughput =====================================================

/* Retain every copy so validation never delays the next GPU submission */
Surface output[STREAM_FRAMES];

bool validateStream() {
    if (!check(guardsIntact(renderSurface) && guardsIntact(displaySurface), "stream render guards")) {
        return false;
    }

    /* Use the CPU scanline implementation as an independent packed reference */
    clear(renderSurface);
    for (uint32_t i = 0; i < STREAM_FRAMES; ++i) {
        renderCpu(renderSurface, frameScene(i));
        if (!check(guardsIntact(output[i]), "stream DMA guards")) {
            return false;
        }

        for (uint32_t word = 0; word < FRAME_WORDS; ++word) {
            if (renderSurface.words[word] != output[i].words[word]) {
                Serial_IO::printf("Frame %u word %u expected=%x actual=%x\n",
                                  i, word, renderSurface.words[word], output[i].words[word]);
                return check(false, "stream output pixels");
            }
        }
    }

    return true;
}

bool measureStream(FrameStream::Schedule schedule, uint32_t& elapsed) {
    FrameStream stream(schedule);
    for (Surface& surface : output) {
        clear(surface, 0xddd);
    }

    if (!stream.begin()) {
        return false;
    }

    const uint32_t begin = cycles();
    for (Surface& surface : output) {
        if (!stream.submit(surface)) {
            return false;
        }
    }

    if (!stream.drain()) {
        return false;
    }
    elapsed = cycles() - begin;

    /* Exclude startup and final copy from the render-to-render interval */
    const uint32_t interval = (stream.lastRenderDone - stream.firstRenderDone) / (STREAM_FRAMES - 1);
    Serial_IO::write(schedule == FrameStream::PIPELINED ? "STREAM pipelined " : "STREAM serial ");
    Serial_IO::write("frames=");
    Serial_IO::write(STREAM_FRAMES, Serial_IO::DEC);
    Serial_IO::write(" total=");
    Serial_IO::write(elapsed, Serial_IO::DEC);
    Serial_IO::write(" average=");
    Serial_IO::write(elapsed / STREAM_FRAMES, Serial_IO::DEC);
    Serial_IO::write(" steady=");
    Serial_IO::write(interval, Serial_IO::DEC);
    Serial_IO::write(" cycles\n");

    Serial_IO::write("GPU busy=");
    Serial_IO::write(stream.activeCycles(), Serial_IO::DEC);
    Serial_IO::write(" CPU prep=");
    Serial_IO::write(stream.preparationCycles, Serial_IO::DEC);
    Serial_IO::write(" prepared during GPU=");
    Serial_IO::write(stream.framesPreparedDuringRender, Serial_IO::DEC);
    Serial_IO::write(" during GPU+DMA=");
    Serial_IO::write(stream.framesPreparedDuringBoth, Serial_IO::DEC);
    Serial_IO::write(" max ahead=");
    Serial_IO::write(stream.maxAhead, Serial_IO::DEC);
    Serial_IO::write('\n');

    if (schedule == FrameStream::PIPELINED) {
        if (!check(stream.maxAhead == 2, "CPU two frames ahead") ||
            !check(stream.framesPreparedDuringRender == STREAM_FRAMES - 1, "CPU and GPU overlap") ||
            !check(stream.framesPreparedDuringBoth > 0, "CPU, GPU and DMA overlap")) {
            return false;
        }
    }

    return validateStream();
}

}

int runPipeline() {
    uint32_t serial, pipelined;
    if (!measureStream(FrameStream::SERIAL, serial) ||
        !measureStream(FrameStream::PIPELINED, pipelined)) {
        return 1;
    }

    return check(pipelined < serial, "pipelined throughput improvement") ? 0 : 1;
}

int runBenchmark() {
    GPU::TriangleRecord records[2];
    packScene(records, LOWER_COLOR, UPPER_COLOR);

    const Mode modes[] = {
        {"CPU",             false, false},
        {"CPU+DMA",         false, true},
        {"CPU+GPU",         true,  false},
        {"CPU+GPU+DMA",     true,  true}
    };

    for (const Mode& mode : modes) {
        if (!runMode(mode, records)) {
            return 1;
        }
    }

    return runPipeline();
}

}

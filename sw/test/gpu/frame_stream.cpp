/*
 * Schedule CPU scene construction, direct GPU rendering and asynchronous
 * DMA copies. The serial option runs the same work with no stage overlap
 */
#include "frame_stream.h"

namespace GpuTest {

//===== CPU producer ===============================================================

Scene frameScene(uint32_t frame) {
    /* Shift one RGB444 step from red to green on the lower triangle
     * and from green and blue to red on the upper triangle */
    const uint16_t lower = LOWER_COLOR - frame * 0x0f0;
    const uint16_t upper = UPPER_COLOR + frame * 0x0ef;

    return {lower, upper, (frame & 1) != 0};
}

void FrameStream::prepareThrough(uint32_t end) {
    if (prepared >= end) {
        return;
    }

    const uint32_t begin = cycles();
    const uint32_t first = prepared;

    while (prepared < end) {
        const Scene scene = frameScene(prepared);
        Frame& frame = queue[prepared % SLOTS];

        packScene(frame.records, scene.lower, scene.upper, scene.flipY);
        ++prepared;
    }

    /* Publish the batch before any later START can reference its records
     * The CPU never accesses the live render targets or DMA destinations */
    GPU::memoryFence();
    preparationCycles += cycles() - begin;

    /* Count a batch only if the engines are still busy after the fence */
    if (first > submitted && gpu.isBusy()) {
        framesPreparedDuringRender += prepared - first;
        const uint32_t ahead = prepared - 1 - submitted;

        if (ahead > maxAhead) {
            maxAhead = ahead;
        }
        if (copying && dma.isBusy()) {
            framesPreparedDuringBoth += prepared - first;
        }
    }
}


//===== GPU and DMA ownership =======================================================

bool FrameStream::begin() {
    /* The two triangles replace the entire inset each frame, so the static
     * background only needs initialization once per render target */
    clear(renderSurface);
    clear(displaySurface);

    if (!configure(gpu, renderSurface)) {
        return false;
    }

    GPU::memoryFence();
    return true;
}

bool FrameStream::finishCopy() {
    if (!copying) {
        return true;
    }

    DMA::error_e error;
    dma.wait(&error, GPU::POLL_LIMIT);
    if (!check(error == DMA::NO_ERROR, "frame DMA completion")) {
        return false;
    }

    copying = false;
    return true;
}

bool FrameStream::submit(Surface& destination) {
    if (!check(submitted < STREAM_FRAMES, "frame queue exhausted")) {
        return false;
    }

    /* Only the first frame needs priming in the pipelined schedule */
    prepareThrough(submitted + 1);
    Surface& target = (submitted & 1) ? displaySurface : renderSurface;
    const Frame& frame = queue[submitted % SLOTS];

    gpu.setFrameBuffer(target.words, GPU::QVGA_320x240)
       .startDirect(frame.records, 2);

    if (schedule == PIPELINED) {
        /* Do not wrap onto the slot currently consumed by the GPU */
        const uint32_t limit = submitted + SLOTS;
        prepareThrough(limit < STREAM_FRAMES ? limit : STREAM_FRAMES);
    }

    if (!check(gpu.waitDirect() == GPU::Completion::Done, "stream render completion")) {
        return false;
    }

    lastRenderDone = cycles();
    if (submitted == 0) {
        firstRenderDone = lastRenderDone;
    }

    /* A slow copy must finish before reusing its source for the next render
     * GPU DONE already includes framebuffer writeback to DDR */
    if (!finishCopy()) {
        return false;
    }

    DMA::error_e error;
    dma.start(GPU::address(target.words), GPU::address(destination.words),
              DMA::WORD, FRAME_WORDS, &error);
    if (!check(error == DMA::NO_ERROR, "frame DMA start")) {
        return false;
    }

    copying = true;
    ++submitted;

    if (schedule == SERIAL) {
        return finishCopy();
    }

    return true;
}

bool FrameStream::drain() {
    if (!finishCopy()) {
        return false;
    }

    GPU::memoryFence();

    /* Performance counters accumulate across START pulses until soft reset */
    const uint32_t expected = 2 * submitted;
    return check(gpu.geometry->trianglesOut == expected, "stream geometry count") &&
           check(gpu.raster->trianglesIn == expected, "stream raster input count") &&
           check(gpu.raster->trianglesDone == expected, "stream retirement count");
}

}

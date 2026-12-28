/*
 * Present a stream of GPU-rendered, DMA-copied QVGA scenes on VGA
 *
 * Three scanout surfaces keep the current scan, the next completed image
 * and the in-flight DMA destination separate until vertical blank
 */
#include "frame_stream.h"

#include "Serial_IO.h"
#include "driver/VGA.h"

namespace GpuTest {

namespace {

constexpr uint32_t SCANOUT_SLOTS = 3;
Surface scanout[SCANOUT_SLOTS];

bool waitForBlank(VGA& vga) {
    /* At 800 x 525 pixel clocks a scan lasts 1,680,000 system clocks */
    constexpr uint32_t MAX_SCANOUT_CYCLES = 2'000'000;
    const uint32_t start = cycles();

    /* The counter starts in blanking. Observe an active scanline first
     * so two calls can never consume the same vertical blank */
    constexpr uint32_t VISIBLE_LINES = 480;
    bool seenVisible = false;

    while (true) {
        const bool activeLine = vga.status->vsyncCounter < VISIBLE_LINES;
        if (seenVisible && !activeLine) {
            break;
        }

        seenVisible = activeLine;
        if (cycles() - start > MAX_SCANOUT_CYCLES) {
            return check(false, "VGA scanout timeout");
        }
    }

    return check(!vga.event->ddrError, "VGA DDR access");
}

bool present(VGA& vga, uint32_t frame) {
    const Surface& surface = scanout[frame % SCANOUT_SLOTS];
    const uint32_t offset = GPU::address(surface.words) - DDR_BASE;

    if (frame == 0) {
        vga.setFrameBuffer(offset, FRAME_BYTES).enableDisplay(true);

        /* The pin-level receiver acquires VSYNC on the first scan */
        return waitForBlank(vga);
    }

    if (!waitForBlank(vga)) {
        return false;
    }

    vga.setFrameBuffer(offset, FRAME_BYTES);
    return true;
}

}

int runDemo() {
    VGA vga;
    vga.setResolution(VGA::_320x240).enableSprite(false);
    vga.status->packedRgb444 = true;

    FrameStream stream(FrameStream::PIPELINED);
    if (!stream.begin()) {
        return 1;
    }

    for (uint32_t frame = 0; frame < STREAM_FRAMES; ++frame) {
        if (!stream.submit(scanout[frame % SCANOUT_SLOTS])) {
            return 1;
        }

        /* Submission N retires copy N-1 before launching copy N */
        if (frame > 0 && !present(vga, frame - 1)) {
            return 1;
        }
    }

    if (!stream.drain() || !present(vga, STREAM_FRAMES - 1) || !waitForBlank(vga)) {
        return 1;
    }

    Serial_IO::printf("VGA displayed %u pipelined frames\n", STREAM_FRAMES);
    return 0;
}

}

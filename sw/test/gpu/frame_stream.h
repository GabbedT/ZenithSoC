/*
 * Bounded QVGA producer queue shared by the GPU benchmark and VGA demo
 *
 * One slot belongs to the active geometry job and two belong to future
 * frames. GPU and DMA alternate ownership of two private render targets
 */
#ifndef GPU_FRAME_STREAM_H
#define GPU_FRAME_STREAM_H

#include "test_support.h"
#include "driver/DMA.h"

namespace GpuTest {

/* Eight submissions wrap both the vertex ring and render targets repeatedly */
constexpr uint32_t STREAM_FRAMES = 8;

struct Scene {
    uint16_t lower;
    uint16_t upper;
    bool flipY;
};

Scene frameScene(uint32_t frame);


class FrameStream {

public:

    enum Schedule { SERIAL, PIPELINED };

    explicit FrameStream(Schedule schedule) : schedule(schedule) {}

    bool begin();

    /* After submission N returns, destination N-1 is ready for scanout
     * Destination N remains owned by DMA until the next submit or drain */
    bool submit(Surface& destination);
    bool drain();

    uint32_t framesPreparedDuringRender = 0;
    uint32_t framesPreparedDuringBoth = 0;
    uint32_t maxAhead = 0;
    uint32_t preparationCycles = 0;
    uint32_t firstRenderDone = 0;
    uint32_t lastRenderDone = 0;

    uint32_t activeCycles() const {
        return gpu.raster->busyCycles;
    }

private:

    static constexpr uint32_t SLOTS = 3;

    struct Frame {
        GPU::TriangleRecord records[2];
    };

    GPU gpu;
    DMA dma{false};
    const Schedule schedule;
    Frame queue[SLOTS];
    uint32_t prepared = 0;
    uint32_t submitted = 0;
    bool copying = false;

    void prepareThrough(uint32_t end);
    bool finishCopy();
};

}

#endif

/*
 * Verify the SoC GPU's DDR, DMA, geometry, raster and interrupt interfaces
 * through rendering, error recovery and checks of actual DDR contents
 */
#include "test_support.h"

#include "Serial_IO.h"
#include "driver/DMA.h"
#include "interrupt.h"

namespace GpuTest {

namespace {

//===== Vertex streaming and packed work ===========================================

bool testDirectAndBuffered() {
    GPU gpu;

    GPU::TriangleRecord source[2];
    GPU::TriangleRecord vertices[2];
    GPU::TriangleRecord primitives[3];
    DMA dma;
    DMA::error_e error;

    packScene(source, LOWER_COLOR, UPPER_COLOR);
    const uint32_t uploadBytes = sizeof(vertices);
    dma.copy(GPU::address(source), GPU::address(vertices), DMA::WORD,
             uploadBytes / sizeof(uint32_t), &error);

    if (!check(error == DMA::NO_ERROR, "DMA vertex upload")) {
        return false;
    }

    /* Copy a disjoint DDR block while GPU geometry and pixel traffic are active */
    constexpr uint32_t DMA_WORDS = 1024;
    constexpr uint32_t COPY_PATTERN = 0x7d35ca60;
    alignas(16) uint32_t copySource[DMA_WORDS];
    for (uint32_t i = 0; i < DMA_WORDS; ++i) {
        copySource[i] = COPY_PATTERN ^ i;
    }

    clear(renderSurface);
    if (!configure(gpu, renderSurface)) {
        return false;
    }
    GPU::memoryFence();
    gpu.startDirect(vertices, 2);

    DMA overlap(false);
    overlap.start(GPU::address(copySource), GPU::address(displaySurface.words),
                  DMA::WORD, DMA_WORDS, &error);
    if (!check(error == DMA::NO_ERROR, "concurrent DMA start") || !finishDirect(gpu, 2)) {
        return false;
    }

    overlap.wait(&error, GPU::POLL_LIMIT);
    if (!check(error == DMA::NO_ERROR, "concurrent DMA completion")) {
        return false;
    }

    GPU::memoryFence();

    for (uint32_t i = 0; i < DMA_WORDS; ++i) {
        if (displaySurface.words[i] != (COPY_PATTERN ^ i)) {
            return check(false, "concurrent DMA output");
        }
    }

    if (!check(validateScene(renderSurface, LOWER_COLOR, UPPER_COLOR), "direct mode pixels")) {
        return false;
    }

    /* A fresh START replaces the completed stream, including with an empty range */
    gpu.startDirect(vertices, 0);
    if (!check(gpu.waitDirect() == GPU::Completion::Done, "empty direct stream")) {
        return false;
    }

    clear(displaySurface);
    if (!configure(gpu, displaySurface)) {
        return false;
    }
    gpu.setVertexRange(vertices, 2);
    gpu.setPrimitiveRange(primitives, 2);

    constexpr uint32_t PACKED_GUARD = 0x99887766;
    primitives[2].words[0] = PACKED_GUARD;
    GPU::memoryFence();
    gpu.startGeometry();

    if (!check(gpu.waitGeometry() == GPU::Completion::Done, "buffered GE completion") ||
        !check(gpu.geometry->trianglesOut == 2, "buffered GE triangle count")) {
        return false;
    }

    GPU::memoryFence();

    const uint16_t firstColor = (primitives[0].words[0] >> 4) & 0x0fff;
    const uint16_t secondColor = (primitives[1].words[0] >> 4) & 0x0fff;
    if (!check(firstColor == LOWER_COLOR && secondColor == UPPER_COLOR, "GE packed DDR records") ||
        !check(primitives[2].words[0] == PACKED_GUARD, "GE primitive end guard")) {
        return false;
    }

    const uint32_t commands[] = { GPU::drawCommand(2) };
    gpu.setCommandRange(commands, 1);
    GPU::memoryFence();
    gpu.startRaster();

    if (!check(gpu.waitRaster() == GPU::Completion::Done, "buffered RE completion") ||
        !check(gpu.raster->trianglesDone == 2, "buffered RE triangle retirement")) {
        return false;
    }

    GPU::memoryFence();

    for (uint32_t i = 0; i < FRAME_WORDS; ++i) {
        if (renderSurface.words[i] != displaySurface.words[i]) {
            return check(false, "direct and buffered surface equivalence");
        }
    }

    return check(guardsIntact(displaySurface), "buffered surface guards");
}


//===== Clipping, degenerate rejection and culling =================================

bool testClippingAndCulling() {
    GPU gpu;

    constexpr int32_t ONE = GPU::FIXED_ONE;
    constexpr int32_t DEPTH = ONE / 2;
    constexpr uint16_t CLIP_COLOR = 0xed3;
    constexpr uint16_t FACE_COLOR = 0x4ea;

    const GPU::Vertex clipped[] = {
        vertex(-3 * ONE / 2, -ONE / 2, DEPTH, CLIP_COLOR),
        vertex(     ONE / 4, -ONE / 2, DEPTH, CLIP_COLOR),
        vertex(           0,  ONE / 2, DEPTH, CLIP_COLOR)
    };
    const GPU::Vertex outside[] = {
        vertex(3 * ONE / 2, -ONE / 2, DEPTH, 0xf00),
        vertex(5 * ONE / 4,  ONE / 2, DEPTH, 0xf00),
        vertex(2 * ONE,      ONE / 2, DEPTH, 0xf00)
    };
    const GPU::Vertex degenerate[] = {
        vertex(0, 0, DEPTH, 0x00f),
        vertex(0, 0, DEPTH, 0x00f),
        vertex(0, 0, DEPTH, 0x00f)
    };

    GPU::TriangleRecord records[3];
    GPU::packTriangle(records[0], clipped);
    GPU::packTriangle(records[1], outside);
    GPU::packTriangle(records[2], degenerate);
    clear(renderSurface);
    if (!configure(gpu, renderSurface)) {
        return false;
    }
    GPU::memoryFence();

    gpu.startDirect(records, 3);
    if (!finishDirect(gpu, 2)) {
        return false;
    }

    GPU::memoryFence();

    if (!check(gpu.geometry->trianglesDiscarded == 2, "outside and degenerate triangle discard") ||
        !check(pixel(renderSurface, 2, 170) == CLIP_COLOR, "triangle clipped to left border") ||
        !check(pixel(renderSurface, WIDTH - 1, 120) == BACKGROUND, "outside triangle preserved pixels")) {
        return false;
    }

    const GPU::Vertex clockwise[] = {
        vertex(          0, 3 * ONE / 4, DEPTH, FACE_COLOR),
        vertex(3 * ONE / 4, 3 * ONE / 4, DEPTH, FACE_COLOR),
        vertex(          0,     ONE / 4, DEPTH, FACE_COLOR)
    };
    const GPU::Vertex counterClockwise[] = {
        vertex(-3 * ONE / 4, 3 * ONE / 4, DEPTH, 0xf00),
        vertex(-3 * ONE / 4,     ONE / 4, DEPTH, 0xf00),
        vertex(           0, 3 * ONE / 4, DEPTH, 0xf00)
    };

    GPU::packTriangle(records[0], clockwise);
    GPU::packTriangle(records[1], counterClockwise);
    clear(renderSurface);
    if (!configure(gpu, renderSurface)) {
        return false;
    }

    GPU::memoryFence();
    gpu.startDirect(records, 2, GPU::CULL_BACK);

    if (!finishDirect(gpu, 1)) {
        return false;
    }

    GPU::memoryFence();

    return check(pixel(renderSurface, 170, 45) == FACE_COLOR, "clockwise front face") &&
           check(pixel(renderSurface, 60, 45) == BACKGROUND, "counterclockwise back face culled");
}


//===== Commands, depth, texturing, blending and interrupt =========================

bool checkRasterIrq(uint32_t previousCount, uint32_t expected) {
    if (!check(waitInterrupt(GPU_INTERRUPT, previousCount), "raster interrupt delivery")) {
        return false;
    }

    const uint32_t observed = interruptEvent[GPU_INTERRUPT];
    const uint32_t count = interruptCount[GPU_INTERRUPT];
    const bool expectedEvent = observed == (expected << 16);
    const bool singleEvent = count == previousCount + 1;

    if (!expectedEvent || !singleEvent) {
        Serial_IO::printf("GPU interrupt expected RE=%x event=%x count=%u previous=%u\n",
                          expected, observed, count, previousCount);
        return check(false, "raster interrupt source");
    }

    return check(interruptEntry[GPU_INTERRUPT] == GPU_INTERRUPT, "GPU vectored trap slot");
}

bool testCommands() {
    GPU gpu;

    constexpr int32_t ONE = GPU::FIXED_ONE;
    constexpr uint16_t NEAR_COLOR = 0xf00;
    constexpr uint32_t PAUSE_ID = 0x43;
    constexpr uint32_t DONE_ID = 0x2a;

    alignas(16) static uint16_t depth[WIDTH * HEIGHT];
    alignas(16) uint16_t texture[8 * 8];
    GPU::TriangleRecord records[3];
    GPU::TriangleRecord primitives[3];

    for (uint16_t& texel : texture) {
        texel = 0x0fff;
    }

    const GPU::Vertex near[] = {
        vertex(-ONE / 2,  ONE / 2, ONE / 4, NEAR_COLOR),
        vertex( ONE / 2,  ONE / 2, ONE / 4, NEAR_COLOR),
        vertex(-ONE / 2, -ONE / 2, ONE / 4, NEAR_COLOR)
    };
    const GPU::Vertex far[] = {
        vertex(-ONE / 2,  ONE / 2, 3 * ONE / 4, 0x0f0),
        vertex( ONE / 2,  ONE / 2, 3 * ONE / 4, 0x0f0),
        vertex(-ONE / 2, -ONE / 2, 3 * ONE / 4, 0x0f0)
    };

    GPU::packTriangle(records[0], near);
    GPU::packTriangle(records[1], far);
    GPU::packTriangle(records[2], far);
    clear(renderSurface);
    if (!configure(gpu, renderSurface)) {
        return false;
    }

    gpu.setVertexRange(records, 3);
    gpu.setPrimitiveRange(primitives, 3);
    GPU::memoryFence();
    gpu.startGeometry();

    if (!check(gpu.waitGeometry() == GPU::Completion::Done, "command test geometry")) {
        return false;
    }

    const uint32_t commands[] = {
        GPU::clearDepthCommand(0xffff),
        GPU::drawCommand(2),
        GPU::notifyCommand(PAUSE_ID),
        GPU::loadTextureCommand(texture),
        GPU::drawCommand(1),
        GPU::notifyCommand(DONE_ID)
    };

    gpu.setCommandRange(commands, sizeof(commands) / sizeof(*commands));
    gpu.setDepthBuffer(depth, WIDTH * HEIGHT)
       .setDepthTest(GPU::LESS)
       .setRasterInterrupts(GPU::RE_PAUSED);

    const uint32_t initialIrqs = interruptCount[GPU_INTERRUPT];
    GPU::memoryFence();
    gpu.startRaster();

    /* Interrupt delivery must be sufficient to observe the new state
     * Read it once after the handler has acknowledged the event */
    if (!checkRasterIrq(initialIrqs, GPU::RE_PAUSED) ||
        !check(gpu.waitRaster(1) == GPU::Completion::Paused, "command NOTIFY paused")) {
        return false;
    }

    GPU::memoryFence();

    constexpr uint32_t PROBE_X = 100;
    constexpr uint32_t PROBE_Y = 80;
    const uint16_t sample = depth[PROBE_Y * WIDTH + PROBE_X];

    if (!check(gpu.getNotifyId() == PAUSE_ID, "paused NOTIFY ID") ||
        !check(gpu.raster->commandPointer == GPU::address(commands + 3), "paused command pointer") ||
        !check(gpu.raster->primitivePointer == GPU::address(primitives + 2), "paused primitive pointer") ||
        !check(depth[0] == 0xffff, "CLEAR_Z reached DDR") ||
        !check(sample >= 0x3f80 && sample <= 0x4080, "near depth reached DDR") ||
        !check(gpu.raster->depthRejections > 0, "far fragments rejected") ||
        !check(pixel(renderSurface, PROBE_X, PROBE_Y) == NEAR_COLOR, "near triangle visible")) {
        return false;
    }

    /* Resume into texture loading and a small scissored destination blend */
    gpu.disableDepthTest()
       .setTexture(GPU::TEXTURE_8)
       .setBlend(8)
       .setScissor(100, 80, 110, 90)
       .setRasterInterrupts(GPU::RE_DONE);

    const uint32_t pausedIrqs = interruptCount[GPU_INTERRUPT];
    gpu.resumeRaster();
    if (!checkRasterIrq(pausedIrqs, GPU::RE_DONE) ||
        !check(gpu.waitRaster(1) == GPU::Completion::Done, "command NOTIFY done")) {
        return false;
    }

    gpu.setRasterInterrupts(0);
    GPU::memoryFence();

    const uint16_t blended = pixel(renderSurface, PROBE_X, PROBE_Y);
    const uint16_t adjacent = pixel(renderSurface, PROBE_X - 1, PROBE_Y);
    if (blended != 0x788 || adjacent != NEAR_COLOR) {
        Serial_IO::printf("Scissor edge left=%x inside=%x\n", adjacent, blended);
    }

    return check(gpu.getNotifyId() == DONE_ID, "final NOTIFY ID") &&
           check(gpu.raster->trianglesDone == 3, "command triangle retirement") &&
           check(blended == 0x788, "textured destination blend") &&
           check(adjacent == NEAR_COLOR, "scissor preserved adjacent pixel") &&
           check(guardsIntact(renderSurface), "command surface guards");
}


//===== Error reporting and restart ================================================

bool testRecovery() {
    GPU gpu;

    GPU::TriangleRecord vertices[2];
    GPU::TriangleRecord primitives[2];
    packScene(vertices, LOWER_COLOR, UPPER_COLOR);
    clear(renderSurface);
    if (!configure(gpu, renderSurface)) {
        return false;
    }
    gpu.setPrimitiveRange(primitives, 2);

    const uint32_t base = GPU::address(vertices);
    gpu.geometry->vertexBase = base + 4;
    gpu.geometry->vertexEnd = base + 4 + GPU::RECORD_BYTES;
    GPU::memoryFence();
    gpu.startGeometry();

    if (!check(gpu.waitGeometry() == GPU::Completion::Error, "unaligned vertex range fault") ||
        !check(gpu.getFeederErrors() & GPU::RANGE_ERROR, "GE range error latched")) {
        return false;
    }

    if (!configure(gpu, renderSurface)) {
        return false;
    }

    /* A fully aligned MMIO range must still be rejected by the DDR feeder */
    gpu.geometry->vertexBase = DMA_BASE;
    gpu.geometry->vertexEnd = DMA_BASE + GPU::RECORD_BYTES;
    gpu.startGeometry();

    if (!check(gpu.waitGeometry() == GPU::Completion::Error, "non-DDR vertex range fault") ||
        !check(gpu.getFeederErrors() & GPU::RANGE_ERROR, "GE non-DDR range error")) {
        return false;
    }

    if (!configure(gpu, renderSurface)) {
        return false;
    }
    gpu.setVertexRange(vertices, 2);
    gpu.setPrimitiveRange(primitives, 1);

    constexpr uint32_t PACKED_GUARD = 0x1e2d3c4b;
    primitives[1].words[0] = PACKED_GUARD;
    GPU::memoryFence();
    gpu.startGeometry();

    if (!check(gpu.waitGeometry() == GPU::Completion::Error, "primitive buffer overflow") ||
        !check(gpu.getFeederErrors() & GPU::PRIMITIVE_OVERFLOW, "GE overflow latched")) {
        return false;
    }

    if (!configure(gpu, renderSurface)) {
        return false;
    }
    GPU::memoryFence();

    if (!check(primitives[1].words[0] == PACKED_GUARD, "overflow preserved next DDR record")) {
        return false;
    }

    const uint32_t invalidCommands[] = { 0xf0000000 };
    gpu.setCommandRange(invalidCommands, 1);
    GPU::memoryFence();
    gpu.startRaster();

    if (!check(gpu.waitRaster() == GPU::Completion::Error, "invalid raster opcode") ||
        !check(gpu.raster->interruptPending & GPU::RE_COMMAND_ERROR, "raster command error latched")) {
        return false;
    }

    if (!configure(gpu, renderSurface)) {
        return false;
    }

    /* The raster DDR bridge must reject an aligned command fetch outside DDR */
    gpu.raster->commandBase = DMA_BASE;
    gpu.raster->commandEnd = DMA_BASE + sizeof(uint32_t);
    gpu.startRaster();

    if (!check(gpu.waitRaster() == GPU::Completion::Error, "non-DDR command fetch fault") ||
        !check(gpu.raster->interruptPending & GPU::RE_ADDRESS_ERROR, "raster address error latched")) {
        return false;
    }

    if (!configure(gpu, renderSurface)) {
        return false;
    }

    gpu.startDirect(vertices, 2);
    if (!finishDirect(gpu, 2)) {
        return false;
    }

    GPU::memoryFence();

    return check(validateScene(renderSurface, LOWER_COLOR, UPPER_COLOR), "render after reset from faults");
}

}

int runFunctional() {
    if (!testDirectAndBuffered()) {
        return 1;
    }
    Serial_IO::write("PASS DMA upload and concurrent copy, direct and buffered drawing\n");

    if (!testClippingAndCulling()) {
        return 2;
    }
    Serial_IO::write("PASS clipping and culling\n");

    if (!testCommands()) {
        return 3;
    }
    Serial_IO::write("PASS depth, texture, blend, commands and interrupts\n");

    if (!testRecovery()) {
        return 4;
    }
    Serial_IO::write("PASS GPU error detection and recovery\n");

    return check(unexpectedInterrupts == 0, "unexpected interrupts") ? 0 : 5;
}

}

/*
 * ZenithSoC PrismaGPU driver implementation
 *
 * Converts the caller's fixed-point vertices into the GE's dense DDR format,
 * programs half-open DDR ranges and polls each engine's terminal status
 */
#include "../lib/driver/GPU.h"

namespace {

//===== Record packing =============================================================

void putField(GPU::TriangleRecord& record, uint32_t offset, uint32_t width, uint32_t value) {
    const uint32_t word = offset / 32;
    const uint32_t shift = offset % 32;
    const uint32_t lowMask = (1 << width) - 1;

    value &= lowMask;
    record.words[word] |= value << shift;

    if (shift + width > 32) {
        record.words[word + 1] |= value >> (32 - shift);
    }
}

}

void GPU::packTriangle(TriangleRecord& record, const Vertex (&vertices)[3]) {
    for (uint32_t& word : record.words) {
        word = 0;
    }

    /* Three adjacent 170-bit vertices leave two high padding bits */
    for (uint32_t i = 0; i < 3; ++i) {
        const Vertex& vertex = vertices[i];
        const uint32_t base = 170 * i;

        putField(record, base,       16, vertex.rgba);
        putField(record, base + 16,  27, vertex.v);
        putField(record, base + 43,  27, vertex.u);
        putField(record, base + 70,  25, vertex.w);
        putField(record, base + 95,  25, vertex.z);
        putField(record, base + 120, 25, vertex.y);
        putField(record, base + 145, 25, vertex.x);
    }
}


//===== Matrix and buffer configuration ============================================

GPU& GPU::setFrameBuffer(void* pixels, resolution_e resolution) {
    const uint32_t width = resolution == QVGA_320x240 ? 320 : 640;
    const uint32_t height = resolution == QVGA_320x240 ? 240 : 480;
    const uint32_t bytes = width * height * 3 / 2;

    geometry->width = width;
    geometry->height = height;
    raster->viewport = resolution;
    raster->frameBufferBase = address(pixels);
    raster->frameBufferEnd = address(pixels) + bytes;

    return *this;
}

GPU& GPU::setMatrix(const int32_t (&matrix)[16]) {
    for (uint32_t i = 0; i < 16; ++i) {
        geometry->matrix[i] = matrix[i];
    }

    return *this;
}

GPU& GPU::identityMatrix() {
    constexpr int32_t ONE = FIXED_ONE;

    const int32_t identity[16] = {
        ONE, 0,   0,   0,
        0,   ONE, 0,   0,
        0,   0,   ONE, 0,
        0,   0,   0,   ONE
    };

    return setMatrix(identity);
}

GPU& GPU::setVertexRange(const TriangleRecord* vertices, uint32_t count) {
    geometry->vertexBase = address(vertices);
    geometry->vertexEnd = address(vertices) + count * RECORD_BYTES;

    return *this;
}

GPU& GPU::setPrimitiveRange(TriangleRecord* primitives, uint32_t capacity) {
    const uint32_t base = address(primitives);
    const uint32_t end = base + capacity * RECORD_BYTES;

    geometry->primitiveBase = base;
    geometry->primitiveEnd = end;
    raster->primitiveBase = base;
    raster->primitiveEnd = end;

    return *this;
}

GPU& GPU::setCommandRange(const uint32_t* commands, uint32_t count) {
    raster->commandBase = address(commands);
    raster->commandEnd = address(commands) + count * sizeof(*commands);

    return *this;
}


//===== Raster configuration ========================================================

GPU& GPU::setDepthBuffer(uint16_t* samples, uint32_t count) {
    raster->depthBase = address(samples);
    raster->depthEnd = address(samples) + count * sizeof(*samples);

    return *this;
}

GPU& GPU::setDepthTest(depthCompare_e comparison, bool writeDepth) {
    constexpr uint32_t TEST = 1 << 0;
    constexpr uint32_t WRITE = 1 << 1;

    raster->depthConfig = TEST | (writeDepth ? WRITE : 0) | (comparison << 2);

    return *this;
}

GPU& GPU::disableDepthTest() {
    raster->depthConfig = 0;

    return *this;
}

namespace {
    constexpr uint32_t GOURAUD = 1 << 0;
    constexpr uint32_t TEXTURE = 1 << 1;
    constexpr uint32_t PERSPECTIVE = 1 << 2;
    constexpr uint32_t INTERPOLATE_DEPTH = 1 << 3;
    constexpr uint32_t SCISSOR = 1 << 4;
}

GPU& GPU::setShading(bool gouraud, bool interpolateDepth) {
    const uint32_t otherModes = raster->drawConfig & ~(GOURAUD | INTERPOLATE_DEPTH);

    raster->drawConfig = otherModes | (gouraud ? GOURAUD : 0) | (interpolateDepth ? INTERPOLATE_DEPTH : 0);

    return *this;
}

GPU& GPU::setTexture(textureSize_e size) {
    /* PrismaGPU requires perspective correction for texture sampling */
    raster->textureConfig = size;
    raster->drawConfig |= TEXTURE | PERSPECTIVE;

    return *this;
}

GPU& GPU::disableTexture() {
    raster->drawConfig &= ~(TEXTURE | PERSPECTIVE);

    return *this;
}

GPU& GPU::setBlend(uint8_t alpha) {
    constexpr uint32_t BLEND_ENABLE = 1 << 4;

    raster->blendConfig = BLEND_ENABLE | (alpha & 0x0f);

    return *this;
}

GPU& GPU::disableBlend() {
    raster->blendConfig = 0;

    return *this;
}

GPU& GPU::setScissor(uint16_t left, uint16_t top, uint16_t right, uint16_t bottom) {
    raster->scissorX = (static_cast<uint32_t>(right) << 16) | left;
    raster->scissorY = (static_cast<uint32_t>(bottom) << 16) | top;
    raster->drawConfig |= SCISSOR;

    return *this;
}

GPU& GPU::disableScissor() {
    raster->drawConfig &= ~SCISSOR;

    return *this;
}


//===== Submission ==================================================================

GPU& GPU::startDirect(const TriangleRecord* vertices, uint32_t count, cullMode_e cull) {
    setVertexRange(vertices, count);

    /* Arm the consumer before allowing the feeder to fetch the first word */
    raster->control = ENABLE | COUNTERS | RE_DIRECT | START;
    geometry->control = ENABLE | COUNTERS | GE_DIRECT | (cull << 5) | START;

    return *this;
}

GPU& GPU::startGeometry(cullMode_e cull) {
    geometry->control = ENABLE | COUNTERS | (cull << 5) | START;

    return *this;
}

GPU& GPU::startRaster() {
    raster->control = ENABLE | COUNTERS | START;

    return *this;
}

GPU& GPU::stopRaster() {
    raster->control |= STOP;

    return *this;
}

GPU& GPU::resumeRaster() {
    /* Preserve the source mode when resuming either a stream or a list */
    raster->control |= ENABLE | START;

    return *this;
}


//===== Bounded completion polling ==================================================

bool GPU::geometryFault(uint32_t feederStatus) const {
    const uint32_t faults = geometry->interruptPending & (GE_CLIP_ERROR | GE_PERSPECTIVE_ERROR);

    return faults || (feederStatus & FEEDER_ERRORS);
}

GPU::Completion GPU::waitGeometry(uint32_t polls) const {
    while (polls-- != 0) {
        const uint32_t status = geometry->feederStatus;

        if (geometryFault(status)) {
            return Completion::Error;
        }
        if (status & DONE) {
            return Completion::Done;
        }
    }

    return Completion::Timeout;
}

GPU::Completion GPU::waitRaster(uint32_t polls) const {
    while (polls-- != 0) {
        const uint32_t status = raster->status;

        if (status & RASTER_ERROR) {
            return Completion::Error;
        }
        if (status & DONE) {
            return Completion::Done;
        }
        if (status & RASTER_PAUSED) {
            return Completion::Paused;
        }
    }

    return Completion::Timeout;
}

GPU::Completion GPU::waitDirect(uint32_t polls) const {
    while (polls-- != 0) {
        const uint32_t feeder = geometry->feederStatus;
        const uint32_t status = raster->status;

        if ((status & RASTER_ERROR) || geometryFault(feeder)) {
            return Completion::Error;
        }
        if ((feeder & status) & DONE) {
            return Completion::Done;
        }
        if (status & RASTER_PAUSED) {
            return Completion::Paused;
        }
    }

    return Completion::Timeout;
}

bool GPU::reset(uint32_t polls) {
    geometry->control |= RESET;
    raster->control |= RESET;

    while (polls-- != 0) {
        if (!isBusy()) {
            return true;
        }
    }

    return false;
}

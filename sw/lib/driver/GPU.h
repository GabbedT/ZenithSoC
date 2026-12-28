/*
 * ZenithSoC PrismaGPU driver
 *
 * Configure geometry and rasterization, submit a direct stream or a buffered
 * command list, and wait for DDR completion. Both register banks remain
 * accessible for diagnostics and hardware tests
 */
#ifndef GPU_H
#define GPU_H

#include <stddef.h>
#include <stdint.h>

#include "../mmio.h"

class GPU {

public:

    enum resolution_e { VGA_640x480, QVGA_320x240 };
    enum cullMode_e { CULL_NONE, CULL_FRONT, CULL_BACK };
    enum textureSize_e { TEXTURE_8, TEXTURE_16, TEXTURE_32, TEXTURE_64 };

    enum depthCompare_e {
        NEVER, LESS, EQUAL, LESS_EQUAL, GREATER, NOT_EQUAL, GREATER_EQUAL, ALWAYS
    };

    enum class Completion { Done, Paused, Error, Timeout };

    /* Bound polling even if an engine stalls waiting for its peer */
    static constexpr uint32_t POLL_LIMIT = 100'000;
    static constexpr uint32_t FIXED_ONE = 1 << 16;
    static constexpr uint32_t RECORD_BYTES = 64;

    /* Coordinates have 16 fractional bits and the packed color is RGBA4444 */
    struct Vertex {
        int32_t x, y, z, w;
        int32_t u, v;
        uint16_t rgba;
    };

    struct alignas(16) TriangleRecord {
        uint32_t words[RECORD_BYTES / sizeof(uint32_t)];
    };

    static_assert(sizeof(TriangleRecord) == RECORD_BYTES);


//====================================================================================
//      MEMORY MAP
//====================================================================================

    struct geometryRegisters_s {
        uint32_t control;
        const uint32_t status;
        uint32_t vertexBase;
        uint32_t vertexEnd;
        uint32_t primitiveBase;
        uint32_t primitiveEnd;
        uint32_t interruptEnable;
        uint32_t interruptPending;
        const uint32_t matrixResult[4];
        int32_t matrix[16];
        uint32_t width;
        uint32_t height;
        const uint32_t reserved[2];
        const uint32_t trianglesIn;
        const uint32_t trianglesOut;
        const uint32_t trianglesDiscarded;
        const uint32_t stallCycles;
        const uint32_t feederStatus;
    };

    struct rasterRegisters_s {
        uint32_t control;
        const uint32_t status;
        uint32_t commandBase;
        uint32_t commandEnd;
        uint32_t primitiveBase;
        uint32_t primitiveEnd;
        uint32_t interruptEnable;
        uint32_t interruptPending;
        uint32_t depthBase;
        uint32_t depthEnd;
        uint32_t drawConfig;
        uint32_t depthConfig;
        uint32_t textureConfig;
        uint32_t viewport;
        uint32_t blendConfig;
        uint32_t scissorX;
        uint32_t scissorY;
        const uint32_t commandPointer;
        const uint32_t primitivePointer;
        uint32_t frameBufferBase;
        uint32_t frameBufferEnd;
        const uint32_t reserved[11];
        const uint32_t trianglesIn;
        const uint32_t trianglesDone;
        const uint32_t trianglesDiscarded;
        const uint32_t stallCycles;
        const uint32_t pixelsOut;
        const uint32_t depthRejections;
        const uint32_t busyCycles;
    };

    static_assert(offsetof(geometryRegisters_s, matrix) == 0x30);
    static_assert(offsetof(geometryRegisters_s, feederStatus) == 0x90);
    static_assert(offsetof(rasterRegisters_s, frameBufferBase) == 0x4c);
    static_assert(offsetof(rasterRegisters_s, busyCycles) == 0x98);

    volatile geometryRegisters_s* const geometry;
    volatile rasterRegisters_s* const raster;

    /* Constructing a handle never changes hardware state, even in an ISR */
    GPU() :
        geometry(reinterpret_cast<volatile geometryRegisters_s*>(GPU_BASE)),
        raster(reinterpret_cast<volatile rasterRegisters_s*>(GPU_BASE + 0x100))
    {
    }


//====================================================================================
//      CONFIGURATION
//====================================================================================

    /* Program both viewports and the packed RGB444 surface together */
    GPU& setFrameBuffer(void* pixels, resolution_e resolution);

    GPU& setMatrix(const int32_t (&matrix)[16]);
    GPU& identityMatrix();

    GPU& setVertexRange(const TriangleRecord* vertices, uint32_t count);
    GPU& setPrimitiveRange(TriangleRecord* primitives, uint32_t capacity);
    GPU& setCommandRange(const uint32_t* commands, uint32_t count);

    GPU& setDepthBuffer(uint16_t* samples, uint32_t count);
    GPU& setDepthTest(depthCompare_e comparison, bool writeDepth = true);
    GPU& disableDepthTest();

    GPU& setShading(bool gouraud, bool interpolateDepth = false);
    GPU& setTexture(textureSize_e size);
    GPU& disableTexture();
    GPU& setBlend(uint8_t alpha);
    GPU& disableBlend();

    /* Both ends of the scissor rectangle are inclusive */
    GPU& setScissor(uint16_t left, uint16_t top, uint16_t right, uint16_t bottom);
    GPU& disableScissor();


//====================================================================================
//      SUBMISSION AND COMPLETION
//====================================================================================

    /* Keep DDR ranges owned by the GPU until completion or reset drain */
    GPU& startDirect(const TriangleRecord* vertices, uint32_t count, cullMode_e cull = CULL_NONE);
    GPU& startGeometry(cullMode_e cull = CULL_NONE);
    GPU& startRaster();
    GPU& stopRaster();
    GPU& resumeRaster();

    Completion waitGeometry(uint32_t polls = POLL_LIMIT) const;
    Completion waitRaster(uint32_t polls = POLL_LIMIT) const;
    Completion waitDirect(uint32_t polls = POLL_LIMIT) const;
    bool reset(uint32_t polls = POLL_LIMIT);

    bool isBusy() const {
        return (geometry->feederStatus & BUSY) || (raster->status & BUSY);
    }

    uint32_t getNotifyId() const {
        return raster->status >> 6;
    }

    enum feederError_e {
        RANGE_ERROR = 1 << 2,
        PRIMITIVE_OVERFLOW = 1 << 3,
        DDR_ERROR = 1 << 4
    };

    uint32_t getFeederErrors() const {
        return geometry->feederStatus & FEEDER_ERRORS;
    }


//====================================================================================
//      INTERRUPTS
//====================================================================================

    enum geometryInterrupt_e {
        GE_BUSY = 1 << 0,
        GE_DONE = 1 << 1,
        GE_STALL = 1 << 2,
        GE_CLIP_ERROR = 1 << 3,
        GE_PERSPECTIVE_ERROR = 1 << 4
    };

    enum rasterInterrupt_e {
        RE_DONE = 1 << 0,
        RE_PAUSED = 1 << 1,
        RE_COMMAND_ERROR = 1 << 2,
        RE_CONFIG_ERROR = 1 << 3,
        RE_ADDRESS_ERROR = 1 << 4,
        RE_MATH_ERROR = 1 << 5
    };

    GPU& setGeometryInterrupts(uint32_t mask) {
        geometry->interruptEnable = mask;
        return *this;
    }

    GPU& setRasterInterrupts(uint32_t mask) {
        raster->interruptEnable = mask;
        return *this;
    }

    uint32_t getGeometryInterrupts() const {
        return geometry->interruptPending & geometry->interruptEnable;
    }

    uint32_t getRasterInterrupts() const {
        return raster->interruptPending & raster->interruptEnable;
    }

    /* Write one to clear only the events captured by the handler */
    GPU& clearGeometryInterrupts(uint32_t events) {
        geometry->interruptPending = events;
        return *this;
    }

    GPU& clearRasterInterrupts(uint32_t events) {
        raster->interruptPending = events;
        return *this;
    }


//====================================================================================
//      DDR DATA AND COMMAND ENCODING
//====================================================================================

    static void packTriangle(TriangleRecord& record, const Vertex (&vertices)[3]);

    /* Commands are DDR words. The texture address must be 16-byte aligned,
     * draw counts fit in 28 bits and notification IDs in 26 bits */
    [[nodiscard]] static uint32_t loadTextureCommand(const uint16_t* texels) {
        return 0x10000000 | (address(texels) >> 4);
    }

    [[nodiscard]] static constexpr uint32_t drawCommand(uint32_t count) {
        return 0x20000000 | count;
    }

    [[nodiscard]] static constexpr uint32_t notifyCommand(uint32_t id) {
        return 0x30000000 | id;
    }

    [[nodiscard]] static constexpr uint32_t clearDepthCommand(uint16_t value) {
        return 0x40000000 | value;
    }

    static uint32_t address(const void* pointer) {
        return static_cast<uint32_t>(reinterpret_cast<uintptr_t>(pointer));
    }

    /* ApogeoRV writes back and invalidates its data cache on this fence */
    static void memoryFence() {
        asm volatile ("fence rw, rw" ::: "memory");
    }

private:

    static constexpr uint32_t ENABLE = 1 << 0;
    static constexpr uint32_t START = 1 << 1;
    static constexpr uint32_t STOP = 1 << 2;
    static constexpr uint32_t RESET = 1 << 3;
    static constexpr uint32_t COUNTERS = 1 << 8;
    static constexpr uint32_t GE_DIRECT = 1 << 9;
    static constexpr uint32_t RE_DIRECT = 1 << 4;

    static constexpr uint32_t BUSY = 1 << 0;
    static constexpr uint32_t DONE = 1 << 1;
    static constexpr uint32_t RASTER_PAUSED = 1 << 3;
    static constexpr uint32_t RASTER_ERROR = 1 << 5;
    static constexpr uint32_t FEEDER_ERRORS = RANGE_ERROR | PRIMITIVE_OVERFLOW | DDR_ERROR;

    bool geometryFault(uint32_t feederStatus) const;
};

#endif

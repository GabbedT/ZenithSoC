/*
 * Compare four complete QVGA render and present paths on a textured mesh
 *
 * Two layers of tiles exercise vertex transformation, texture gradients,
 * depth writes and occlusion. An independent inverse mapping checks each
 * copied frame after the timed interval, including the untouched border
 */
#include "test_support.h"

#include "Serial_IO.h"
#include "driver/DMA.h"

namespace GpuTest {

namespace {

//===== Shared model and material ===================================================

constexpr int GRID = 8;
constexpr int TILE = 16;
constexpr int SIDE = GRID * TILE;
constexpr int X0 = (WIDTH - SIDE) / 2;
constexpr int Y0 = (HEIGHT - SIDE) / 2;
constexpr int TRIANGLES = GRID * GRID * 2 * 2;
constexpr int ONE = GPU::FIXED_ONE;
constexpr int FRAMES = 4;
constexpr int TEXELS = 8;

struct Tile {
    int x, y, z;
    bool reverse;
};

struct Transform {
    int32_t matrix[16];
};

Tile model[2 * GRID * GRID];
GPU::TriangleRecord mesh[TRIANGLES];
alignas(16) uint16_t texture[TEXELS * TEXELS];
alignas(16) uint32_t commands[2];
/* Two adjacent Q0.16 samples per word allow aligned CPU clears and writes */
alignas(16) uint32_t depthPairs[WIDTH * HEIGHT / 2];

void buildModel() {
    /* Unique opaque texels expose both UV axes and mirrored addressing */
    for (int i = 0; i < TEXELS * TEXELS; ++i) {
        texture[i] = ((i + 1) << 8) | 0xaf;
    }

    int index = 0;
    for (int layer = 0; layer < 2; ++layer) {
        for (int y = 0; y < GRID; ++y) {
            for (int x = 0; x < GRID; ++x) {
                /* The middle layer loses half its tests against the first */
                const int front = (x + x / 2 + y) % 2 == 0 ? ONE / 4 : 3 * ONE / 4;
                const int z = layer == 0 ? front : ONE / 2;
                model[index] = {x - GRID / 2, y - GRID / 2, z, layer == 1};

                GPU::Vertex corner[4];
                for (int i = 0; i < 4; ++i) {
                    const int dx = i & 1;
                    const int dy = i >> 1;
                    const int u = layer == 0 ? dx : 1 - dx;
                    corner[i] = {(model[index].x + dx) * ONE, (model[index].y + dy) * ONE,
                                 z, ONE, u * ONE, dy * ONE, 0xffff};
                }

                const GPU::Vertex first[] = {corner[0], corner[1], corner[2]};
                const GPU::Vertex second[] = {corner[1], corner[3], corner[2]};
                GPU::packTriangle(mesh[2 * index], first);
                GPU::packTriangle(mesh[2 * index + 1], second);
                ++index;
            }
        }
    }

    commands[0] = GPU::loadTextureCommand(texture);
    commands[1] = GPU::clearDepthCommand(0xffff);
}

#if defined(GPU_TEST_mesh_video)

#include "poses.h"

//===== Animated mesh capture ======================================================

bool captureMesh() {
    GPU gpu;
    DMA dma(false);
    DMA::error_e error;

    /* Frame storage starts above firmware and stack in the simulated DDR */
    constexpr uint32_t CAPTURE_BASE = DDR_BASE + 0x01000000;
    clear(renderSurface, 0x112);
    if (!configure(gpu, displaySurface)) {
        return false;
    }

    /* A curved two-colour motif makes the mirrored UVs visible in motion */
    const uint16_t palette[] = {
        0x146f, 0x169f, 0x3ccf, 0xafff, 0xafff, 0x3ccf, 0x169f, 0x146f,
        0x169f, 0x3ccf, 0xafff, 0x146f, 0x146f, 0xafff, 0x3ccf, 0x169f,
        0x3ccf, 0xafff, 0x146f, 0x124f, 0x124f, 0x146f, 0xafff, 0x3ccf,
        0xafff, 0x146f, 0x124f, 0xfb6f, 0xf64f, 0x124f, 0x146f, 0xafff,
        0xafff, 0x146f, 0x124f, 0xf64f, 0xd35f, 0x124f, 0x146f, 0xafff,
        0x3ccf, 0xafff, 0x146f, 0x124f, 0x124f, 0x146f, 0xafff, 0x3ccf,
        0x169f, 0x3ccf, 0xafff, 0x146f, 0x146f, 0xafff, 0x3ccf, 0x169f,
        0x146f, 0x169f, 0x3ccf, 0xafff, 0xafff, 0x3ccf, 0x169f, 0x146f
    };
    for (int i = 0; i < TEXELS * TEXELS; ++i) {
        texture[i] = palette[i];
    }

    gpu.setTexture(GPU::TEXTURE_8)
       .setShading(false, true)
       .setDepthBuffer(reinterpret_cast<uint16_t*>(depthPairs), WIDTH * HEIGHT)
       .setDepthTest(GPU::LESS)
       .setCommandRange(commands, 1);
    GPU::memoryFence();
    gpu.startRaster();
    if (!check(gpu.waitRaster() == GPU::Completion::Done, "video texture")) {
        return false;
    }
    gpu.setCommandRange(commands + 1, 1);

    uint32_t destination = CAPTURE_BASE;
    for (const Transform& pose : poses) {
        /* Clear colour and depth concurrently before drawing the moving mesh */
        dma.start(GPU::address(renderSurface.words), GPU::address(displaySurface.words),
                  DMA::WORD, FRAME_WORDS, &error);
        if (!check(error == DMA::NO_ERROR, "video background start")) {
            return false;
        }
        gpu.setMatrix(pose.matrix).startRaster();
        dma.wait(&error, GPU::POLL_LIMIT);
        if (!check(error == DMA::NO_ERROR, "video background") ||
            !check(gpu.waitRaster() == GPU::Completion::Done, "video depth")) {
            return false;
        }
        gpu.startDirect(mesh, TRIANGLES);
        if (!check(gpu.waitDirect() == GPU::Completion::Done, "video render")) {
            return false;
        }
        dma.copy(GPU::address(displaySurface.words), destination, DMA::WORD,
                 FRAME_WORDS, &error, GPU::POLL_LIMIT);
        if (!check(error == DMA::NO_ERROR, "video capture")) {
            return false;
        }
        destination += FRAME_BYTES;
    }
    constexpr int count = sizeof(poses) / sizeof(poses[0]);
    return check(gpu.raster->trianglesDone == count * TRIANGLES, "video triangle count");
}

#else

Surface output[FRAMES];

Transform prepare(int frame) {
    /* Scale model units to 16 pixels and reflect each axis independently */
    const int sx = (2 * TILE * ONE + WIDTH / 2) / WIDTH;
    const int sy = (2 * TILE * ONE + HEIGHT / 2) / HEIGHT;
    return {{frame & 1 ? -sx : sx, 0, 0, 0,
             0, frame & 2 ? sy : -sy, 0, 0,
             0, 0, ONE, 0,
             0, 0, 0, ONE}};
}


//===== Software rasterizer ========================================================

void drawCpu(Surface& target, const Transform& transform) {
    for (uint32_t& pair : depthPairs) {
        pair = 0xffffffff;
    }

    const int sx = transform.matrix[0];
    const int sy = -transform.matrix[5];
    auto* bytes = reinterpret_cast<uint8_t*>(target.words);

    for (const Tile& tile : model) {
        /* Orthographic projection preserves the square and constant depth
         * Merge the adjacent triangle spans across their common diagonal */
        const int x = tile.x + (sx < 0);
        const int y = tile.y + (sy < 0);
        const int left = ((ONE + sx * x) * (WIDTH / 2) + ONE / 2) >> 16;
        const int top = ((ONE + sy * y) * (HEIGHT / 2) + ONE / 2) >> 16;
        const bool flip = (sx < 0) != tile.reverse;
        const uint32_t pair = static_cast<uint32_t>(tile.z) * 0x10001;

        for (int row = 0; row < TILE; ++row) {
            const int v = (sy < 0 ? TILE - 1 - row : row) / 2;
            const int base = (top + row) * WIDTH + left;

            /* Each texel covers two aligned pixels with identical depth
             * Pack the pair into three bytes without a read-modify-write */
            for (int col = 0; col < TILE; col += 2) {
                const int pos = base + col;
                if (pair >= depthPairs[pos / 2]) {
                    continue;
                }

                depthPairs[pos / 2] = pair;
                const int u = flip ? TEXELS - 1 - col / 2 : col / 2;
                const uint16_t rgb = texture[v * TEXELS + u] >> 4;
                const int offset = pos * 3 / 2;
                bytes[offset] = rgb;
                bytes[offset + 1] = (rgb >> 8) | (rgb << 4);
                bytes[offset + 2] = rgb >> 4;
            }
        }
    }
}


//===== Independent reference ======================================================

bool validate() {
    /* Precompute the two possible horizontal orientations for every texel row */
    uint32_t rows[2][TEXELS][6];
    for (int flip = 0; flip < 2; ++flip) {
        for (int v = 0; v < TEXELS; ++v) {
            uint64_t bits = 0;
            int count = 0;
            int word = 0;
            for (int x = 0; x < TILE; ++x) {
                const int u = flip ? 7 - x / 2 : x / 2;
                bits |= static_cast<uint64_t>(texture[8 * v + u] >> 4) << count;
                count += 12;
                if (count >= 32) {
                    rows[flip][v][word++] = bits;
                    bits >>= 32;
                    count -= 32;
                }
            }
        }
    }

    clear(renderSurface);
    for (int frame = 0; frame < FRAMES; ++frame) {
        if (!check(guardsIntact(output[frame]), "mesh copy guards")) {
            return false;
        }

        for (int y = 0; y < SIDE; ++y) {
            const int sourceY = frame & 2 ? SIDE - 1 - y : y;
            for (int x = 0; x < GRID; ++x) {
                const int sourceX = frame & 1 ? GRID - 1 - x : x;
                const bool middleWins = (sourceX + sourceX / 2 + sourceY / TILE) % 2 != 0;
                const int flip = middleWins ^ (frame & 1);
                const int offset = ((Y0 + y) * WIDTH + X0 + x * TILE) * 3 / 8;
                for (int i = 0; i < 6; ++i) {
                    renderSurface.words[offset + i] = rows[flip][sourceY % TILE / 2][i];
                }
            }
        }

        for (uint32_t i = 0; i < FRAME_WORDS; ++i) {
            if (output[frame].words[i] != renderSurface.words[i]) {
                Serial_IO::printf("Frame %u word %u expected=%x actual=%x\n",
                                  frame, i, renderSurface.words[i], output[frame].words[i]);
                return false;
            }
        }
    }
    return true;
}

//===== Timed schedule ==============================================================

void copyCpu(const Surface& source, Surface& destination) {
    for (uint32_t i = 0; i < FRAME_WORDS; ++i) {
        destination.words[i] = source.words[i];
    }
}

bool measure(bool useGpu, bool useDma) {
    GPU gpu;
    DMA dma(false);
    DMA::error_e error = DMA::NO_ERROR;
    Surface* targets[] = {&renderSurface, &displaySurface};
    Transform transforms[FRAMES];

    for (Surface* target : targets) {
        clear(*target);
    }
    for (Surface& surface : output) {
        clear(surface, 0xddd);
    }

    if (useGpu) {
        if (!configure(gpu, renderSurface)) {
            return false;
        }
        gpu.setTexture(GPU::TEXTURE_8)
           .setShading(false, true)
           .setDepthBuffer(reinterpret_cast<uint16_t*>(depthPairs), WIDTH * HEIGHT)
           .setDepthTest(GPU::LESS)
           .setCommandRange(commands, 1);
        GPU::memoryFence();
        gpu.startRaster();
        if (!check(gpu.waitRaster() == GPU::Completion::Done, "texture upload")) {
            return false;
        }
        gpu.setCommandRange(commands + 1, 1);
    }

    GPU::memoryFence();
    const uint32_t begin = cycles();
    int prepared = 0;
    int overlapped = 0;

    for (int frame = 0; frame < FRAMES; ++frame) {
        Surface& target = *targets[frame % 2];
        if (prepared == frame) {
            transforms[frame] = prepare(frame);
            ++prepared;
        }

        if (useGpu) {
            gpu.setMatrix(transforms[frame].matrix)
               .setFrameBuffer(target.words, GPU::QVGA_320x240)
               .startRaster();
            if (!check(gpu.waitRaster() == GPU::Completion::Done, "depth clear")) {
                return false;
            }
            gpu.startDirect(mesh, TRIANGLES);

            /* Reuse immutable geometry and queue the next two model transforms */
            while (prepared < FRAMES && prepared <= frame + 2) {
                transforms[prepared] = prepare(prepared);
                ++prepared;
                if (gpu.isBusy()) {
                    ++overlapped;
                }
            }

            if (!useDma && frame > 0) {
                copyCpu(*targets[(frame - 1) % 2], output[frame - 1]);
            }
            if (!check(gpu.waitDirect() == GPU::Completion::Done, "textured mesh")) {
                return false;
            }
        } else {
            drawCpu(target, transforms[frame]);
        }

        if (useDma) {
            /* The previous source becomes writable again on the next iteration */
            if (frame > 0) {
                dma.wait(&error, GPU::POLL_LIMIT);
                if (!check(error == DMA::NO_ERROR, "mesh copy completion")) {
                    return false;
                }
            }
            if (!useGpu) {
                GPU::memoryFence();
            }
            dma.start(GPU::address(target.words), GPU::address(output[frame].words),
                      DMA::WORD, FRAME_WORDS, &error);
            if (!check(error == DMA::NO_ERROR, "mesh copy start")) {
                return false;
            }
        } else if (!useGpu || frame == FRAMES - 1) {
            copyCpu(target, output[frame]);
        }
    }

    if (useDma) {
        dma.wait(&error, GPU::POLL_LIMIT);
        if (!check(error == DMA::NO_ERROR, "mesh copy drain")) {
            return false;
        }
    }
    GPU::memoryFence();
    const uint32_t total = cycles() - begin;

    Serial_IO::write("MESH frames=");
    Serial_IO::write(FRAMES, Serial_IO::DEC);
    Serial_IO::write(" triangles/frame=");
    Serial_IO::write(TRIANGLES, Serial_IO::DEC);
    Serial_IO::write(" total=");
    Serial_IO::write(total, Serial_IO::DEC);
    Serial_IO::write(" cycles\n");
    if (useGpu) {
        Serial_IO::printf("Retired=%u rejected=%u ahead during render=%u\n",
                          gpu.raster->trianglesDone, gpu.raster->depthRejections, overlapped);
        if (!check(gpu.raster->trianglesDone == TRIANGLES * FRAMES, "triangle count") ||
            !check(gpu.raster->depthRejections == FRAMES * SIDE * SIDE / 2, "depth rejects") ||
            !check(overlapped == FRAMES - 1, "transform overlap")) {
            return false;
        }
    }

    return check(guardsIntact(renderSurface) && guardsIntact(displaySurface), "target guards") &&
           validate();
}

#endif

}

int runMesh() {
    buildModel();
#if defined(GPU_TEST_mesh_video)
    return captureMesh() ? 0 : 1;
#elif defined(GPU_TEST_mesh_cpu)
    return measure(false, false) ? 0 : 1;
#elif defined(GPU_TEST_mesh_dma)
    return measure(false, true) ? 0 : 1;
#elif defined(GPU_TEST_mesh_gpu)
    return measure(true, false) ? 0 : 1;
#else
    return measure(true, true) ? 0 : 1;
#endif
}

}

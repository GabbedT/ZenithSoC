# ZenithSoC GPU tests and programming guide

Start with the [GPU programming handoff](GPU_HANDOFF.md) for a complete first triangle and the buffer ownership rules.

From the repository root, with the RV32 toolchain and Verilator environment on
your path:

```sh
source setenv.sh
make -C tb gpu
make -C sw/test/gpu benchmark
make -C sw/test regress TEST=gpu
make -C sw/test/gpu pipeline
make -C sw/test/gpu check-video
make -C sw/test run TEST=gpu CASE=functional
make -C sw/test run TEST=gpu CASE=benchmark
make -C sw/test/gpu demo VGA=1
make -C sw/test/gpu demo VGA_FRAMES=out/gpu-frames VGA_VIDEO=out/gpu-demo.mp4
```

The standalone RTL tests in `tb` exercise the DDR arbiter and geometry feeder.
The `regress` target runs the functional suite and two-triangle benchmarks. Use `pipeline`
to run just the eight-frame scheduling comparison. The simulator reports
`[ZTB] PASS` on success. Each firmware builds in `sw/test/out/gpu/<case>/`.

The demo displays eight distinct scenes. `check-video` saves a fresh PNG
sequence under `sw/test/out/gpu/demo/` and uses Python 3 to verify every
scanout pixel in order. Add `VGA_VIDEO=out/demo.mp4` to encode the same run.
Relative capture paths start at `tb/verilator/`. Choose a fresh directory
for each explicit PNG sequence. See the [Verilator guide](../../../tb/verilator/README.md)
for video backends and viewer options.

## Recording the animated mesh

Run `make -C sw/test/gpu mesh-video` to create
`tb/verilator/out/prisma-mesh.mp4`. This requires Python 3, NumPy and
GStreamer with rawvideoparse, x264enc and mp4mux. The default runs four
simulations at once. Set `VIDEO_JOBS=2` to use less memory.

The video uses the benchmark's 256 triangles with a contrasting texture
and a continuous rotation, tilt and perspective transform. The renderer
clears the background and depth each frame. DMA saves the rendered images
in DDR in 15 independent batches of 20 poses. The simulator dumps those
images directly, bypassing VGA scanout. Use `check-video` for pin-level VGA
verification. Playback is 30 fps for 10 seconds, with each QVGA pixel
expanded to a 4×4 block.

To re-encode existing batches without rerunning RTL, use
`python3 sw/test/gpu/mesh_video.py --encode-only` from the repository root.

## Comparing CPU, GPU and DMA throughput

Run `make -C sw/test/gpu benchmark` for the four-way comparison. Python 3
runs four isolated Verilator instances in parallel and prints a table only
after every firmware passes. Each speedup divides the CPU-only cycle total
by the corresponding four-frame total. Host execution time and VGA pacing
do not enter the calculation. To reproduce a single result, use
`make -C sw/test/gpu run CASE=mesh_both`. The other cases are `mesh_cpu`,
`mesh_dma` and `mesh_gpu`. The parallel runner writes each log to
`sw/test/out/gpu/<case>/simulation.log`.

The [mesh workload](mesh.cpp) transforms two 8×8 layers of textured tiles
per frame. Each tile consists of two triangles, giving 256 triangles per
frame. The four transforms scale and reflect the model across the two axes.
An 8×8 opaque RGBA4444 texture covers each 16×16 tile. The first layer
alternates depths around the second layer, which reverses U so a wrong
depth decision changes the visible image. Half of the second layer fails
the strict LESS test.

All four paths time transform preparation, a full depth clear, rendering,
a 115,200-byte packed RGB444 copy per frame, and the final handoff fence.
Static mesh construction, texture upload, initial background fill, UART
output and validation are outside the interval. The 128×128 mesh replaces
the same pixels on each 320×240 surface. The CPU takes advantage of this
orthographic geometry to merge adjacent triangle spans and process pairs
of pixels with identical depth and texture samples.

GPU runs reuse the packed vertices and prepare up to two future transforms
during rendering. The CPU or DMA copies the previous target while the GPU
draws the next one. CPU + DMA also overlaps copying with CPU rendering.
Each run checks every copied word against an independent screen-to-texture
mapping and checks the buffer guards. GPU runs additionally verify triangle
retirement, depth rejection counts and CPU preparation during rendering.

These results describe a resident, orthographic mesh. Dynamic vertex
uploads, perspective distortion and blending have different costs.

## Two-triangle microbenchmarks

Use `make -C sw/test run TEST=gpu CASE=benchmark` for the original latency
and scheduling tests.

`BENCH` measures single-frame latency for CPU, CPU + DMA, CPU + GPU and
CPU + GPU + DMA. Each mode draws two opaque triangles and then copies the
full 115,200-byte QVGA RGB444 result into a second DDR surface. The CPU
uses a scanline renderer with aligned 32-bit stores. Render and copy times
include handoff fences, MMIO setup and completion waits. Scene packing,
background initialization, static GPU configuration and pixel validation
are outside these single-frame measurements.

`STREAM` compares serial and pipelined CPU + GPU + DMA scheduling on the
same eight changing scenes. Both schedules include CPU vertex preparation.
The benchmark keeps all eight copied images so it can check every packed
word against the CPU renderer and verify buffer guards after timing.

- `total` includes the first scene preparation through the final DMA drain.
- `average` divides that total by eight.
- `steady` averages the seven intervals between GPU completions. It excludes
  the first render and final copy, and measures throughput without VGA pacing.
- `GPU busy` counts raster engine cycles. `CPU prep` includes packing and
  publishing the vertex records. The overlap counters count future frames
  only when the corresponding engines are still busy after publication.

All times are simulated cycles. Divide by 100 for microseconds at 100 MHz.

## Keeping the GPU busy

[FrameStream](frame_stream.cpp) uses three vertex slots and two render
targets. While the GPU renders frame N, the CPU prepares N+1 and N+2 as
slots become available, and DMA copies N−1. A batch fence publishes the
new records. The CPU never overwrites the active GPU input. Before starting
another copy, the scheduler waits for the previous one to finish, freeing
its source for the next render. Call `drain()` before reading the last copy.

The example initializes each background once because both opaque triangles
together overwrite the same rectangle every frame. Clear or redraw any
uncovered pixels when changing the scene footprint. The stream disables
automatic DMA fences because the GPU and DMA own the surfaces between the
initial and final CPU fences. Keep the default fences for CPU-shared copies.

The [demo](demo.cpp) rotates three VGA buffers so the displayed frame, a
completed frame and the DMA destination stay separate. It waits for vertical
blank to swap addresses and therefore runs at the scanout rate.

## Programming the GPU

Use [GPU.h](../../lib/driver/GPU.h) and link [GPU.cpp](../../src/GPU.cpp).
The GPU's 32-bit MMIO window starts at `GPU_BASE` (`0x0001c400`). GE registers
start at offset `0x000` and RE registers at `0x100`.

1. Create a `GPU gpu;` instance. Its constructor leaves hardware state intact.
   `gpu.setFrameBuffer(pixels, GPU::QVGA_320x240)` sets both viewports and
   the complete framebuffer range. Use `GPU::VGA_640x480` for full resolution.
   Align the DDR surface to 16 bytes. It stores consecutive RGB444 pixels
   with 12 bits per pixel and no row padding. A QVGA framebuffer occupies
   115,200 bytes. Optional depth storage uses 16 bits per pixel.
2. Use `GPU::packTriangle` for every triple of input vertices. It accepts
   signed fixed-point coordinates with 16 fractional bits and RGBA4444
   in bits 15:0. Each triangle record occupies 64 bytes. Vertex and
   primitive ranges are half-open, with 16-byte-aligned bases and sizes
   that are multiples of 64. Use physical DDR addresses in
   `[0x80000000, 0x88000000)` for the GPU and DMA. The VGA scanout base is
   a DDR-relative offset, so subtract `0x80000000` before calling
   `VGA::setFrameBuffer`. For direct scanout of a GPU surface, set
   `vga.status->packedRgb444 = true` while VGA is disabled. This selects the
   GPU's packed 12-bit format using VGA status bit 21. To swap buffers, observe
   `vga.status->vsyncCounter` below 480 during active scanout, then wait
   for it to reach 480 or higher before changing the address in blanking.
3. Call `GPU::memoryFence()` before giving CPU-written ranges to the GPU
   or DMA. On ApogeoRV this writes back and invalidates the CPU data cache.
   Wait for the accelerator's completion and fence again before the CPU
   reads its results. Keep input and output buffers owned by the accelerators
   until their completion barriers. The `DMA` driver performs those fences by
   default.

### Direct rendering

The example assumes `pixels` is a cleared QVGA framebuffer and `vertices`
contains two packed triangle records in DDR. The driver starts the raster
engine before the geometry engine and enables performance counters.

```cpp
#include "driver/GPU.h"

bool render(GPU& gpu, void* pixels, const GPU::TriangleRecord* vertices) {
    if (!gpu.reset()) {
        return false;
    }

    gpu.identityMatrix()
       .setFrameBuffer(pixels, GPU::QVGA_320x240)
       .setShading(false)
       .disableTexture()
       .disableScissor()
       .disableBlend()
       .disableDepthTest();

    GPU::memoryFence();
    gpu.startDirect(vertices, 2);
    if (gpu.waitDirect() != GPU::Completion::Done) {
        return false;
    }

    GPU::memoryFence();
    return true;
}
```

### Buffered rendering

Use `gpu.setVertexRange(vertices, count).setPrimitiveRange(primitives, capacity)`
with counts in 64-byte records. Fence, call `gpu.startGeometry()`, and check
`gpu.waitGeometry()` for `GPU::Completion::Done`. Clipping can increase the
number of primitives and culling can decrease it. After a fresh reset,
`gpu.geometry->trianglesOut` reports the number produced.

Create a 32-bit command list in DDR using `GPU::drawCommand(count)`,
`GPU::clearDepthCommand(value)`, `GPU::loadTextureCommand(texels)` and `GPU::notifyCommand(id)`.
The texture source needs 16-byte alignment. Set the list using
`gpu.setCommandRange(commands, wordCount)`, fence, call `gpu.startRaster()`,
and check `gpu.waitRaster()`. A non-final notification returns
`GPU::Completion::Paused`. Read `gpu.getNotifyId()`, update any rendering
settings and call `gpu.resumeRaster()` to continue at the next command.

### Interrupts and recovery

GPU vector 10 combines the two engines. For example,
`gpu.setRasterInterrupts(GPU::RE_DONE | GPU::RE_PAUSED)` enables completion
and pause events. In the handler, read both banks with
`gpu.getGeometryInterrupts()` and `gpu.getRasterInterrupts()`. Record the
events before calling `gpu.clearGeometryInterrupts(ge).clearRasterInterrupts(re)`
with those same masks.
Keep fault interrupts masked when polling for errors so the handler leaves
the fault bits available to the polling methods.

For interrupt-driven completion, wait for the handler's event count to
change and then check `gpu.waitRaster(1)` once. In simulation, a GPU
interrupt during a continuous status poll caused ApogeoRV to repeat an
MMIO load after `mret` with its address register already overwritten. The
functional test uses the event count. The throughput test polls with GPU
interrupts disabled.

`gpu.getFeederErrors()` reports invalid ranges, primitive overflow and DDR
errors. Inspect `gpu.geometry->interruptPending` and
`gpu.raster->interruptPending` for engine faults. On an error or timeout,
call `gpu.reset()` and verify it succeeds before reusing buffers. It drains
outstanding requests and preserves configuration and surface memory.

The [functional test](functional.cpp) shows both submission modes, command
list resume, DDR guards and error recovery. See also the
[PrismaGPU reference](../../../hw/gpu/PrismaGPU/doc/integration.rst).

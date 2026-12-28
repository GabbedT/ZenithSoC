Video System
============

The CPU and DMA can program PrismaGPU over the peripheral bus. The geometry
engine (GE) reads triangles from DDR and can either store processed primitives
in DDR or feed them directly to the raster engine (RE). The RE accesses
commands, primitives, textures, depth and RGB444 color through independent
read and write ports. VGA scans a completed color surface from DDR.

Registers and submission
------------------------

The GPU window starts at ``0x0001_C400``. GE occupies offsets 0x000–0x0FF
and RE occupies 0x100–0x1FF. Both banks share interrupt vector 10. The
read-only word at 0x090 reports the SoC feeder status. Bits 0 through 4
are busy, done, invalid range, primitive overflow and DDR error respectively.

Use 16-byte aligned DDR addresses in the 128 MiB aperture starting at
``0x8000_0000``. GE ranges have exclusive ends and contain whole 64-byte
records. START snapshots the ranges. In buffered mode wait for successful
GE completion before drawing the resulting primitives. In direct mode start
RE first, then GE. The stream ends after the final vertex response and
PrismaGPU drains all remaining work.

Scanout and ownership
---------------------

CPU caches do not snoop DMA or GPU transfers. Fence before handing off
dirty buffers and again before reading completed results. Never modify
a live scanout surface. Program VGA with the DDR-relative byte offset
of a completed framebuffer. Set VGA control bit 21 while disabled to scan
packed GPU surfaces at three bytes per pair of RGB444 pixels. The reset
default uses one 16-bit slot per pixel. Both formats support 320×240 and
640×480 surfaces.

See ``sw/test/gpu/README.md`` for examples and ``tb/verilator/README.md``
for live viewing, PNG sequences and MP4 recording.

.. toctree::
   :maxdepth: 1

   ../peripherals/vga

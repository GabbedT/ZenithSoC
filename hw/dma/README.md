# DMA

The DMA copies bytes, halfwords or words between AXI devices/memory and DDR.
Both addresses advance by the element size as the destination accepts data. It
supports IO to DDR, DDR to IO, IO to IO and DDR to DDR copies. DDR addresses
use the physical 128 MiB aperture `0x80000000`–`0x87ffffff`; other addresses
use the AXI network's existing decode and error handling.

The four modules are `dma`, `dma_registers`, `dma_reader`, and `dma_writer`.
The reader and writer use parameter `DDR=0` for AXI and `DDR=1` for DDR.
Their instances are `axi_reader`, `ddr_reader`, `axi_writer`, and `ddr_writer`.
The DDR reader retains each aligned 128-bit response and supplies all requested
elements from that block. The DDR writer assembles elements into a 128-bit
packet, writing it at the block boundary or transfer end. Aligned word copies
therefore use one DDR command per four words. Partial blocks use byte strobes;
byte and halfword transfers also share complete DDR packets.

AXI remains 32-bit. NCMEM-to-DDR copies pipeline up to four element reads,
bounded by the current destination packet and transfer length. The AXI reader
retains responses internally when the writer stalls. A full DDR packet stops
further reads until its write completes. Other IO sources and IO destinations
keep one read outstanding to preserve peripheral side effects.

No standalone FIFO sits between the reader and writer. Each DDR endpoint holds
one block; the AXI reader holds at most four responses. Only one DDR request
is outstanding from DMA, and done waits for the final write. On error, DMA
flushes the valid prefix and drains accepted reads before reporting completion.
The endpoints support copies within either bus.

## Registers

Base: `DMA_BASE_ADDRESS` in `soc_parameters.sv`, `DMA_BASE` in `sw/lib/mmio.h`,
currently **`0x0001a400`**. Offsets are byte offsets; all registers are 32 bits.

| Offset | Register | Meaning |
| --- | --- | --- |
| `0x00` | SOURCE | First source byte address |
| `0x04` | TARGET | First destination byte address |
| `0x08` | SIZE | `0` byte, `1` halfword, `2` word; `3` is invalid |
| `0x0c` | COUNT | Number of elements, not number of bytes |
| `0x10` | CONTROL | Write bit 0 = 1 to start; reads return zero |
| `0x14` | STATUS | Read-only: bit 0 busy, bit 1 done, bit 2 error |
| `0x18`–`0x1c` | Reserved | Accesses return a slave error |

Configuration registers honor byte write strobes and retain their programmed
values. Writes while busy return a slave error and have no effect. Starting
clears the previous done/error status. Done and error remain until another
start or reset; an errored operation sets both done and error. There is no
DMA interrupt or abort command. A zero count completes without bus traffic.

Halfword and word addresses must be naturally aligned at both endpoints.
Invalid size, alignment, DDR aperture, or an access to the DMA's own register
window stops the operation before issuing that element. Read errors suppress
the corresponding element; a collected DDR prefix is flushed before reporting
the error. Write errors stop subsequent elements, and earlier completed writes
are retained. Errors and aperture boundaries are checked for each element;
copies are not atomic. There is no timeout for a device that never responds.
Overlapping source/destination regions are unsupported. There are no fixed
FIFO addresses. AXI reads fetch an aligned 32-bit word and select its byte
lanes; the target peripheral's normal read side effects still apply.

## SoC integration and ownership

CPU MMIO accesses program the DMA through a new AXI slave window. DMA uses
AXI master port 1 and one `dev2ddr_interface` port. DDR read and write owner
queues distinguish cache, VGA and DMA responses. The existing bounded VGA
urgency policy versus cache traffic is retained; DMA is served only when
both request queues are empty and can starve under sustained higher-priority
traffic. No cache/core pipeline latency was added.

The DDR port does not snoop CPU caches. Software must exclusively hand over
all shared cache lines, complete the existing `fence rw, rw` cache
writeback/invalidate operation before starting DMA, and avoid CPU accesses
to those lines until DMA completes. Invalidate stale CPU copies before
reading DMA output, using the same fence operation. Do not dirty destination
lines during DMA, since a later writeback could overwrite its output. Use
dedicated cache-line-aligned buffers to avoid sharing lines with live data.
NCMEM is non-cacheable and is suitable for CPU/DMA exchange.

## Software driver

`sw/lib/driver/DMA.h` and `sw/src/DMA.cpp` provide the `DMA` class. Add `DMA`
to the test's `DRIVERS` list or compile `sw/src/DMA.cpp` with the application.

```cpp
#include "driver/DMA.h"

DMA dma;
DMA::error_e error;
dma.copy(NC_MEMORY_BASE, 0x81000000, DMA::WORD, 16, &error);
if (error != DMA::NO_ERROR) {
    // Handle the transfer error.
}
```

`start` launches a transfer without waiting. `wait` polls for completion;
`copy` combines both. `isBusy`, `isDone`, and `hasError` read hardware status.
Sizes are `DMA::BYTE`, `DMA::HALF_WORD`, and `DMA::WORD`; count is in elements.
The constructor only maps registers and leaves active transfers untouched.

`start` rejects busy hardware, invalid sizes, and misaligned addresses before
programming registers. Other address/bus faults return `TRANSFER_ERROR` on
completion. Each operation sets the optional error output, including
`NO_ERROR` on success. `wait` returns `NOT_STARTED` if hardware has no result.
The default timeout is 1,000,000 status polls; zero skips polling. A `TIMEOUT`
does not abort DMA or return buffer ownership: call `wait` again before
reusing buffers. Earlier writes may remain after a transfer error.

`start` performs the cache fence before handoff, and `wait` fences after
completion, including failed transfers. Status queries alone do not perform
cache maintenance. Buffers must remain exclusively owned by DMA between
start and completion. Use one controlling context for the hardware instance.

`DMA(false)` explicitly skips cache fences. Use it only after cache-line
ownership has been transferred and while the CPU avoids cached accesses to
the DMA buffers. The default constructor retains cache maintenance.

`DMAFrameBuffer` stages sequential RGB444 pixels through two 1 KiB NCMEM
buffers. `getBuffer()` returns the writable word buffer; `commit(count)`
launches it and returns the other buffer. `finish()` waits for the final
transfer. `write(pixel)` also supports individual pixels and odd tails.
Bulk and per-pixel writes must not be mixed in the same uncommitted buffer.
The constructor fences once per frame; chunks skip global cache flushes.
CPU code must not access the DDR target until completion. A timeout leaves
the DMA buffer owned by hardware; retain ownership and handle the error.
See `docs/dma_framebuffer_benchmark.md` for the measured overlap and costs.

## Verification

From the repository root:

```sh
make -C tb/dma test
make -C sw/test run TEST=dma
make -C sw/test run TEST=dma_bandwidth
```

The RTL regression uses the real AXI network and DDR arbiter, checks all
directions, sizes and lane offsets, compares complete destination contents
and request counts, and covers stalled buses, errors, reprogramming while
busy, zero counts, aperture crossing, reset, and cache/VGA contention.
The firmware test programs the integrated SoC through CPU MMIO and checks
all four directions and sizes, including CPU reads through the data cache.
The RTL test checks exact DDR command counts, packed byte strobes and prefix
draining on errors, pipelined RAM reads and delayed error responses.
See [`dma_axi_pipeline.md`](../../docs/dma_axi_pipeline.md) for the current
measurements and [`dma_ddr_packing.md`](../../docs/dma_ddr_packing.md) for the
earlier DDR packing measurements.

The later [framebuffer CPU-path profile](../../docs/dma_framebuffer_profile.md)
compares revised application loops against the original direct CPU baseline.

A direct comparison against CPU `memcpy` and proposed use cases are in
[DMA usefulness](../../docs/dma_usefulness.md).

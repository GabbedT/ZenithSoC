AXI Bus
=======

Overview
--------

The peripheral interconnect has two master ports by default: CPU at index 0
and the DMA at index 1. ``AXI_MASTER_NUMBER`` can also select a
single master or a larger number. Slave address ranges remain configurable.
Read and write arbitration are independent, so a read and a write can proceed
concurrently, including transactions from different masters.

This is a single-beat, 32-bit interconnect with native start/CTS interfaces
and internal AXI4-Lite-style channels. The internal write adapter presents
address and data together; this is not an interface for arbitrary external
AXI masters with independently arriving AW and W channels.

Architecture
------------

* ``axi_master`` retains each accepted native payload. Writes and CPU reads
  allow one outstanding request; selected read masters use credit tracking.
* Each slave has independent read and write round-robin arbiters. Write
  ownership lasts through the response; read arbitration releases on address
  acceptance and a response-owner queue tracks accepted requests.
* ``axi_router`` decodes each master's address before arbitration. It keeps
  responses ordered per master, including unmapped-address errors. A master
  changing read targets waits for its previous target's responses to drain.
* ``axi_slave`` adapts request/done signals and retains read addresses for
  peripherals that decode them at response completion.

Different slaves proceed concurrently in either direction. A slow slave blocks
only requests to that slave. Each slave allows one outstanding write and, by
default, one outstanding read. Arbitration does not impose a timeout. With
responsive slaves, a continuously pending master receives an address grant
after at most ``AXI_MASTER_NUMBER - 1`` other eligible address grants.

``PIPELINED_READ_MASTERS`` and ``PIPELINED_READ_SLAVES`` are endpoint bitmaps,
defaulting to zero. Selected endpoints allow ``READ_DEPTH`` outstanding reads
(default four). ZenithSoC enables DMA master 1 and NCMEM slave 8. NCMEM accepts
one read per clock. Other IO peripherals retain serialized reads. Pipelined
slaves must complete requests in acceptance order; the bus has no transaction
IDs. Response storage and credits prevent overflow under AXI response stalls.

An uncontended request reaches its slave in the cycle after native acceptance.
Arbitration adds no register stage. CPU read cancellation and native interface
latency remain unchanged.

Master Interface
----------------

All master-side signals are packed arrays indexed by master number.
Addresses and data have shape ``[AXI_MASTER_NUMBER-1:0][31:0]``; strobes have
shape ``[AXI_MASTER_NUMBER-1:0][3:0]``. Start, CTS, done, invalidation and error
signals have shape ``[AXI_MASTER_NUMBER-1:0]``.

* A request is accepted on a rising clock edge with ``start_i[m] && cts_o[m]``.
  Hold start and the payload until this handshake. Once accepted, the master
  adapter retains the payload through arbitration and slave backpressure.
* Each direction has its own CTS and completion. Do not submit a second
  request while its CTS is low. A pulse-only source must retain a stalled
  request externally, as the CPU adapter in ``ZenithSoC.sv`` does.
* ``write_done_o[m]`` or ``read_done_o[m]`` completes exactly one request.
  Read data is valid with read done. Responses are always consumed; the
  native interface has no response-backpressure input.
* Errors assert only with the owning master's done signal. A peripheral
  error returns SLVERR; an unmapped address returns DECERR without accessing
  a slave. Both cases complete normally and release arbitration.
* Read and write ordering is preserved separately per master. There is no
  implicit ordering between the two directions or between different masters.
  A DMA must wait for completion when it needs a read/write dependency.

Read Cancellation
~~~~~~~~~~~~~~~~~

``read_invalid_i[m]`` cancels that master's outstanding reads. Invalidation wins over
new input acceptance and suppresses completion in the same cycle.

Before a slave accepts the address, cancellation removes the request without
a peripheral access. After acceptance, the bus drains the response and
discards its data, completion and error. CTS remains low until that drain
finishes. An accepted peripheral operation cannot be undone.

Peripherals must always complete accepted requests, including cancelled CPU
reads. Do not connect a CPU flush directly to a shared slave's cancellation
input: that could abort a different master's transaction or prevent the bus
from draining a response. Boot RAM and non-cacheable RAM use this rule in
``ZenithSoC.sv``. Reset clears pending requests, grants and responses.

Configuration
-------------

.. code-block:: systemverilog

   axi_network #(
       .AXI_SLAVE_NUMBER   ( NETWORK_DEVICES    ),
       .LOW_SLAVE_ADDRESS  ( LOW_SLAVE_ADDRESS  ),
       .HIGH_SLAVE_ADDRESS ( HIGH_SLAVE_ADDRESS ),
       .AXI_MASTER_NUMBER  ( 2                  ),
       .PIPELINED_READ_MASTERS ( 2'b10 ),
       .PIPELINED_READ_SLAVES  ( NETWORK_DEVICES'(1) << _NC_MEM_ )
   ) interconnection (
       // Master arrays: [0] CPU, [1] DMA.
       // Slave arrays retain their existing indices.
   );

Ranges are inclusive, must not overlap, and must satisfy low <= high.
Gaps are allowed. The master count parameter follows the existing three
parameters so their positional order remains unchanged; use named parameters
in new code. Legacy scalar connections require ``AXI_MASTER_NUMBER=1`` and
must follow the start/CTS handshake.

DMA Integration
---------------

``ZenithSoC.sv`` connects the DMA's native master signals to port 1, including
CTS, completion, read data and errors. DMA read invalidation is tied low.
The CPU bus-error interrupt uses only port 0 errors; DMA failures are recorded
in its polled status register at ``0x0001_A414``.

This fabric reaches the existing peripheral, boot-memory and non-cacheable
memory windows. See :doc:`memory_map` for their addresses. Cached DDR traffic
uses a separate interconnect. The DMA also connects directly to the DDR
arbiter alongside the cache, VGA, and four PrismaGPU channels. Arbitration
rotates among eligible clients within each direction and alternates between
reads and writes under contention. Urgent VGA requests have bounded priority.
Independent owner queues route read data and write completions in order.
The DDR endpoints retain
and pack 128-bit blocks; AXI transfers remain 32-bit. DMA prefetches up to four
NCMEM elements within the current destination DDR packet, with an internal
response queue. Other IO sources and IO destinations use serialized DMA reads.
On an error, accepted reads drain before the job finishes. A full packet waits for
its write completion, and transfer status completes after the final write.
There is no hardware cache snooping: software must flush/invalidate shared
cache lines and transfer exclusive buffer ownership around DMA operations.
See ``hw/dma/README.md`` for registers and the cache-maintenance contract.

Slave Interface
---------------

A request is generated only when the selected slave is ready and not busy.
Each accepted request must produce exactly one done indication; supply read
data and error with read done, and write error with write done. The endpoint
registers responses before returning them to the requester. Unselected
slaves receive no request. Address/data values outside a request are not
valid new transactions.

Limitations and Verification
----------------------------

No bursts, exclusive accesses, locked transfers or QoS are implemented.
There is no response timeout or hardware cache snooping.

Run the dedicated regression from the repository root:

.. code-block:: sh

   make -C tb/bus test
   make -C tb/bus test MASTERS=1
   make -C tb/bus test MASTERS=3
   make -C tb/bus pipeline

It checks simultaneous slaves and directions, byte strobes, stalled slaves,
response ownership, address and slave errors, cancellation before and after
acceptance, and reset recovery, with assertions enabled.

The pipeline regression also checks one-read-per-clock throughput, four-read
credits, ordered data/errors across target changes, response backpressure,
full-queue replacement, cancellation and reset. The DMA regression covers
pipelined byte/halfword/word transfers, packet boundaries and draining
speculative RAM reads after errors.

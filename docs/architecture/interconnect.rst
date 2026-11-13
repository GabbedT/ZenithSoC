AXI Bus
=======

Overview
--------

The peripheral interconnect has two master ports by default: CPU at index 0
and a reserved DMA port at index 1. ``AXI_MASTER_NUMBER`` can also select a
single master or a larger number. Slave address ranges remain configurable.
Read and write arbitration are independent, so a read and a write can proceed
concurrently, including transactions from different masters.

This is a single-beat, 32-bit interconnect with native start/CTS interfaces
and internal AXI4-Lite-style channels. The internal write adapter presents
address and data together; this is not an interface for arbitrary external
AXI masters with independently arriving AW and W channels.

Architecture
------------

* ``axi_master`` buffers one request per direction for each master.
* ``axi_arbiter`` selects requesters in round-robin order, independently for
  reads and writes. It holds its grant until completion or cancellation of
  an unissued read.
* ``axi_router`` decodes the selected address, drives only the matching slave,
  and retains the response destination until completion.
* ``axi_slave`` translates bus handshakes to peripheral request/done signals.

There is one outstanding transaction per direction across the fabric, plus
one buffered request per direction at each waiting master. Even accesses to
different slaves share their direction's arbiter. A slow slave blocks that
direction until it responds; arbitration does not impose a timeout. With
responsive slaves, a continuously pending master is served after at most
``AXI_MASTER_NUMBER - 1`` other transactions.

An uncontended request reaches the slave in the cycle after master input
acceptance. Arbitration adds no register stage to that path. Masters can
submit the next transaction on the cycle of the previous completion.
The fabric does not pipeline multiple outstanding transactions in one
direction; throughput is limited by slave response latency. CPU private
region accesses already wait for their responses.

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

``read_invalid_i[m]`` cancels only that master's read. Invalidation wins over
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
       .AXI_MASTER_NUMBER  ( 2                  )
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

``ZenithSoC.sv`` instantiates two ports and ties port 1 requests, addresses,
data, strobes and invalidation low. Replace these tie-offs with the DMA's
native master signals and consume port 1 CTS, done, data and errors. The CPU
bus-error interrupt uses only port 0 errors; the DMA should handle its own
failures. Synthesis may remove the idle port until it is connected.

This fabric reaches the existing peripheral, boot-memory and non-cacheable
memory windows. See :doc:`memory_map` for their addresses. Cached DDR traffic
uses a separate interconnect; this change does not add a coherent DMA path
to DDR. A DMA that accesses cached memory will need a separate memory-side
connection and an explicit coherency design.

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

It checks simultaneous masters and directions, byte strobes, stalled slaves,
response ownership, address and slave errors, cancellation before and after
acceptance, and reset recovery, with assertions enabled.

# AXI bus

`axi_network.sv` has two native master ports by default: CPU at port 0 and
[DMA](../dma/) at port 1. Each slave has independent round-robin read and write
arbitration. Masters targeting different slaves proceed concurrently, even
when another slave holds a response.

A request is accepted on `start_i[m] && cts_o[m]`. Responses remain ordered
per master. Unissued reads can be cancelled; accepted reads drain without
interfering with other masters.

`PIPELINED_READ_MASTERS` and `PIPELINED_READ_SLAVES` enable read pipelining per
endpoint, with `READ_DEPTH=4` by default. ZenithSoC enables the DMA master and
NCMEM slave. A pipelined slave must accept successive requests and return
exactly one response per request, in order. Other peripherals stay serialized.
NCMEM sustains one read per clock; DMA reads ahead within its current DDR
packet and retains responses under writer backpressure.

The source list is [`_bus.f`](_bus.f). Protocol details are in
[`interconnect.rst`](../../docs/architecture/interconnect.rst). Run:

```sh
make -C tb/bus test MASTERS=1
make -C tb/bus test MASTERS=2
make -C tb/bus test MASTERS=3
make -C tb/bus pipeline
```

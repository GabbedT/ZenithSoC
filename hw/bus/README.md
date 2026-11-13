# AXI bus

`axi_network.sv` provides two native master ports by default (`AXI_MASTER_NUMBER=2`), with independent round-robin arbitration for reads and writes. `ZenithSoC.sv` connects the CPU to port 0 and reserves port 1 for a DMA, currently tied idle.

A request is accepted on `start_i[m] && cts_o[m]`. Each master has its own buffered payload, completion, read data and error signals. Arbitration holds ownership until the response completes; CPU read cancellation cannot cancel DMA traffic.

`axi_master.sv` buffers master requests, `axi_arbiter.sv` selects owners, `axi_router.sv` routes requests and responses, and `axi_slave.sv` adapts peripherals. The source list is [`_bus.f`](_bus.f).

See [`docs/architecture/interconnect.rst`](../../docs/architecture/interconnect.rst) for the protocol, cancellation rules, DMA hookup and memory/coherency limits. Run `make -C tb/bus test` from the repository root for the bus regression.

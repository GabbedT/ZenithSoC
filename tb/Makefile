# Focused RTL simulations, independent of the RV32 toolchain and Spike
VERILATOR ?= verilator
JOBS ?= 4
OUT := ../build/gpu_rtl
RTL := ../hw
DDR_INTERFACE := $(RTL)/utils/intf/dev2ddr_interface.sv

VFLAGS := --binary --timing --assert -j $(JOBS) -Wno-fatal

.PHONY: gpu geometry arbiter
gpu: geometry arbiter

geometry:
	@mkdir -p $(OUT)/geometry
	$(VERILATOR) $(VFLAGS) --top-module gpu_geometry_ddr_tb --Mdir $(OUT)/geometry \
		$(DDR_INTERFACE) $(RTL)/gpu/gpu_geometry_ddr.sv gpu_geometry_ddr_tb.sv
	$(OUT)/geometry/Vgpu_geometry_ddr_tb

arbiter:
	@mkdir -p $(OUT)/arbiter
	$(VERILATOR) $(VFLAGS) --top-module ddr_arbiter_tb --Mdir $(OUT)/arbiter \
		$(DDR_INTERFACE) $(RTL)/common/synchronous_buffer.sv $(RTL)/memory/ddr/ddr_arbiter.sv ddr_arbiter_tb.sv
	$(OUT)/arbiter/Vddr_arbiter_tb

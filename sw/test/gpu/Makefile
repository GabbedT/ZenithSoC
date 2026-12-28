# Reuse the SoC test runtime, linker, ELF loader and Verilator runner

CASE ?= functional
TRACE ?= 0
MAX_CYCLES ?= 50000000
VGA ?= 0
VGA_DUMP ?= out/gpu-demo.png

.DEFAULT_GOAL := build
.PHONY: build run regress pipeline demo

build:
	$(MAKE) -C .. TEST=gpu build CASE=$(CASE)

run:
	$(MAKE) -C .. TEST=gpu run CASE=$(CASE) TRACE=$(TRACE) MAX_CYCLES=$(MAX_CYCLES)

regress:
	$(MAKE) -C .. TEST=gpu regress TRACE=$(TRACE) MAX_CYCLES=$(MAX_CYCLES)

pipeline:
	$(MAKE) run CASE=pipeline

demo:
	$(MAKE) -C .. TEST=gpu run CASE=demo TRACE=$(TRACE) MAX_CYCLES=$(MAX_CYCLES) \
		VGA=$(VGA) VGA_DUMP=$(VGA_DUMP)

# Use a fresh directory so rerunning the check preserves previous captures
.PHONY: check-video
check-video:
	@set -e; \
	mkdir -p ../out/gpu/demo; \
	frames=$$(mktemp -d "$(abspath ../out/gpu/demo)/frames.XXXXXX"); \
	$(MAKE) demo VGA_FRAMES="$$frames" VGA_DUMP=; \
	python3 check_frames.py "$$frames"

# One simulator per mode, each with its own UART output and log
.PHONY: benchmark
benchmark:
	$(MAKE) -C ../../../tb/verilator build
	@set -e; for mode in cpu dma gpu both; do \
		$(MAKE) build CASE=mesh_$$mode; \
	done
	python3 benchmark.py $(MAX_CYCLES)

VIDEO_JOBS ?= 4
.PHONY: mesh-video
mesh-video:
	$(MAKE) -C ../../../tb/verilator build
	python3 mesh_video.py --jobs $(VIDEO_JOBS)

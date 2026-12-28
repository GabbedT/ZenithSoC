DRIVERS := GPU DMA Serial_IO VGA
CASES := functional benchmark
CASE ?= functional
MESH_CASES := mesh_video mesh_cpu mesh_dma mesh_gpu mesh_both

ifeq ($(filter $(CASE),$(CASES) pipeline demo $(MESH_CASES)),)
$(error Unknown GPU case '$(CASE)'. Choose functional, benchmark, pipeline, demo, mesh_video, mesh_cpu, mesh_dma, mesh_gpu or mesh_both)
endif

ifeq ($(CASE),functional)
STARTUP_DEFINES := -DINTERRUPT_VECTORED
endif

ifneq ($(filter $(CASE),$(MESH_CASES)),)
CASE_CPPFLAGS += -DGPU_TEST_MESH
endif

CASE_CPPFLAGS += -DGPU_TEST_$(CASE)

GPU_TEST_SOURCES := $(wildcard $(TEST_DIR)/*.cpp)
GPU_TEST_OBJECTS := $(patsubst $(TEST_DIR)/%.cpp,$(BUILD)/test_%.o,$(GPU_TEST_SOURCES))

$(GPU_TEST_OBJECTS): $(TEST_DIR)/test_support.h
$(BUILD)/driver_GPU.o $(GPU_TEST_OBJECTS): $(ROOT)/sw/lib/driver/GPU.h
$(BUILD)/driver_VGA.o $(BUILD)/test_demo.o: $(ROOT)/sw/lib/driver/VGA.h
STREAM_OBJECTS := $(BUILD)/test_frame_stream.o $(BUILD)/test_benchmark.o $(BUILD)/test_demo.o
$(BUILD)/driver_DMA.o $(STREAM_OBJECTS) $(BUILD)/test_mesh.o $(BUILD)/test_functional.o: $(ROOT)/sw/lib/driver/DMA.h
$(BUILD)/test_functional.o: $(COMMON)/interrupt.h
$(STREAM_OBJECTS): $(TEST_DIR)/frame_stream.h

ifeq ($(CASE),mesh_video)
$(BUILD)/test_mesh.o: CPPFLAGS += -I$(abspath $(BUILD))
$(BUILD)/test_mesh.o: $(BUILD)/poses.h
endif

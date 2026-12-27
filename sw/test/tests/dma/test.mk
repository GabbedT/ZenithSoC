DRIVERS := DMA DMAFrameBuffer

$(BUILD)/test_main.o $(BUILD)/driver_DMA.o: $(ROOT)/sw/lib/driver/DMA.h
$(BUILD)/test_main.o $(BUILD)/driver_DMAFrameBuffer.o: $(ROOT)/sw/lib/driver/DMAFrameBuffer.h

TRACE ?= 0
MAX_CYCLES ?= 2000000

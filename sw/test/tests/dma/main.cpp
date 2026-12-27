#include <stdint.h>
#include "driver/DMA.h"
#include "driver/DMAFrameBuffer.h"

namespace {

    bool copy(DMA& dma, uint32_t source, uint32_t target, uint32_t size, uint32_t count) {
        DMA::error_e error;

        dma.copy(source, target, static_cast<DMA::size_e>(size), count, &error, 10000);

        return error == DMA::NO_ERROR;
    }

}

extern "C" int main() {
    DMA dma;
    DMA::error_e error;
    volatile uint32_t* const source = reinterpret_cast<volatile uint32_t*>(NC_MEMORY_BASE);
    volatile uint32_t* const target = reinterpret_cast<volatile uint32_t*>(NC_MEMORY_BASE + 0x100);
    volatile uint32_t* const other = reinterpret_cast<volatile uint32_t*>(NC_MEMORY_BASE + 0x200);

    dma.wait(&error);
    if ((error != DMA::NOT_STARTED) || dma.isBusy() || dma.isDone() || dma.hasError()) {
        return 9;
    }

    dma.copy(NC_MEMORY_BASE, 0x81000000, static_cast<DMA::size_e>(3), 1, &error);
    if (error != DMA::INVALID_SIZE) {
        return 10;
    }

    dma.copy(NC_MEMORY_BASE + 1, 0x81000000, DMA::HALF_WORD, 1, &error);
    if (error != DMA::ADDRESS_MISALIGNED) {
        return 11;
    }

    dma.copy(NC_MEMORY_BASE, 0x81000002, DMA::WORD, 1, &error);
    if (error != DMA::ADDRESS_MISALIGNED) {
        return 12;
    }

    for (uint32_t i = 0; i < 16; ++i) {
        source[i] = 0x76543210 ^ (i * 0x01010101);
    }

    for (uint32_t size = 0; size < 3; ++size) {
        uint32_t count = 64 >> size;

        /* NCMEM -> DDR -> DDR -> NCMEM, followed by an IO -> IO copy. */
        if (!copy(dma, NC_MEMORY_BASE, 0x81000000, size, count)) {
            return 1;
        }

        if (!copy(dma, 0x81000000, 0x81000100, size, count)) {
            return 2;
        }

        if (!copy(dma, 0x81000100, NC_MEMORY_BASE + 0x100, size, count)) {
            return 3;
        }

        if (!copy(dma, NC_MEMORY_BASE + 0x100, NC_MEMORY_BASE + 0x200, size, count)) {
            return 4;
        }

        for (uint32_t i = 0; i < 16; ++i) {
            if (target[i] != source[i]) {
                return 5;
            }
            if (other[i] != source[i]) {
                return 6;
            }
        }

        /* Observe a DMA destination through the CPU's data cache. */
        volatile uint32_t* const ddr = reinterpret_cast<volatile uint32_t*>(0x81000100);

        for (uint32_t i = 0; i < 16; ++i) {
            if (ddr[i] != source[i]) {
                return 7;
            }
        }
    }

    if (!copy(dma, NC_MEMORY_BASE, 0x81000000, 2, 0)) {
        return 8;
    }

    dma.start(NC_MEMORY_BASE, 0x81000200, DMA::BYTE, 64, &error);
    if (error != DMA::NO_ERROR) {
        return 13;
    }
    
    dma.start(NC_MEMORY_BASE, 0x81000300, DMA::WORD, 1, &error);
    if (error != DMA::BUSY) {
        return 14;
    }

    dma.wait(&error, 0);
    if (error != DMA::TIMEOUT) {
        return 15;
    }

    dma.wait(&error, 10000);
    if ((error != DMA::NO_ERROR) || dma.isBusy() || !dma.isDone() || dma.hasError()) {
        return 16;
    }


    volatile uint32_t* const ddr = reinterpret_cast<volatile uint32_t*>(0x81000200);

    for (uint32_t i = 0; i < 16; ++i) {
        if (ddr[i] != source[i]) {
            return 17;
        }
    }

    /* Exercise cache handoff with dirty source and destination lines. */
    for (uint32_t i = 0; i < 16; ++i) {
        ddr[i] = source[i] ^ 0xFFFFFFFF;
    }

    if (!copy(dma, 0x81000200, NC_MEMORY_BASE + 0x100, 2, 16)) {
        return 20;
    }

    for (uint32_t i = 0; i < 16; ++i) {
        if (target[i] != (source[i] ^ 0xFFFFFFFF)) {
            return 21;
        }
        ddr[i] = 0;
    }
    if (!copy(dma, NC_MEMORY_BASE, 0x81000200, 2, 16)) {
        return 22;
    }
    for (uint32_t i = 0; i < 16; ++i) {
        if (ddr[i] != source[i]) {
            return 23;
        }
    }

    dma.copy(0x00020000, 0x81000000, DMA::WORD, 1, &error);
    if ((error != DMA::TRANSFER_ERROR) || !dma.isDone() || !dma.hasError()) {
        return 18;
    }

    if (!copy(dma, NC_MEMORY_BASE, 0x81000000, 2, 1) || dma.hasError()) {
        return 19;
    }

    volatile uint16_t* const streamed = reinterpret_cast<volatile uint16_t*>(0x81001000);
    for (uint32_t i = 0; i < 1543; ++i) {
        streamed[i] = 0xFFFF;
    }
    DMAFrameBuffer output((uint16_t*) streamed);
    for (uint32_t i = 0; i < 1543; ++i) {
        output.write(uint16_t(i * 17));
    }
    if (output.finish() != DMA::NO_ERROR || output.transfers != 5) {
        return 24;
    }
    for (uint32_t i = 0; i < 1543; ++i) {
        if (streamed[i] != uint16_t(i * 17)) {
            return 25;
        }
    }

    DMAFrameBuffer bulk((uint16_t*) 0x81002000);
    uint32_t index = 0;
    for (uint32_t chunk = 0; chunk < 3; ++chunk) {
        volatile uint32_t* buffer = bulk.getBuffer();
        const uint32_t count = chunk == 2 ? 137 : DMAFrameBuffer::BUFFER_WORDS;
        for (uint32_t word = 0; word < count; ++word) {
            buffer[word] = (index + word) * 0x010305u;
        }
        if (bulk.commit(count) != DMA::NO_ERROR) {
            return 26;
        }
        index += count;
    }
    if (bulk.finish() != DMA::NO_ERROR || bulk.transfers != 3) {
        return 27;
    }
    volatile uint32_t* const copied = (volatile uint32_t*) 0x81002000;
    for (uint32_t word = 0; word < index; ++word) {
        if (copied[word] != word * 0x010305u) {
            return 28;
        }
    }

    return 0;
}

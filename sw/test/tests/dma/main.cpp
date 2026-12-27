/* Verify DMA transfers through CPU MMIO, NCMEM and cached DDR */

#include <stdint.h>
#include "driver/DMA.h"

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

    /*************************************************************************/
    /* Driver validation                                                     */
    /*************************************************************************/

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

    /*************************************************************************/
    /* Transfer directions and cache ownership                                */
    /*************************************************************************/

    for (uint32_t size = 0; size < 3; ++size) {
        const uint32_t count = 64 >> size;

        /* Vary each pass so stale data cannot satisfy the next size */
        for (uint32_t i = 0; i < 16; ++i) {
            source[i] = 0x76543210 ^ (i * 0x01010101) ^ (size * 0x11111111);
        }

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

    /* Keep DMA active across CPU cache misses before the second start */
    constexpr uint32_t BUSY_WORDS = 256;
    for (uint32_t i = 0; i < BUSY_WORDS; ++i) {
        source[i] = 0x12345678 ^ i;
    }
    dma.start(NC_MEMORY_BASE, 0x81000800, DMA::BYTE, BUSY_WORDS * 4, &error);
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

    auto busyTarget = reinterpret_cast<volatile uint32_t*>(0x81000800);
    for (uint32_t i = 0; i < BUSY_WORDS; ++i) {
        if (busyTarget[i] != source[i]) {
            return 17;
        }
    }

    auto ddr = reinterpret_cast<volatile uint32_t*>(0x81000200);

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

    /*************************************************************************/
    /* Fault handling and guarded transfers                                  */
    /*************************************************************************/

    dma.copy(0x00020000, 0x81000000, DMA::WORD, 1, &error);
    if ((error != DMA::TRANSFER_ERROR) || !dma.isDone() || !dma.hasError()) {
        return 18;
    }

    if (!copy(dma, NC_MEMORY_BASE, 0x81000000, 2, 1) || dma.hasError()) {
        return 19;
    }

    /* A failing write must retire before the next start */
    dma.copy(NC_MEMORY_BASE, 0x00020000, DMA::WORD, 1, &error, 10000);
    if (error != DMA::TRANSFER_ERROR || dma.isBusy() || !dma.isDone() || !dma.hasError()) {
        return 24;
    }

    /* Cross the DDR aperture after two valid elements */
    target[0] = 0;
    target[1] = 0;
    target[2] = 0xdeadbeef;
    if (!copy(dma, NC_MEMORY_BASE, 0x87fffff8, DMA::WORD, 2)) {
        return 25;
    }
    dma.copy(0x87fffff8, NC_MEMORY_BASE + 0x100, DMA::WORD, 3, &error, 10000);
    if (error != DMA::TRANSFER_ERROR || target[0] != source[0] || target[1] != source[1]) {
        return 26;
    }
    if (target[2] != 0xdeadbeef) {
        return 27;
    }

    /* Dirty both ends, then check every byte around misaligned packet boundaries */
    auto input = reinterpret_cast<volatile uint8_t*>(0x81000400);
    auto output = reinterpret_cast<volatile uint8_t*>(0x81000500);

    for (uint32_t size = 0; size < 3; ++size) {
        const uint32_t width = 1 << size;
        const uint32_t count = 64 / width + 1;
        const uint32_t start = 16 - width;

        for (uint32_t i = 0; i < 128; ++i) {
            input[i] = i + size;
            output[i] = 0xa5;
        }

        if (!copy(dma, 0x81000400 + start, 0x81000500 + width, size, count)) {
            return 28;
        }
        for (uint32_t i = 0; i < 128; ++i) {
            const bool copied = i >= width && i < width + count * width;
            const uint32_t expected = copied ? i - width + start + size : 0xa5;
            if (output[i] != expected || input[i] != i + size) {
                return 29;
            }
        }
    }

    /*************************************************************************/
    /* Streaming transfers                                                   */
    /*************************************************************************/

    /* Alternate two 1 KiB NCMEM buffers while the previous DMA is in flight */
    constexpr uint32_t BUFFER_WORDS = 256;
    constexpr uint32_t WORDS = 3 * BUFFER_WORDS + 3;
    constexpr uint32_t DESTINATION = 0x81001000;

    auto streamed = reinterpret_cast<volatile uint16_t*>(DESTINATION);
    streamed[2 * WORDS + 1] = 0xffff;

    asm volatile ("fence rw, rw" ::: "memory");

    DMA stream(false);
    for (uint32_t index = 0; index < WORDS; index += BUFFER_WORDS) {
        const uint32_t address = NC_MEMORY_BASE + (index / BUFFER_WORDS % 2) * 1024;
        auto buffer = reinterpret_cast<volatile uint32_t*>(address);
        const uint32_t remaining = WORDS - index;
        const uint32_t count = remaining < BUFFER_WORDS ? remaining : BUFFER_WORDS;

        for (uint32_t i = 0; i < count; ++i) {
            const uint32_t pixel = (index + i) * 2;
            buffer[i] = pixel | ((pixel + 1) << 16);
        }

        if (index != 0) {
            stream.wait(&error, 10000);
            if (error != DMA::NO_ERROR) {
                return 30;
            }
        }
        stream.start(address, DESTINATION + index * 4, DMA::WORD, count, &error);
        if (error != DMA::NO_ERROR) {
            return 31;
        }
    }

    stream.wait(&error, 10000);
    if (error != DMA::NO_ERROR) {
        return 32;
    }

    /* The odd final halfword must preserve its neighbor */
    source[0] = 2 * WORDS;

    if (!copy(dma, NC_MEMORY_BASE, DESTINATION + WORDS * 4, DMA::HALF_WORD, 1)) {
        return 33;
    }

    for (uint32_t i = 0; i <= 2 * WORDS; ++i) {
        if (streamed[i] != i) {
            return 34;
        }
    }
    
    if (streamed[2 * WORDS + 1] != 0xffff) {
        return 35;
    }

    return 0;
}

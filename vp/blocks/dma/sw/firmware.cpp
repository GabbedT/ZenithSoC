/* Self-check the DMA RTL through MMIO and independent memory windows */

#include "platform.h"
#include "driver/DMA.h"

namespace {

    constexpr uint32_t DDR = 0x80000000;
    /* VP counters follow the eight hardware registers */
    constexpr uint32_t REQUESTS = 0x20;
    constexpr uint32_t REJECTED = 0x24;
    constexpr uint32_t FOUR_PENDING = 0x28;
    constexpr uint32_t GUARD = 0xa5a5a5a5;

    volatile uint32_t& reg(uint32_t offset) {
        return *reinterpret_cast<volatile uint32_t*>(DMA_BASE + offset);
    }

    volatile uint32_t* window(uint32_t base) {
        return &reg(base == DDR ? 0x2000 : 0x1000);
    }

    uint32_t pattern(uint32_t word) {
        return 0x03020100 + word * 0x04040404;
    }

    /* Count aligned DDR blocks touched, including partial ends */
    uint32_t commands(uint32_t base, uint32_t offset, uint32_t count, uint32_t size) {
        if (base != DDR) {
            return count;
        }
        return ((offset & 15) + (count << size) + 15) / 16;
    }

    /*************************************************************************/
    /*                              DATA PATHS                               */
    /*************************************************************************/

    bool transfer(DMA& dma, uint32_t from, uint32_t to, uint32_t size, uint32_t start, uint32_t lane) {
        auto source = window(from);
        auto target = window(to) + 32;
        const uint32_t width = 1 << size;
        const uint32_t count = 32 / width + 1;

        for (uint32_t i = 0; i < 16; ++i) {
            source[i] = pattern(i);
            target[i] = GUARD;
        }

        const uint32_t before = reg(REQUESTS);
        DMA::error_e error;
        dma.copy(from + start, to + 128 + lane, DMA::size_e(size), count, &error, 1000);
        const uint32_t expected = commands(from, start, count, size) + commands(to, lane, count, size);
        if (error != DMA::NO_ERROR || reg(REQUESTS) - before != expected) {
            return false;
        }

        auto bytes = reinterpret_cast<volatile uint8_t*>(target);
        for (uint32_t i = 0; i < 64; ++i) {
            const bool copied = i >= lane && i < lane + count * width;
            if (bytes[i] != (copied ? start + i - lane : 0xa5)) {
                return false;
            }
        }
        return true;
    }

    /* Bypass driver validation to check hardware rejection before bus access */
    bool noTraffic(DMA& dma, uint32_t from, uint32_t to, uint32_t size, uint32_t count) {
        const uint32_t before = reg(REQUESTS);
        *dma.sourceAddress = from;
        *dma.targetAddress = to;
        *dma.transferSize = size;
        *dma.transferCount = count;
        *dma.control = 1;

        DMA::error_e error;
        dma.wait(&error, 100);
        const auto expected = count == 0 ? DMA::NO_ERROR : DMA::TRANSFER_ERROR;
        return error == expected && reg(REQUESTS) == before;
    }

    /* The third word crosses the modeled memory limit on one bus */
    bool fault(DMA& dma, uint32_t from, uint32_t to, bool readFault) {
        const uint32_t start = readFault ? 248 : 0;
        const uint32_t dest = readFault ? 0 : 248;
        auto source = window(from);
        auto target = window(to);
        for (uint32_t i = 0; i < 64; ++i) {
            source[i] = pattern(i);
            target[i] = GUARD;
        }

        DMA::error_e error;
        dma.copy(from + start, to + dest, DMA::WORD, 8, &error, 1000);
        if (error != DMA::TRANSFER_ERROR || reg(DMA::STATUS_REGISTER) != 6) {
            return false;
        }

        for (uint32_t i = 0; i < 64; ++i) {
            const uint32_t index = i - dest / 4;
            if (target[i] != (index < 2 ? pattern(start / 4 + index) : GUARD)) {
                return false;
            }
        }

        dma.copy(from, to, DMA::WORD, 1, &error, 100);
        return error == DMA::NO_ERROR && target[0] == pattern(0) && reg(DMA::STATUS_REGISTER) == 2;
    }
}

extern "C" int main() {
    DMA dma(false);
    vp_println("DMA registers and invalid commands");
    *dma.sourceAddress = 0x12345678;
    reinterpret_cast<volatile uint8_t*>(dma.sourceAddress)[2] = 0xab;
    reg(DMA::STATUS_REGISTER) = 1;
    const uint32_t reserved = reg(0x18);
    (void)reserved;
    if (*dma.sourceAddress != 0x12ab5678 || reg(REJECTED) != 2 || reg(DMA::STATUS_REGISTER) != 0) {
        TEST_FAIL();
    }

    if (!noTraffic(dma, DDR, NC_MEMORY_BASE, 3, 1) ||
        !noTraffic(dma, DDR + 1, NC_MEMORY_BASE, DMA::HALF_WORD, 1) ||
        !noTraffic(dma, DDR, NC_MEMORY_BASE + 2, DMA::WORD, 1) ||
        !noTraffic(dma, DMA_BASE, DDR, DMA::WORD, 1) ||
        !noTraffic(dma, DDR, DMA_BASE + 28, DMA::WORD, 1) ||
        !noTraffic(dma, 0x88000000, DDR, DMA::WORD, 1) ||
        !noTraffic(dma, DDR, NC_MEMORY_BASE, DMA::WORD, 0)) {
        TEST_FAIL();
    }

    vp_println("DMA lane, guard and request count sweep");
    for (uint32_t direction = 0; direction < 4; ++direction) {
        const uint32_t from = direction & 1 ? DDR : NC_MEMORY_BASE;
        const uint32_t to = direction & 2 ? DDR : NC_MEMORY_BASE;
        for (uint32_t size = 0; size < 3; ++size) {
            for (uint32_t start = 0; start < 16; start += 1 << size) {
                for (uint32_t lane = 0; lane < 16; lane += 1 << size) {
                    if (!transfer(dma, from, to, size, start, lane)) {
                        vp_println("Failed direction, size, source lane, target lane");
                        vp_println_hex(direction);
                        vp_println_hex(size);
                        vp_println_hex(start);
                        vp_println_hex(lane);
                        TEST_FAIL();
                    }
                }
            }
        }
    }

    if (!reg(FOUR_PENDING)) {
        vp_println("AXI read pipeline never filled");
        TEST_FAIL();
    }

    vp_println("DMA busy register protection");
    DMA::error_e error;
    dma.start(NC_MEMORY_BASE, DDR, DMA::BYTE, 128, &error);
    *dma.transferCount = 1;
    if (error != DMA::NO_ERROR || !dma.isBusy() || *dma.transferCount != 128 || reg(REJECTED) != 3) {
        TEST_FAIL();
    }
    dma.wait(&error, 1000);
    if (error != DMA::NO_ERROR) {
        TEST_FAIL();
    }

    vp_println("DMA read/write faults, prefix and recovery");
    if (!fault(dma, NC_MEMORY_BASE, DDR, true) || !fault(dma, DDR, NC_MEMORY_BASE, true) ||
        !fault(dma, NC_MEMORY_BASE, DDR, false) || !fault(dma, DDR, NC_MEMORY_BASE, false)) {
        TEST_FAIL();
    }
    TEST_PASS();
}

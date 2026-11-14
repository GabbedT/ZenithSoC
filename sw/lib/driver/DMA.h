#ifndef DMA_H
#define DMA_H

#include <stdint.h>

#include "../mmio.h"

class DMA {

public:

    enum size_e { BYTE, HALF_WORD, WORD };

    enum error_e { NO_ERROR,
                   BUSY,
                   INVALID_SIZE,
                   ADDRESS_MISALIGNED,
                   NOT_STARTED,
                   TRANSFER_ERROR,
                   TIMEOUT };

    /* Register byte offsets */
    static constexpr uint32_t SOURCE_REGISTER  = 0x00;
    static constexpr uint32_t TARGET_REGISTER  = 0x04;
    static constexpr uint32_t SIZE_REGISTER    = 0x08;
    static constexpr uint32_t COUNT_REGISTER   = 0x0C;
    static constexpr uint32_t CONTROL_REGISTER = 0x10;
    static constexpr uint32_t STATUS_REGISTER  = 0x14;

    struct statusRegister_s {
        unsigned int busy : 1;
        unsigned int done : 1;
        unsigned int error : 1;

        unsigned int padding : 29;
    };


/*****************************************************************/
/*                         MEMORY MAP                            */
/*****************************************************************/

    uint32_t* const baseAddress;

    volatile uint32_t* const sourceAddress;
    volatile uint32_t* const targetAddress;
    volatile uint32_t* const transferSize;
    volatile uint32_t* const transferCount;
    volatile uint32_t* const control;
    volatile const statusRegister_s* const status;

    const bool cacheMaintenance;


/*****************************************************************/
/*                           TRANSFER                            */
/*****************************************************************/

    /* Disable fences only after explicit cache-line handoff. */
    DMA(bool maintainCache = true);

    /* Count is in elements. Buffers belong to DMA until completion. */
    DMA& start(uint32_t source, uint32_t target, size_e size, uint32_t count,
               error_e* error = nullptr);

    /* Timeout counts status polls and does not abort the transfer. */
    DMA& wait(error_e* error = nullptr, uint32_t timeout = 1000000);

    DMA& copy(uint32_t source, uint32_t target, size_e size, uint32_t count,
              error_e* error = nullptr, uint32_t timeout = 1000000);


/*****************************************************************/
/*                            STATUS                             */
/*****************************************************************/

    inline bool isBusy() const {
        return status->busy;
    };

    inline bool isDone() const {
        return status->done;
    };

    inline bool hasError() const {
        return status->error;
    };

};

#endif

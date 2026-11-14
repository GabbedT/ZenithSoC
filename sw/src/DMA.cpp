#ifndef DMA_CPP
#define DMA_CPP

#include "../lib/driver/DMA.h"
#include "../lib/mmio.h"


/*****************************************************************/
/*                          CONSTRUCTOR                          */
/*****************************************************************/

DMA::DMA(bool maintainCache) :
    baseAddress   ( (uint32_t*) DMA_BASE                                              ),
    sourceAddress ( (volatile uint32_t*) (DMA_BASE + SOURCE_REGISTER)                  ),
    targetAddress ( (volatile uint32_t*) (DMA_BASE + TARGET_REGISTER)                  ),
    transferSize  ( (volatile uint32_t*) (DMA_BASE + SIZE_REGISTER)                    ),
    transferCount ( (volatile uint32_t*) (DMA_BASE + COUNT_REGISTER)                   ),
    control       ( (volatile uint32_t*) (DMA_BASE + CONTROL_REGISTER)                 ),
    status        ( (volatile const statusRegister_s*) (DMA_BASE + STATUS_REGISTER)    ),
    cacheMaintenance ( maintainCache )
{
};


/*****************************************************************/
/*                           TRANSFER                            */
/*****************************************************************/

DMA& DMA::start(uint32_t source, uint32_t target, size_e size, uint32_t count, error_e* error) {
    error_e result = NO_ERROR;

    if (isBusy()) {
        result = BUSY;
    } else if ((size != BYTE) && (size != HALF_WORD) && (size != WORD)) {
        result = INVALID_SIZE;
    } else if (((source | target) & ((1U << size) - 1)) != 0) {
        result = ADDRESS_MISALIGNED;
    }

    if (error) {
        *error = result;
    }

    if (result != NO_ERROR) {
        return *this;
    }

    /* Write back and invalidate CPU cache lines before handoff. */
    if (cacheMaintenance) {
        asm volatile ("fence rw, rw" ::: "memory");
    }

    *sourceAddress = source;
    *targetAddress = target;
    *transferSize = size;
    *transferCount = count;
    *control = 1;

    return *this;
};


DMA& DMA::wait(error_e* error, uint32_t timeout) {
    for (uint32_t poll = 0; poll < timeout; ++poll) {
        if (!isBusy()) {
            error_e result = NOT_STARTED;

            if (isDone()) {
                result = hasError() ? TRANSFER_ERROR : NO_ERROR;

                /* Invalidate stale CPU copies before returning ownership. */
                if (cacheMaintenance) {
                    asm volatile ("fence rw, rw" ::: "memory");
                }
            }

            if (error) {
                *error = result;
            }

            return *this;
        }
    }

    if (error) {
        *error = TIMEOUT;
    }

    return *this;
};


DMA& DMA::copy(uint32_t source, uint32_t target, size_e size, uint32_t count,
               error_e* error, uint32_t timeout) {
    error_e result;

    start(source, target, size, count, &result);

    if (result == NO_ERROR) {
        wait(&result, timeout);
    }

    if (error) {
        *error = result;
    }

    return *this;
};

#endif

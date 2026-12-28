/* Map peripheral base addresses using the device spacing in soc_parameters */

#define MMIO_START 0x00004000

#define DEVICE_INTERLEAVE (1 << 13)

/* UART base address */
#define UART_BASE (MMIO_START)

/* Timer base address */
#define TIMER_BASE (UART_BASE + DEVICE_INTERLEAVE)

/* GPIO base address */
#define GPIO_BASE (TIMER_BASE + DEVICE_INTERLEAVE)

/* SPI base address */
#define SPI_BASE (GPIO_BASE + DEVICE_INTERLEAVE)

/* Ethernet base address */
#define ETHERNET_BASE (SPI_BASE + DEVICE_INTERLEAVE)

/* PRNG base address */
#define PRNG_BASE (ETHERNET_BASE + DEVICE_INTERLEAVE)

/* Audio Processing Unit base address */
#define APU_BASE (PRNG_BASE + DEVICE_INTERLEAVE)

/* Non cachable memory base address */
#define NC_MEMORY_BASE (APU_BASE + DEVICE_INTERLEAVE + (1 << 10))

/* SD Controller base address */
#define SD_BASE (NC_MEMORY_BASE + DEVICE_INTERLEAVE)

/* Trace Unit base address */
#define TRACE_UNIT_BASE (SD_BASE + DEVICE_INTERLEAVE)

/* VGA base address */
#define VGA_BASE (TRACE_UNIT_BASE + DEVICE_INTERLEAVE)

/* DMA base address */
#define DMA_BASE (VGA_BASE + DEVICE_INTERLEAVE)

/* GPU base address */
#define GPU_BASE (DMA_BASE + DEVICE_INTERLEAVE)

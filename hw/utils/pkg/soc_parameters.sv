`ifndef SOC_PARAMETERS_SV
    `define SOC_PARAMETERS_SV

package soc_parameters;
    
//====================================================================================
//      CPU PARAMETERS
//====================================================================================

    /* Predictor table size */ 
    localparam PREDICTOR_SIZE = 1024;

    /* Branch target buffer cache size */
    localparam BTB_SIZE = 1024;

    /* Store buffer entries number */
    localparam STORE_BUFFER_SIZE = 2;

    /* Maximum number of instruction held by the buffer */
    localparam INSTRUCTION_BUFFER_SIZE = 8;

    /* Reorder Buffer entries */
    localparam ROB_DEPTH = 16;

//====================================================================================
//      CACHE PARAMETERS
//====================================================================================

    /* Data cache parameters */
    localparam DCACHE_SIZE = 2**13;
    localparam DBLOCK_SIZE_BYTE = 32;

    /* Instruction cache parameters */
    localparam ICACHE_SIZE = 2**14;
    localparam IBLOCK_SIZE_BYTE = 16;


//====================================================================================
//      UART DEVICE PARAMETERS
//====================================================================================

    /* Size in bytes */
    localparam UART_RX_BUFFER_SIZE = 2**11;
    localparam UART_TX_BUFFER_SIZE = 2**11;

    /* Number of UARTs */
    localparam UART_DEVICE_NUMBER = 1;

    /* Memory mapped registers */
    localparam UART_DEVICE_SPACE = 4;

    /* UART MMIO address */
    localparam UART_BASE_ADDRESS = `IO_START;
    localparam UART_END_ADDRESS = UART_BASE_ADDRESS + ((UART_DEVICE_SPACE - 1) * 4 * UART_DEVICE_NUMBER);


//====================================================================================
//      TIMER DEVICE PARAMETERS
//====================================================================================

    /* Number of UARTs */
    localparam TIMER_DEVICE_NUMBER = 1;

    /* Memory mapped registers */
    localparam TIMER_DEVICE_SPACE = 8;

    /* Timer MMIO address */
    localparam TIMER_BASE_ADDRESS = UART_BASE_ADDRESS + 2**13;
    localparam TIMER_END_ADDRESS = TIMER_BASE_ADDRESS + ((TIMER_DEVICE_SPACE - 1) * 4 * TIMER_DEVICE_NUMBER);


//====================================================================================
//      GPIO DEVICE PARAMETERS
//====================================================================================

    /* Number of UARTs */
    localparam GPIO_DEVICE_NUMBER = 1;

    /* Memory mapped registers */
    localparam GPIO_DEVICE_SPACE = 6;

    /* GPIO MMIO address */
    localparam GPIO_BASE_ADDRESS = TIMER_BASE_ADDRESS + 2**13;
    localparam GPIO_END_ADDRESS = GPIO_BASE_ADDRESS + ((GPIO_DEVICE_SPACE - 1) * 4 * GPIO_DEVICE_NUMBER);


//====================================================================================
//      SPI DEVICE PARAMETERS
//====================================================================================

    /* Size in bytes */
    localparam SPI_RX_BUFFER_SIZE = 2**9;
    localparam SPI_TX_BUFFER_SIZE = 2**9;

    /* Number of SPIs */
    localparam SPI_DEVICE_NUMBER = 1;

    /* Number of possible slaves (each device might have different slaves) (max 32) */
    localparam SPI_SLAVES = 1;

    /* Memory mapped registers */
    localparam SPI_DEVICE_SPACE = 5;

    /* SPI MMIO address */
    localparam SPI_BASE_ADDRESS = GPIO_BASE_ADDRESS + 2**13;
    localparam SPI_END_ADDRESS = SPI_BASE_ADDRESS + ((SPI_DEVICE_SPACE - 1) * 4 * SPI_DEVICE_NUMBER);


//====================================================================================
//      ETHERNET DEVICE PARAMETERS
//====================================================================================

    /* Physical chip address in the board */
    localparam ETH_PHY_ADDRESS = 5'b00001;

    /* SoC MAC address */
    localparam ETH_MAC_ADDRESS = 48'hDE_AD_BE_EF_00_00;

    /* Size in bytes */
    localparam ETH_RX_BUFFER_SIZE = 2**12;
    localparam ETH_TX_BUFFER_SIZE = 2**12;

    /* Number of Ethernet MAC (max 1) */
    localparam ETH_DEVICE_NUMBER = 1;

    /* Number of packets */
    localparam ETH_RX_PACKETS = 16;
    localparam ETH_TX_PACKETS = 16;

    /* Memory mapped registers */
    localparam ETH_DEVICE_SPACE = 40;

    /* Ethernet MAC MMIO address */
    localparam ETH_BASE_ADDRESS = SPI_BASE_ADDRESS + 2**13;
    localparam ETH_END_ADDRESS = ETH_BASE_ADDRESS + ((ETH_DEVICE_SPACE - 1) * 4);


//====================================================================================
//      BOOT MEMORY PARAMETERS
//====================================================================================

    /* Boot memory size */
    localparam BOOT_SIZE = 2 ** 14;
    
    /* Number of boot memories (max 1) */
    localparam BOOT_MEMORY_NUMBER = 1;


//====================================================================================
//      PSEUDO RANDOM NUMBER GENERATOR
//====================================================================================

    /* Number of PRNGs */
    localparam PRNG_NUMBER = 1;
    
    /* Memory mapped registers */
    localparam PRNG_DEVICE_SPACE = 4;

    /* PNRG MMIO address */
    localparam PRNG_BASE_ADDRESS = ETH_BASE_ADDRESS + 2**13;
    localparam PRNG_END_ADDRESS = PRNG_BASE_ADDRESS + ((PRNG_DEVICE_SPACE - 1) * 4);


//====================================================================================
//      AUDIO PROCESSING UNIT PARAMETERS
//====================================================================================

    /* Number of PRNGs */
    localparam APU_NUMBER = 1;

    /* Buffer size */
    localparam APU_SAMPLE_BUFFER_SIZE = 2**11;

    /* Memory mapped registers */
    localparam APU_DEVICE_SPACE = 2089;

    /* Ethernet MAC MMIO address */
    localparam APU_BASE_ADDRESS = PRNG_BASE_ADDRESS + 2**13;
    localparam APU_END_ADDRESS = APU_BASE_ADDRESS + ((APU_DEVICE_SPACE - 1) * 4);


//====================================================================================
//      NON CACHABLE MEMORY PARAMETERS
//====================================================================================

    /* Non cachable memory size */
    localparam NC_MEMORY_SIZE = 2 ** 11;
    
    /* Number of boot memories (max 1) */
    localparam NC_MEMORY_NUMBER = 1;

    /* Non cachable memory MMIO address */
    localparam NCMEM_BASE_ADDRESS = APU_BASE_ADDRESS + 2**13 + 2**10;
    localparam NCMEM_END_ADDRESS = NCMEM_BASE_ADDRESS + NC_MEMORY_SIZE;


//====================================================================================
//      SD CONTROLLER PARAMETERS
//====================================================================================

    /* Number of SD controllers */
    localparam SD_DEVICE_NUMBER = 1;

    /* Memory mapped registers */
    localparam SD_DEVICE_SPACE = 8;

    /* SD controller MMIO address */
    localparam SD_BASE_ADDRESS = NCMEM_BASE_ADDRESS + 2**13;
    localparam SD_END_ADDRESS = SD_BASE_ADDRESS + ((SD_DEVICE_SPACE - 1) * 4);


//====================================================================================
//      TRACE UNIT PARAMETERS
//====================================================================================

    /* Packet buffer size */
    localparam TRACE_UNIT_BUFFER_SIZE = 2**5;

    /* Number of trace units (max 1) */
    localparam TRACE_UNIT_DEVICE_NUMBER = 1;

    /* Memory mapped registers */
    localparam TRACE_UNIT_DEVICE_SPACE = 4;

    /* Trace unit MMIO address */
    localparam TRACE_UNIT_BASE_ADDRESS = SD_BASE_ADDRESS + 2**13;
    localparam TRACE_UNIT_END_ADDRESS = TRACE_UNIT_BASE_ADDRESS + ((TRACE_UNIT_DEVICE_SPACE - 1) * 4 * TRACE_UNIT_DEVICE_NUMBER);


//====================================================================================
//      PSEUDO RANDOM NUMBER GENERATOR
//====================================================================================

    /* Line buffer size */
    localparam VGA_LINE_BUFFER_SIZE = 2**9;

    /* Pixel size in bits */
    localparam VGA_PIXEL = 12;

    /* Number of VGA units (max 1) */
    localparam VGA_DEVICE_NUMBER = 1;

    /* Memory mapped registers and sprite tables */
    localparam VGA_DEVICE_SPACE = 85;

    /* PNRG MMIO address */
    localparam VGA_BASE_ADDRESS = TRACE_UNIT_BASE_ADDRESS + 2**13;
    localparam VGA_END_ADDRESS = VGA_BASE_ADDRESS + ((VGA_DEVICE_SPACE - 1) * 4);


//====================================================================================
//      DMA PARAMETERS
//====================================================================================

    localparam DMA_DEVICE_NUMBER = 1;
    localparam DMA_DEVICE_SPACE = 8;
    /* Reserve a complete 32-byte aligned register window. */
    localparam DMA_BASE_ADDRESS = VGA_BASE_ADDRESS + 2**13;
    localparam DMA_END_ADDRESS = DMA_BASE_ADDRESS + (DMA_DEVICE_SPACE * 4) - 1;


//====================================================================================
//      PRISMA GPU
//====================================================================================

    /* Two banks of 64 words each, aligned to the complete register window */
    localparam GPU_DEVICE_NUMBER = 1;
    localparam GPU_DEVICE_SPACE = 128;
    localparam GPU_BASE_ADDRESS = DMA_BASE_ADDRESS + 2**13;
    localparam GPU_END_ADDRESS = GPU_BASE_ADDRESS + (GPU_DEVICE_SPACE * 4) - 1;


//====================================================================================
//      MMIO PARAMETERS
//====================================================================================

    /* Memory bytes between one device address and another */
    localparam BYTES_INTERLEAVE = 'd128;

    /* CPU interrupts */
    localparam TRACE_IRQ = 0;
    localparam SD_IRQ = 1;
    localparam APU_IRQ = 2;
    localparam ETHERNET_IRQ = 3;
    localparam SPI_IRQ = 4;
    localparam GPIO_IRQ = 5;
    localparam UART_IRQ = 6;
    localparam TIMER_IRQ = 7;
    localparam BUS_ERROR_IRQ = 8;
    localparam VGA_IRQ = 9;
    localparam GPU_IRQ = 10;

    localparam INTERRUPT_SOURCES = 11;

    /* Devices connected to AXI network */
    localparam NETWORK_DEVICES = UART_DEVICE_NUMBER + 
                                 TIMER_DEVICE_NUMBER + 
                                 GPIO_DEVICE_NUMBER + 
                                 SPI_DEVICE_NUMBER + 
                                 ETH_DEVICE_NUMBER + 
                                 BOOT_MEMORY_NUMBER + 
                                 PRNG_NUMBER +
                                 APU_NUMBER +
                                 NC_MEMORY_NUMBER + 
                                 SD_DEVICE_NUMBER +
                                 TRACE_UNIT_DEVICE_NUMBER +
                                 VGA_DEVICE_NUMBER +
                                 DMA_DEVICE_NUMBER +
                                 GPU_DEVICE_NUMBER;


    /* To add more than 1 device, increase the parameter and add the device address into 
     * the array. For example with 3 UARTs: 
     *
     * UART_BASE_ADDRESS (for UART0), 
     * UART_BASE_ADDRESS + BYTES_INTERLEAVE (for UART1),
     * UART_BASE_ADDRESS + 2 * BYTES_INTERLEAVE (for UART2) */

    localparam int LOW_SLAVE_ADDRESS [NETWORK_DEVICES] = '{
        `BOOT_START, 

        UART_BASE_ADDRESS, 

        TIMER_BASE_ADDRESS,

        GPIO_BASE_ADDRESS,

        SPI_BASE_ADDRESS,

        ETH_BASE_ADDRESS,

        PRNG_BASE_ADDRESS,

        APU_BASE_ADDRESS,

        NCMEM_BASE_ADDRESS,

        SD_BASE_ADDRESS,

        TRACE_UNIT_BASE_ADDRESS,

        VGA_BASE_ADDRESS,

        DMA_BASE_ADDRESS,

        GPU_BASE_ADDRESS
    };

    localparam int HIGH_SLAVE_ADDRESS [NETWORK_DEVICES] = '{
        `BOOT_END, 

        UART_END_ADDRESS, 

        TIMER_END_ADDRESS,

        GPIO_END_ADDRESS,

        SPI_END_ADDRESS,

        ETH_END_ADDRESS,

        PRNG_END_ADDRESS,

        APU_END_ADDRESS,

        NCMEM_END_ADDRESS,

        SD_END_ADDRESS,

        TRACE_UNIT_END_ADDRESS,

        VGA_END_ADDRESS,

        DMA_END_ADDRESS,

        GPU_END_ADDRESS
    };

endpackage : soc_parameters

import soc_parameters::*;

`endif

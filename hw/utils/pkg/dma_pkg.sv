`ifndef DMA_PKG_SV
    `define DMA_PKG_SV

package dma_pkg;

    typedef enum logic [2:0] {
        DMA_SOURCE = 3'd0,
        DMA_TARGET = 3'd1,
        DMA_SIZE = 3'd2,
        DMA_COUNT = 3'd3,
        DMA_CONTROL = 3'd4,
        DMA_STATUS = 3'd5
    } dma_registers_t;

    typedef enum logic [1:0] {
        DMA_BYTE = 2'd0,
        DMA_HALF_WORD = 2'd1,
        DMA_WORD = 2'd2
    } dma_size_t;

    function automatic logic [3:0] dma_strobe(input dma_size_t size);
        case (size)
            DMA_BYTE: dma_strobe = 4'b0001;
            DMA_HALF_WORD: dma_strobe = 4'b0011;
            DMA_WORD: dma_strobe = 4'b1111;
            default: dma_strobe = '0;
        endcase
    endfunction

endpackage : dma_pkg

import dma_pkg::*;

`endif

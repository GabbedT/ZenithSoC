`ifndef DMA_SV
    `define DMA_SV

module dma #(
    parameter logic [31:0] PIPELINE_LOW_ADDRESS = NCMEM_BASE_ADDRESS,
    parameter logic [31:0] PIPELINE_HIGH_ADDRESS = NCMEM_BASE_ADDRESS + NC_MEMORY_SIZE - 1
) (
    input logic clk_i,
    input logic rst_n_i,

    /* CPU register interface, using word addresses like the IO devices. */
    input logic write_i,
    input logic [2:0] write_address_i,
    input logic [31:0] write_data_i,
    input logic [3:0] write_strobe_i,
    output logic write_error_o,
    output logic write_done_o,
    input logic read_i,
    input logic [2:0] read_address_i,
    output logic [31:0] read_data_o,
    output logic read_error_o,
    output logic read_done_o,

    /* One AXI network master endpoint (the network supplies axi_master). */
    output logic axi_write_request_o,
    output logic [31:0] axi_write_address_o,
    output logic [31:0] axi_write_data_o,
    output logic [3:0] axi_write_strobe_o,
    input logic axi_write_ready_i,
    input logic axi_write_done_i,
    input logic axi_write_error_i,
    output logic axi_read_request_o,
    output logic [31:0] axi_read_address_o,
    input logic axi_read_ready_i,
    input logic axi_read_done_i,
    input logic axi_read_error_i,
    input logic [31:0] axi_read_data_i,

    dev2ddr_interface.master ddr_channel
);

//====================================================================================
//      REGISTERS AND TRANSFER CONTROL
//====================================================================================

    logic start, busy, done, error;
    logic aborting, saved_error, fault;
    logic [31:0] source, target, count;
    dma_size_t size;
    logic [31:0] source_address, target_address, remaining;
    logic [32:0] next_source, next_target;
    logic [31:0] increment;
    logic address_wrap, invalid_address, source_ddr, target_ddr;

    dma_registers registers (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .busy_i  ( busy  ),
        .done_i  ( done  ),
        .error_i ( error ),

        .start_o  ( start  ),
        .source_o ( source ),
        .target_o ( target ),
        .size_o   ( size   ),
        .count_o  ( count  ),

        .write_i         ( write_i                           ),
        .write_address_i ( dma_registers_t'(write_address_i) ),
        .write_data_i    ( write_data_i                      ),
        .write_strobe_i  ( write_strobe_i                    ),
        .write_error_o   ( write_error_o                     ),

        .read_i         ( read_i                           ),
        .read_address_i ( dma_registers_t'(read_address_i) ),
        .read_data_o    ( read_data_o                      ),
        .read_error_o   ( read_error_o                     )
    );

    assign write_done_o = write_i;
    assign read_done_o = read_i;
    assign source_ddr = source_address[31];
    assign target_ddr = target_address[31];
    assign increment = 32'd1 << size;
    assign next_source = {1'b0, source_address} + {1'b0, increment};
    assign next_target = {1'b0, target_address} + {1'b0, increment};

    /* DDR is the physical 128 MiB aperture at 0x80000000. IO accesses use
     * normal network decoding and errors. Never allow DMA to program itself. */
    function automatic logic invalid_endpoint(input logic [31:0] address);
        invalid_endpoint = (address[31] & (address[30:27] != '0)) | ((address >= DMA_BASE_ADDRESS) & (address <= DMA_END_ADDRESS));
    endfunction

    assign invalid_address = address_wrap | (size == dma_size_t'(2'd3)) |
        invalid_endpoint(source_address) | invalid_endpoint(target_address) |
        ((size == DMA_HALF_WORD) & (source_address[0] | target_address[0])) |
        ((size == DMA_WORD) & ((source_address[1:0] != '0) | (target_address[1:0] != '0)));


//====================================================================================
//      MULTIPLEXER
//====================================================================================

    logic axi_valid, axi_error, ddr_valid, ddr_error;
    logic [31:0] axi_data, ddr_data, transfer_data;
    logic read_enable, read_valid, read_error, consume;
    logic axi_write_done, axi_write_error, ddr_write_done, ddr_write_error;
    logic write_complete, write_failed;
    logic axi_write_empty, ddr_write_empty, destination_empty;
    logic axi_read_idle, ddr_read_idle;

    assign read_enable = busy & !aborting & (remaining != '0) & !invalid_address & !write_failed;
    assign read_valid = source_ddr ? ddr_valid : axi_valid;
    assign read_error = read_valid & (source_ddr ? ddr_error : axi_error);

    assign transfer_data = source_ddr ? ddr_data : axi_data;
    assign write_complete = target_ddr ? ddr_write_done : axi_write_done;
    assign write_failed = target_ddr ? ddr_write_error : axi_write_error;

    assign consume = read_error | write_complete;
    assign fault = ((remaining != '0) & invalid_address) | read_error | write_failed;
    assign error = saved_error | fault;
    assign destination_empty = target_ddr ? ddr_write_empty : axi_write_empty;
    assign done = busy & ((aborting & destination_empty & axi_read_idle & ddr_read_idle) |
                         (!aborting & !fault & ((remaining == '0) | (write_complete & (remaining == 1)))));

        always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
            if (!rst_n_i) begin
                busy <= 1'b0;
                aborting <= 1'b0;
                saved_error <= 1'b0;
                source_address <= '0;
                target_address <= '0;
                remaining <= '0;
                address_wrap <= 1'b0;
            end else if (start) begin
                busy <= 1'b1;
                aborting <= 1'b0;
                saved_error <= 1'b0;
                source_address <= source;
                target_address <= target;
                remaining <= count;
                address_wrap <= 1'b0;
            end else if (done) begin
                busy <= 1'b0;
                aborting <= 1'b0;
            end else if (busy) begin
                if (fault) begin
                    aborting <= 1'b1;
                    saved_error <= 1'b1;
                end

                if (write_complete & !fault & !aborting) begin
                    source_address <= next_source[31:0];
                    target_address <= next_target[31:0];
                    address_wrap <= next_source[32] | next_target[32];
                    remaining <= remaining - 1'b1;
                end
            end
        end

//====================================================================================
//      DIRECT READER TO WRITER CONNECTIONS
//====================================================================================

    dma_reader #(
        .DDR                   ( 0                     ),
        .PIPELINE_LOW_ADDRESS  ( PIPELINE_LOW_ADDRESS  ),
        .PIPELINE_HIGH_ADDRESS ( PIPELINE_HIGH_ADDRESS )
    ) axi_reader (
        .clk_i   ( clk_i         ),
        .rst_n_i ( rst_n_i       ),
        .idle_o  ( axi_read_idle ),

        .clear_i   ( start | done ),
        .flush_i   ( aborting     ),
        .consume_i ( consume      ),

        .size_i           ( size                      ),
        .remaining_i      ( remaining                 ),
        .target_address_i ( target_address            ),
        .address_i        ( source_address            ),
        .enable_i         ( read_enable & !source_ddr ),

        .valid_o ( axi_valid ),
        .error_o ( axi_error ),

        .data_o    ( axi_data           ),
        .request_o ( axi_read_request_o ),
        .address_o ( axi_read_address_o ),
        .data_i    ( axi_read_data_i    ),

        .ready_i ( axi_read_ready_i ),
        .done_i  ( axi_read_done_i  ),
        .error_i ( axi_read_error_i )
    );

    logic ddr_read_request, ddr_write_request;
    logic [26:0] ddr_read_address, ddr_write_address;

    dma_reader #(
        .DDR ( 1 )
    ) ddr_reader (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .clear_i   ( start | done             ),
        .flush_i   ( aborting                 ),
        .enable_i  ( read_enable & source_ddr ),
        .consume_i ( consume                  ),

        .size_i           ( size           ),
        .remaining_i      ( remaining      ),
        .target_address_i ( target_address ),
        .address_i        ( source_address ),

        .idle_o  ( ddr_read_idle ),
        .valid_o ( ddr_valid     ),
        .error_o ( ddr_error     ),

        .data_o    ( ddr_data         ),
        .request_o ( ddr_read_request ),
        .address_o ( ddr_read_address ),

        .ready_i ( ddr_channel.ready      ),
        .done_i  ( ddr_channel.read_valid ),
        .error_i ( ddr_channel.read_error ),
        .data_i  ( ddr_channel.rdata      )
    );

    dma_writer #(
        .DDR ( 0 )
    ) axi_writer (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .valid_i ( busy & !aborting & read_valid & !read_error & !target_ddr ),
        .last_i  ( remaining == 1                                            ),
        .flush_i ( aborting                                                  ),

        .address_i ( target_address ),
        .data_i    ( transfer_data  ),
        .size_i    ( size           ),

        .done_o  ( axi_write_done  ),
        .error_o ( axi_write_error ),
        .empty_o ( axi_write_empty ),

        .request_o ( axi_write_request_o ),
        .address_o ( axi_write_address_o ),
        .data_o    ( axi_write_data_o    ),
        .strobe_o  ( axi_write_strobe_o  ),

        .ready_i ( axi_write_ready_i ),
        .done_i  ( axi_write_done_i  ),
        .error_i ( axi_write_error_i )
    );

    dma_writer #(
        .DDR ( 1 )
    ) ddr_writer (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .valid_i ( busy & !aborting & read_valid & !read_error & target_ddr ),
        .last_i  ( remaining == 1                                           ),
        .flush_i ( aborting                                                 ),

        .address_i ( target_address ),
        .data_i    ( transfer_data  ),
        .size_i    ( size           ),

        .done_o  ( ddr_write_done  ),
        .error_o ( ddr_write_error ),
        .empty_o ( ddr_write_empty ),

        .request_o ( ddr_write_request   ),
        .address_o ( ddr_write_address   ),
        .data_o    ( ddr_channel.wdata   ),
        .strobe_o  ( ddr_channel.wstrobe ),

        .ready_i ( ddr_channel.ready       ),
        .done_i  ( ddr_channel.write_valid ),
        .error_i ( ddr_channel.write_error )
    );

    /* DDR requests share one port; block data stays in the endpoints. */
    assign ddr_channel.trx_req = ddr_read_request | ddr_write_request;
    assign ddr_channel.trx_type = ddr_write_request;
    assign ddr_channel.trx_addr = ddr_write_request ? ddr_write_address : ddr_read_address;

endmodule : dma

`endif

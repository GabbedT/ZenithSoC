`ifndef VGA_PIXEL_SEQUENCER_SV
    `define VGA_PIXEL_SEQUENCER_SV

module vga_pixel_sequencer #(
    /* Width of a pixel */
    parameter PIXEL_WIDTH = 12,

    /* Depth of pixel buffer */
    parameter PIXEL_BUFFER_SIZE = 512
) (
    input logic clk_i,
    input logic rst_n_i,
    input logic display_i,
    input logic flush_i,

    /* Frame buffer */
    input logic packed_rgb444_i,
    input logic [26:0] base_address_i,
    input logic [19:0] size_i,

    /* Line buffer status */
    input logic full_i,

    /* Line buffer write */
    output logic write_o,
    output pixel_t pixel_o,

    /* Interface with master */
    input logic ddr_ready_i,
    input logic ddr_valid_i,
    input logic [127:0] ddr_data_i,
    output logic [26:0] ddr_address_o,
    output logic ddr_read_o,
    output logic [3:0] outstanding_count_o,
    output logic [4:0] buffered_packets_o
);

//====================================================================================
//      DDR REQUEST
//====================================================================================

    logic [18:0] frame_buffer_offset; logic buffer_full;
    logic [3:0] response_count;
    logic [3:0] outstanding_count;
    logic [4:0] credit_count;
    logic response_fifo_empty;
    logic request_accepted;

        always_ff @(posedge clk_i) begin
            if (!rst_n_i | !display_i | flush_i) begin
                frame_buffer_offset <= '0;
            end else if (request_accepted) begin
                if (frame_buffer_offset == ((size_i >> 4) - 1'b1)) begin
                    frame_buffer_offset <= '0;
                end else begin
                    frame_buffer_offset <= frame_buffer_offset + 1'b1;
                end
            end
        end

    /* Basically it's the size of the FIFO when the in-flight requests are serviced
     * it avoid the FIFO overflow */
    assign credit_count = response_count + outstanding_count;

    assign response_fifo_empty = response_count == 0;
    assign request_accepted = ddr_read_o & ddr_ready_i;

    /* Read until the credit count match a full buffer */
    assign ddr_read_o = display_i & !flush_i & ((credit_count < 8) | read_bundle);

    assign ddr_address_o = base_address_i + (frame_buffer_offset << 4);


//====================================================================================
//      DDR DATA FIFO
//====================================================================================

    logic read_bundle, buffer_empty; logic [127:0] pixel_bundle;
    logic bundle_valid;

    synchronous_buffer #(
        .BUFFER_DEPTH           ( 8   ), 
        .DATA_WIDTH             ( 128 ), 
        .FIRST_WORD_FALL_TROUGH ( 0   )
    ) ddr_data_buffer (
        .clk_i   ( clk_i                          ),
        .rst_n_i ( rst_n_i & display_i & !flush_i ),

        .write_i ( ddr_valid_i & !flush_i ),
        .read_i  ( read_bundle            ),

        .empty_o ( buffer_empty ),
        .full_o  ( buffer_full  ),

        .write_data_i ( ddr_data_i   ),
        .read_data_o  ( pixel_bundle )
    );


    /* Response FIFO occupancy and outstanding request credits */
    always_ff @(posedge clk_i) begin
        if (!rst_n_i | !display_i | flush_i) begin
            response_count <= '0;
            outstanding_count <= '0;
        end else begin
            case ({ddr_valid_i, read_bundle})
                2'b10: response_count <= response_count + 1'b1;

                2'b01: response_count <= response_count - 1'b1;
            endcase

            case ({request_accepted, ddr_valid_i})
                2'b10: outstanding_count <= outstanding_count + 1'b1;

                2'b01: outstanding_count <= outstanding_count - 1'b1;
            endcase
        end
    end


//====================================================================================
//      GEARBOX
//====================================================================================

    localparam int RESERVOIR_WIDTH = 256;
    localparam int RESERVOIR_COUNT_WIDTH = $clog2(RESERVOIR_WIDTH + 1);
    localparam logic [RESERVOIR_COUNT_WIDTH - 1:0] RESERVOIR_LOAD_LIMIT = 128;


    logic [RESERVOIR_WIDTH - 1:0] reservoir, reservoir_next;
    logic [RESERVOIR_COUNT_WIDTH - 1:0] reservoir_size, reservoir_size_next;
    logic [RESERVOIR_WIDTH - 1:0] reservoir_after_extract;
    logic [RESERVOIR_COUNT_WIDTH - 1:0] reservoir_size_after_extract;
    logic load_reservoir, extract_pixel;
    logic [7:0] reservoir_insert_index;


    /* The GPU stores contiguous RGB nibbles. Legacy VGA surfaces keep
     * each pixel in the low twelve bits of a sixteen-bit slot */
    localparam int PACKED_WIDTH = $bits(pixel_t);
    logic [RESERVOIR_COUNT_WIDTH - 1:0] pixel_bits;

    assign pixel_bits = packed_rgb444_i ? PACKED_WIDTH : PIXEL_WIDTH;
    assign extract_pixel = display_i & !flush_i & (reservoir_size >= pixel_bits) & !full_i;

    assign load_reservoir = display_i & !flush_i & bundle_valid & (reservoir_size <= RESERVOIR_LOAD_LIMIT);

    /* A synchronous FIFO read makes pixel_bundle valid one cycle after
     * read_bundle. Refill the staging word while consuming the current one
     * so the path remains pipelined after startup. */
    assign read_bundle = display_i & !flush_i & !response_fifo_empty & (!bundle_valid | load_reservoir);

        /*
         * A new 128-bit word is accepted when, after an optional pixel
         * extraction, there is room for all 128 bits.  With a 256-bit reservoir
         * this permits the following useful cases:
         *
         *   0   bits: load the first word
         *   128 bits: append the next word
         *   124 bits: extract 12 bits and append at bit 112
         */
        always_comb begin
            reservoir_after_extract = reservoir;
            reservoir_size_after_extract = reservoir_size;

            /* Remove the pixel at the bottom of the bit stream first. */
            if (extract_pixel) begin
                reservoir_after_extract = packed_rgb444_i ? (reservoir >> PACKED_WIDTH) : (reservoir >> PIXEL_WIDTH);
                reservoir_size_after_extract = reservoir_size - pixel_bits;
            end

            reservoir_insert_index = reservoir_size_after_extract[7:0];
            reservoir_next = reservoir_after_extract;
            reservoir_size_next = reservoir_size_after_extract;

            /* Append after the optional extraction.  This handles all byte and
             * nibble misalignment cases without special-case logic. */
            if (load_reservoir) begin
                reservoir_next[reservoir_insert_index +: 128] = pixel_bundle;
                reservoir_size_next = reservoir_size_after_extract + 128;
            end
        end


        always_ff @(posedge clk_i) begin
            if (!rst_n_i | !display_i | flush_i) begin
                reservoir_size <= '0;
                reservoir <= '0;
            end else begin
                reservoir_size <= reservoir_size_next;
                reservoir <= reservoir_next;
            end
        end


        always_ff @(posedge clk_i) begin
            if (!rst_n_i | !display_i | flush_i) begin
                bundle_valid <= 1'b0;
            end else begin
                case ({read_bundle, load_reservoir})
                    2'b10: bundle_valid <= 1'b1;

                    2'b01: bundle_valid <= 1'b0;
                endcase
            end
        end


//====================================================================================
//      OUTPUT
//====================================================================================

    assign pixel_o = flush_i ? '0 : pixel_t'(reservoir[11:0]);

    assign write_o = extract_pixel & !flush_i;

    assign outstanding_count_o = outstanding_count;

    /* Include the response FIFO, the staged bundle and complete 128-bit
     * portions of the reservoir. This is the data already available to the
     * scanout path, not requests that may still be delayed by DDR. */
    assign buffered_packets_o = response_count + bundle_valid + (reservoir_size >> 7);


//====================================================================================
//      ASSERTIONS
//====================================================================================

`ifndef SYNTHESIS

    localparam logic [RESERVOIR_COUNT_WIDTH - 1:0] RESERVOIR_CAPACITY = 9'd256;

    /* Parameter and protocol assumptions. */
    initial begin
        assert (PIXEL_WIDTH > 0) else $error("PIXEL_WIDTH must be greater than zero");
        
        assert (PIXEL_WIDTH <= RESERVOIR_WIDTH) else $error("PIXEL_WIDTH must fit in the reservoir");

        assert (PIXEL_BUFFER_SIZE > 0) else $error("PIXEL_BUFFER_SIZE must be greater than zero");
    end

    /* The reservoir count describes valid bits only. */
    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        reservoir_size <= RESERVOIR_CAPACITY)
        else $error("VGA reservoir count exceeded its capacity");

    /* A pixel is emitted only when a complete pixel is available and the
     * downstream line buffer can accept it. */
    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        write_o |-> (reservoir_size >= pixel_bits && !full_i))
        else $error("VGA sequencer emitted a pixel without space/data");

    /* The dynamic part-select must always remain inside the 256-bit reservoir. */
    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        load_reservoir |-> (reservoir_size_next <= RESERVOIR_CAPACITY))
        else $error("VGA reservoir append exceeded its capacity");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        load_reservoir |-> (reservoir_insert_index <= RESERVOIR_LOAD_LIMIT[7:0]))
        else $error("VGA dynamic reservoir part-select is out of range");

    /* The response FIFO has no ready input from this block. Therefore the
     * producer must not send data while the FIFO is full, unless this cycle
     * simultaneously consumes the FIFO head. */
    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        ddr_valid_i |-> (!buffer_full || read_bundle))
        else $error("DDR response FIFO overflow");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        read_bundle |-> (response_count != 0))
        else $error("DDR response FIFO read without a confirmed response");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        load_reservoir |-> bundle_valid)
        else $error("VGA gearbox loaded without a valid staged DDR word");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        response_count <= 8)
        else $error("DDR response FIFO occupancy exceeded capacity");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        outstanding_count <= 8)
        else $error("DDR request pipeline exceeded response FIFO credits");

    /* 128-bit requests are 16-byte requests and must be aligned accordingly. */
    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        (ddr_read_o && ddr_ready_i) |-> (ddr_address_o[3:0] == 4'b0))
        else $error("Unaligned VGA DDR request");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        ddr_read_o && !ddr_ready_i |=> $stable(ddr_address_o))
        else $error("VGA DDR request changed while stalled");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        base_address_i[3:0] == 4'b0)
        else $error("VGA framebuffer base address is not 16-byte aligned");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        size_i[3:0] == 4'b0)
        else $error("VGA framebuffer size is not a multiple of 16 bytes");

    /* A non-empty, non-zero-sized framebuffer must not produce an address
     * beyond its final 128-bit word. */
    assert property (@(posedge clk_i)
        disable iff (!rst_n_i || !display_i)
        (ddr_read_o && size_i != 0) |->
        (frame_buffer_offset < (size_i >> 4)))
        else $error("VGA framebuffer offset is outside the requested range");

`endif


endmodule : vga_pixel_sequencer

`endif

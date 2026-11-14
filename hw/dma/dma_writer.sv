`ifndef DMA_WRITER_SV
    `define DMA_WRITER_SV

module dma_writer #(
    parameter DDR = 0,

    localparam ADDRESS_WIDTH = DDR ? 27 : 32,
    localparam DATA_WIDTH = DDR ? 128 : 32
) (
    input logic clk_i,
    input logic rst_n_i,

    /* Commands */
    input logic valid_i,
    input logic last_i,
    input logic flush_i,

    /* Transaction */
    input logic [31:0] address_i,
    input logic [31:0] data_i,
    input dma_size_t size_i,

    /* Status */
    output logic done_o,
    output logic error_o,
    output logic empty_o,

    /* Slave out */
    output logic request_o,
    output logic [ADDRESS_WIDTH - 1:0] address_o,
    output logic [DATA_WIDTH - 1:0] data_o,
    output logic [DATA_WIDTH / 8 - 1:0] strobe_o,
    input logic ready_i,
    input logic done_i,
    input logic error_i
);

    generate
        if (DDR) begin : ddr_path
            typedef enum logic [1:0] { COLLECT, REQUEST, RESPONSE } state_t;
            state_t state_CRT;
            logic [127:0] packed_data, element_data;
            logic [15:0] packed_strobe, element_strobe;
            logic [26:0] packed_address;
            logic acknowledge, last_element;
            logic [4:0] next_offset;

            /* As data arrives build the 128 bit world */
            assign next_offset = {1'b0, address_i[3:0]} + (5'd1 << size_i);
            assign last_element = last_i | next_offset[4];
            assign element_data = {96'b0, data_i} << {address_i[3:0], 3'b0};
            assign element_strobe = {12'b0, dma_strobe(size_i)} << address_i[3:0];

            /* Transaction output */
            assign request_o = state_CRT == REQUEST;
            assign address_o = packed_address;
            assign data_o = packed_data;
            assign strobe_o = packed_strobe;

            /* Status */
            assign error_o = (state_CRT == RESPONSE) & done_i & error_i;
            assign empty_o = (state_CRT == COLLECT) & (packed_strobe == '0);
            assign done_o = ((state_CRT == COLLECT) & valid_i & !flush_i & !last_element) |
                            ((state_CRT == RESPONSE) & done_i & acknowledge);

                /* Assemble one DDR transaction, including partial blocks. */
                always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
                    if (!rst_n_i) begin
                        state_CRT <= COLLECT;
                        packed_data <= '0;
                        packed_strobe <= '0;
                        packed_address <= '0;
                        acknowledge <= 1'b0;
                    end else begin
                        case (state_CRT)
                            COLLECT: begin
                                if (flush_i) begin
                                    if (packed_strobe != '0) begin
                                        acknowledge <= 1'b0;
                                        state_CRT <= REQUEST;
                                    end
                                end else if (valid_i) begin
                                    if (packed_strobe == '0) begin
                                        packed_address <= {address_i[26:4], 4'b0};
                                    end

                                    for (int i = 0; i < 16; ++i) begin
                                        /* Pack the data into it's strobe position */
                                        if (element_strobe[i]) begin
                                            packed_data[i * 8 +: 8] <= element_data[i * 8 +: 8];
                                        end
                                    end

                                    packed_strobe <= packed_strobe | element_strobe;
                                    
                                    if (last_element) begin
                                        /* Request DDR access when last element has been packed */
                                        acknowledge <= 1'b1;
                                        state_CRT <= REQUEST;
                                    end
                                end
                            end

                            REQUEST: begin
                                if (ready_i) begin
                                    state_CRT <= RESPONSE;
                                end
                            end

                            RESPONSE: begin
                                if (done_i) begin
                                    state_CRT <= COLLECT;

                                    packed_strobe <= '0;
                                    acknowledge <= 1'b0;
                                end
                            end

                            default: begin
                                state_CRT <= COLLECT;
                                packed_strobe <= '0;
                                acknowledge <= 1'b0;
                            end
                        endcase
                    end
                end
        end else begin : axi_path
            logic pending;
            
            assign request_o = valid_i & !pending;
            assign address_o = address_i;
            assign data_o = data_i << {address_i[1:0], 3'b0};
            assign strobe_o = dma_strobe(size_i) << address_i[1:0];

            assign done_o = pending & done_i;
            assign error_o = done_o & error_i;
            assign empty_o = !pending;

                always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
                    if (!rst_n_i) begin
                        pending <= 1'b0;
                    end else if (done_o) begin
                        pending <= 1'b0;
                    end else if (request_o & ready_i) begin
                        pending <= 1'b1;
                    end
                end
        end
    endgenerate

endmodule : dma_writer

`endif

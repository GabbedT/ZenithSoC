`ifndef DMA_REGISTERS_SV
    `define DMA_REGISTERS_SV

module dma_registers (
    input logic clk_i,
    input logic rst_n_i,

    input logic busy_i,
    input logic done_i,
    input logic error_i,
    output logic start_o,
    output logic [31:0] source_o,
    output logic [31:0] target_o,
    output dma_size_t size_o,
    output logic [31:0] count_o,

    input logic write_i,
    input dma_registers_t write_address_i,
    input logic [3:0][7:0] write_data_i,
    input logic [3:0] write_strobe_i,
    output logic write_error_o,

    input logic read_i,
    input dma_registers_t read_address_i,
    output logic [31:0] read_data_o,
    output logic read_error_o
);

//====================================================================================
//      CONFIGURATION AND STATUS
//====================================================================================

    logic done, error;

    assign write_error_o = write_i & (busy_i | (write_address_i > DMA_CONTROL));
    assign read_error_o = read_i & (read_address_i > DMA_STATUS);
    assign start_o = write_i & !write_error_o & (write_address_i == DMA_CONTROL) & write_strobe_i[0] & write_data_i[0][0];

        always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
            if (!rst_n_i) begin
                source_o <= '0;
                target_o <= '0;
                size_o <= DMA_WORD;
                count_o <= '0;
                done <= 1'b0;
                error <= 1'b0;
            end else begin
                if (start_o) begin
                    done <= 1'b0;
                    error <= 1'b0;
                end else if (done_i) begin
                    done <= 1'b1;
                    error <= error_i;
                end

                if (write_i & !write_error_o) begin
                    for (int i = 0; i < 4; i++) begin
                        if (write_strobe_i[i]) begin
                            case (write_address_i)
                                DMA_SOURCE: source_o[i * 8 +: 8] <= write_data_i[i];

                                DMA_TARGET: target_o[i * 8 +: 8] <= write_data_i[i];

                                DMA_COUNT: count_o[i * 8 +: 8] <= write_data_i[i];
                            endcase
                        end
                    end

                    if ((write_address_i == DMA_SIZE) & write_strobe_i[0]) begin
                        size_o <= dma_size_t'(write_data_i[0][1:0]);
                    end
                end
            end
        end


//====================================================================================
//      READ MULTIPLEXER
//====================================================================================

        always_comb begin
            read_data_o = '0;

            case (read_address_i)
                DMA_SOURCE: read_data_o = source_o;

                DMA_TARGET: read_data_o = target_o;

                DMA_SIZE: read_data_o[1:0] = size_o;

                DMA_COUNT: read_data_o = count_o;

                DMA_STATUS: read_data_o[2:0] = {error, done, busy_i};
            endcase
        end

endmodule : dma_registers

`endif

`ifndef DMA_READER_SV
    `define DMA_READER_SV

module dma_reader #(
    parameter DDR = 0,
    parameter logic [31:0] PIPELINE_LOW_ADDRESS = NCMEM_BASE_ADDRESS,
    parameter logic [31:0] PIPELINE_HIGH_ADDRESS = NCMEM_BASE_ADDRESS + NC_MEMORY_SIZE - 1,
    parameter int READ_DEPTH = 4,

    localparam ADDRESS_WIDTH = DDR ? 27 : 32,
    localparam DATA_WIDTH = DDR ? 128 : 32
) (
    input logic clk_i,
    input logic rst_n_i,
    input logic clear_i,
    input logic flush_i,
    input dma_size_t size_i,
    input logic [31:0] remaining_i,
    input logic [31:0] target_address_i,
    output logic idle_o,

    input logic enable_i,
    input logic consume_i,
    input logic [31:0] address_i,
    output logic valid_o,
    output logic error_o,
    output logic [31:0] data_o,

    output logic request_o,
    output logic [ADDRESS_WIDTH - 1:0] address_o,
    input logic ready_i,
    input logic done_i,
    input logic error_i,
    input logic [DATA_WIDTH - 1:0] data_i
);

    localparam OFFSET_WIDTH = $clog2(DATA_WIDTH / 8);

    typedef enum logic [1:0] { IDLE, RESPONSE, DATA } state_t;


    state_t state_CRT;
    logic [DATA_WIDTH - 1:0] response_data, shifted_data;
    logic [ADDRESS_WIDTH - 1:OFFSET_WIDTH] response_address;
    logic response_error, block_valid, block_hit;

    if (!DDR) begin : axi_pipeline
        localparam int COUNT_WIDTH = $clog2(READ_DEPTH + 1);
        localparam int POINTER_WIDTH = (READ_DEPTH > 1) ? $clog2(READ_DEPTH) : 1;

        logic [32:0] response_memory [READ_DEPTH];
        logic [POINTER_WIDTH-1:0] head, tail;
        logic [COUNT_WIDTH-1:0] reserved, pending, count;
        logic accept, push, pop, retire, bypass;
        logic [32:0] next_address;
        logic [31:0] window, block_elements, shifted_word;
        logic pipeline_safe;

        /* Prefetch only RAM, up to the current DDR packet boundary */
        assign next_address = {1'b0, address_i} + (33'(reserved) << size_i);
        assign pipeline_safe = target_address_i[31] & !next_address[32] & (address_i >= PIPELINE_LOW_ADDRESS) &
                               (next_address[31:0] <= PIPELINE_HIGH_ADDRESS);

        assign block_elements = (32'd16 - {28'b0, target_address_i[3:0]}) >> size_i;
        assign window = pipeline_safe ? ((remaining_i < block_elements) ? remaining_i : block_elements) : 1;
        
        /* Output transaction */
        assign request_o = enable_i & !flush_i & (reserved < READ_DEPTH) & (32'(reserved) < window);
        assign address_o = {next_address[31:2], 2'b0};
        assign data_o = shifted_word;

        /* Status */
        assign valid_o = !flush_i & ((count != '0) | bypass);
        assign idle_o = pending == '0;
        assign error_o = valid_o & ((count != '0) ? response_memory[head][32] : error_i);

        /* Accept the transaction and retire the data */
        assign accept = request_o & ready_i;
        assign retire = valid_o & consume_i;

        assign bypass = (count == '0) & done_i;
        assign shifted_word = ((count != '0) ? response_memory[head][31:0] : data_i) >> {address_i[1:0], 3'b0};
        assign push = done_i & !flush_i & !(bypass & consume_i);
        assign pop = (count != '0) & retire;

        always_ff @(posedge clk_i) begin
            if (!rst_n_i) begin
                reserved <= '0;
                pending <= '0;
                count <= '0;
                head <= '0;
                tail <= '0;
            end else if (clear_i) begin
                reserved <= '0;
                pending <= '0;
                count <= '0;
                head <= '0;
                tail <= '0;
            end else begin
                case ({accept, done_i})
                    2'b10: begin pending <= pending + 1'b1; end
                    2'b01: begin pending <= pending - 1'b1; end
                endcase

                if (flush_i) begin
                    reserved <= pending - COUNT_WIDTH'(done_i);
                    count <= '0;
                    head <= '0;
                    tail <= '0;
                end else begin
                    /* Count transactions */
                    case ({accept, retire})
                        2'b10: begin reserved <= reserved + 1'b1; end
                        2'b01: begin reserved <= reserved - 1'b1; end
                    endcase

                    /* FIFO Logic */
                    if (push) begin
                        response_memory[tail] <= {error_i, data_i};
                        tail <= (tail == READ_DEPTH - 1) ? '0 : (tail + 1'b1);
                    end
                    
                    if (pop) begin
                        head <= (head == READ_DEPTH - 1) ? '0 : (head + 1'b1);
                    end

                    case ({push, pop})
                        2'b10: begin count <= count + 1'b1; end
                        2'b01: begin count <= count - 1'b1; end
                        default: begin end
                    endcase
                end
            end
        end

        `ifdef SV_ASSERTION
            assert property (@(posedge clk_i) disable iff (!rst_n_i) int'(reserved) <= READ_DEPTH);
            assert property (@(posedge clk_i) disable iff (!rst_n_i) count <= reserved);
            assert property (@(posedge clk_i) disable iff (!rst_n_i) done_i |-> pending != '0);
            assert property (@(posedge clk_i) disable iff (!rst_n_i) clear_i |-> pending == '0);
        `endif

    end else begin : ddr_block
        assign idle_o = state_CRT != RESPONSE;

        /* Retain a DDR block until all requested elements are consumed */
        assign block_hit = DDR & block_valid & (response_address == address_i[ADDRESS_WIDTH - 1:OFFSET_WIDTH]);

        assign request_o = enable_i & (state_CRT == IDLE) & !block_hit;
        assign address_o = {address_i[ADDRESS_WIDTH - 1:OFFSET_WIDTH], {OFFSET_WIDTH{1'b0}}};
        assign data_o = shifted_data[31:0];

        assign valid_o = (state_CRT == DATA) | ((state_CRT == IDLE) & enable_i & block_hit);
        assign error_o = (state_CRT == DATA) & response_error;

        assign shifted_data = response_data >> {address_i[OFFSET_WIDTH - 1:0], 3'b0};

        always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
            if (!rst_n_i) begin
                state_CRT <= IDLE;
                response_data <= '0;
                response_address <= '0;
                response_error <= 1'b0;
                block_valid <= 1'b0;
            end else if (clear_i) begin
                state_CRT <= IDLE;
                response_error <= 1'b0;
                block_valid <= 1'b0;
            end else begin
                case (state_CRT)
                    IDLE: begin
                        if (request_o & ready_i) begin
                            state_CRT <= RESPONSE;
                        end
                    end

                    RESPONSE: begin
                        if (done_i) begin
                            state_CRT <= DATA;

                            response_data <= data_i;
                            response_address <= address_i[ADDRESS_WIDTH - 1:OFFSET_WIDTH];
                            response_error <= error_i;
                            
                            block_valid <= DDR & !error_i;
                        end
                    end

                    DATA: begin
                        if (consume_i) begin
                            state_CRT <= IDLE;
                        end
                    end

                    default: begin
                        state_CRT <= IDLE;
                    end
                endcase
            end
        end
    end

endmodule : dma_reader

`endif

`ifndef GPU_GEOMETRY_DDR_SV
    `define GPU_GEOMETRY_DDR_SV

module gpu_geometry_ddr #(
    parameter int FIFO_DEPTH = 16,
    localparam int COUNT_WIDTH = $clog2(FIFO_DEPTH + 1)
) (
    input logic clk_i,
    input logic rst_n_i,

    input logic start_i,
    input logic soft_reset_i,
    input logic direct_i,
    input logic gpu_busy_i,
    input logic raster_done_i,
    output logic stream_end_o,
    output logic busy_o,
    output logic done_o,
    output logic [2:0] error_o,

    input logic [31:0] vertex_base_i,
    input logic [31:0] vertex_end_i,
    input logic [31:0] primitive_base_i,
    input logic [31:0] primitive_end_i,

    input logic [COUNT_WIDTH - 1:0] input_count_i,
    output logic push_o,
    output logic [127:0] vertex_data_o,

    input logic [COUNT_WIDTH - 1:0] output_count_i,
    output logic pop_o,
    input logic [127:0] primitive_data_i,

    dev2ddr_interface.master vertex_channel,
    dev2ddr_interface.master primitive_channel
);

//====================================================================================
//      JOB BOUNDS
//====================================================================================

    /* Both formats occupy four 16-byte beats per triangle
     * Exclusive ends may reach the first byte beyond physical DDR */
    function automatic logic valid_range(input logic [31:0] base, input logic [31:0] limit);
        logic aligned, whole_records, in_ddr;

        aligned = base[3:0] == '0;
        whole_records = base[5:0] == limit[5:0];
        in_ddr = (base >= 32'h8000_0000) & (limit <= 32'h8800_0000);
        return in_ddr & (base <= limit) & aligned & whole_records;
    endfunction

    logic valid_vertices, valid_primitives;
    logic begin_job, running, direct;

    assign valid_vertices = valid_range(vertex_base_i, vertex_end_i);
    assign valid_primitives = direct_i | valid_range(primitive_base_i, primitive_end_i);

    /* Preserve the extra address bit to represent the exclusive end at 128 MiB */
    logic [27:4] vertex_address, vertex_limit, primitive_address, primitive_limit;
    logic read_accept, write_accept;

        always_ff @(posedge clk_i) begin
            if (begin_job) begin
                direct <= direct_i;

                vertex_address <= vertex_base_i[27:4];
                vertex_limit <= vertex_end_i[27:4];

                primitive_address <= primitive_base_i[27:4];
                primitive_limit <= primitive_end_i[27:4];
            end else begin
                if (read_accept) begin
                    vertex_address <= vertex_address + 1'b1;
                end

                if (write_accept) begin
                    primitive_address <= primitive_address + 1'b1;
                end
            end
        end


//====================================================================================
//      VERTEX FETCH
//====================================================================================

    /* Reserve a GE FIFO slot at request acceptance, since a DDR response
     * cannot stall even when the geometry pipeline stops consuming words */
    localparam logic [COUNT_WIDTH - 1:0] CAPACITY = COUNT_WIDTH'(FIFO_DEPTH);

    logic [COUNT_WIDTH - 1:0] reads_pending, writes_pending;
    logic [COUNT_WIDTH:0] reserved;
    logic input_complete, read_failed;

    assign reserved = {1'b0, input_count_i} + reads_pending;
    assign input_complete = (vertex_address == vertex_limit) & (reads_pending == '0);

    assign vertex_channel.trx_req  = running & (vertex_address != vertex_limit) & (reserved < {1'b0, CAPACITY});
    assign vertex_channel.trx_type = 1'b0;
    assign vertex_channel.trx_addr = {vertex_address[26:4], 4'b0};
    assign vertex_channel.wdata    = '0;
    assign vertex_channel.wstrobe  = '0;

    assign read_accept = vertex_channel.trx_req & vertex_channel.ready;
    assign read_failed = vertex_channel.read_valid & vertex_channel.read_error;

    assign push_o = running & vertex_channel.read_valid & !vertex_channel.read_error;

    assign vertex_data_o = vertex_channel.rdata;


//====================================================================================
//      PRIMITIVE WRITEBACK
//====================================================================================

    /* The synchronous packer holds its output until the next pop
     * Refill this one-word stage on the same edge that DDR takes its data */
    logic word_valid, write_failed, overflow, stage_available;

    assign stage_available = !word_valid | write_accept;
    assign pop_o = running & !direct & stage_available & (output_count_i != '0);

        always_ff @(posedge clk_i) begin
            if (!rst_n_i) begin
                word_valid <= 1'b0;
            end else if (!running | stage_available) begin
                word_valid <= pop_o;
            end
        end

    /* Clipping can expand the stream, so check the output limit on every beat */
    assign overflow = word_valid & (primitive_address == primitive_limit);

    assign primitive_channel.trx_req  = running & word_valid & !overflow & (writes_pending < CAPACITY);
    assign primitive_channel.trx_type = 1'b1;
    assign primitive_channel.trx_addr = {primitive_address[26:4], 4'b0};
    assign primitive_channel.wdata    = primitive_data_i;
    assign primitive_channel.wstrobe  = '1;

    assign write_accept = primitive_channel.trx_req & primitive_channel.ready;
    assign write_failed = primitive_channel.write_valid & primitive_channel.write_error;


//====================================================================================
//      COMPLETION BARRIER
//====================================================================================

        /* Count accepted beats through completion, including across a GE soft reset */
        always_ff @(posedge clk_i) begin
            if (!rst_n_i) begin
                reads_pending <= '0;
                writes_pending <= '0;
            end else begin
                case ({read_accept, vertex_channel.read_valid})
                    2'b10: reads_pending <= reads_pending + 1'b1;

                    2'b01: reads_pending <= reads_pending - 1'b1;
                endcase

                case ({write_accept, primitive_channel.write_valid})
                    2'b10: writes_pending <= writes_pending + 1'b1;

                    2'b01: writes_pending <= writes_pending - 1'b1;
                endcase
            end
        end

    logic outstanding, packer_empty, buffered_complete;
    logic [1:0] idle_history;

        /* GPU busy excludes the packer's internal triangle queue. After the last
        * GE handoff it takes one clock to load a triangle and one to publish
        * word zero. Check the word FIFO again after both clocks have elapsed */
        always_ff @(posedge clk_i) begin
            if (!running | !input_complete | gpu_busy_i) begin
                idle_history <= '0;
            end else begin
                idle_history <= {idle_history[0], 1'b1};
            end
        end

    assign outstanding = (reads_pending != '0) | (writes_pending != '0);
    assign packer_empty = (output_count_i == '0) & !word_valid;
    assign buffered_complete = (&idle_history) & packer_empty & !outstanding;


//====================================================================================
//      JOB CONTROL
//====================================================================================

    typedef enum logic [2:0] {
        IDLE, RUN, FAULT_DRAIN, RESET_DRAIN, COMPLETE
    } state_t;

    state_t state_CRT, state_NXT;

        always_ff @(posedge clk_i) begin
            if (!rst_n_i) begin
                state_CRT <= IDLE;
            end else begin
                state_CRT <= state_NXT;
            end
        end

        always_comb begin
            /* Default Values */
            state_NXT = state_CRT;
            begin_job = 1'b0;
            busy_o = 1'b0;
            done_o = 1'b0;
            running = 1'b0;
            stream_end_o = 1'b0;

            case (state_CRT)
                IDLE, COMPLETE: begin
                    done_o = state_CRT == COMPLETE;

                    if (start_i & !soft_reset_i) begin
                        begin_job = 1'b1;

                        if (valid_vertices & valid_primitives) begin
                            state_NXT = RUN;
                        end else begin
                            /* Drop DONE for one clock so consecutive faults each raise an event */
                            state_NXT = FAULT_DRAIN;
                        end
                    end
                end

                RUN: begin
                    /* START after STOP resumes the IP without rewinding either cursor */
                    busy_o = 1'b1;
                    running = !soft_reset_i;
                    stream_end_o = direct & input_complete & !soft_reset_i;

                    if (read_failed | write_failed | overflow) begin
                        state_NXT = FAULT_DRAIN;
                    end else if (direct ? (stream_end_o & raster_done_i) : buffered_complete) begin
                        state_NXT = COMPLETE;
                    end
                end

                FAULT_DRAIN: begin
                    busy_o = 1'b1;
                    if (!outstanding) state_NXT = COMPLETE;
                end

                RESET_DRAIN: begin
                    busy_o = 1'b1;
                    if (!outstanding) state_NXT = IDLE;
                end

                default: state_NXT = IDLE;
            endcase

            if (soft_reset_i) begin
                state_NXT = outstanding ? RESET_DRAIN : IDLE;
            end
        end

        always_ff @(posedge clk_i) begin
            if (!rst_n_i | soft_reset_i) begin
                error_o <= '0;
            end else if (begin_job) begin
                error_o <= {2'b0, !(valid_vertices & valid_primitives)};
            end else if (running) begin
                if (overflow) begin
                    error_o[1] <= 1'b1;
                end

                if (read_failed | write_failed) begin
                    error_o[2] <= 1'b1;
                end
            end
        end

endmodule : gpu_geometry_ddr

`endif

`ifndef GPU_SV
    `define GPU_SV

module gpu (
    input logic clk_i,
    input logic rst_n_i,
    output logic interrupt_o,

    input logic write_i,
    input logic [6:0] write_address_i,
    input logic [31:0] write_data_i,
    input logic [3:0] write_strobe_i,
    output logic write_error_o,
    output logic write_done_o,

    input logic read_i,
    input logic [6:0] read_address_i,
    output logic [31:0] read_data_o,
    output logic read_error_o,
    output logic read_done_o,

    dev2ddr_interface.master vertex_channel,
    dev2ddr_interface.master primitive_channel,
    dev2ddr_interface.master read_channel,
    dev2ddr_interface.master write_channel
);

//====================================================================================
//      REGISTER ADAPTER
//====================================================================================

    /* Reuse a reserved GE word for the external memory job status */
    localparam logic [6:0] FEEDER_STATUS = 7'h24;

    logic feeder_busy, feeder_done;
    logic [2:0] feeder_error;
    logic status_read, read_core;
    logic [4:0] status;
    logic [31:0] register_data;
    logic register_error, reject_write, rejected;

    /* GE may be idle during a DDR gap. Keep the stream destination fixed
     * even in those gaps, before PrismaGPU's internal mode lock applies */
    logic control_write, change_mode, direct_mode, selected_mode;
    logic update_mode, requested_mode, start, soft_reset;

    assign read_core = read_i & (read_address_i != FEEDER_STATUS);
    assign control_write = write_i & (write_address_i == 7'h00);
    assign change_mode = write_strobe_i[1] & (write_data_i[9] != selected_mode);
    assign reject_write = control_write & feeder_busy & change_mode;

        /* The IP registers both access errors and read data. Delay completion
        * and observe control pulses only for writes accepted by both layers */
        always_ff @(posedge clk_i) begin
            if (!rst_n_i) begin
                write_done_o <= 1'b0;
                read_done_o <= 1'b0;
                status_read <= 1'b0;
                rejected <= 1'b0;
                update_mode <= 1'b0;
                direct_mode <= 1'b0;
                start <= 1'b0;
                soft_reset <= 1'b0;
            end else begin
                write_done_o <= write_i;
                read_done_o <= read_i;
                status_read <= read_i & (read_address_i == FEEDER_STATUS);
                rejected <= reject_write;
                update_mode <= control_write & write_strobe_i[1];
                direct_mode <= selected_mode;
                start <= control_write & write_strobe_i[0] & write_data_i[1];
                soft_reset <= control_write & write_strobe_i[0] & write_data_i[3];
            end
        end

        always_ff @(posedge clk_i) begin
            requested_mode <= write_data_i[9];
            status <= {feeder_error, feeder_done, feeder_busy};
        end

    assign selected_mode = (update_mode & !write_error_o) ? requested_mode : direct_mode;
    assign write_error_o = register_error | rejected;
    assign read_data_o = status_read ? {27'b0, status} : register_data;


//====================================================================================
//      PRISMA GPU
//====================================================================================

    /* Four triangles per FIFO, matching the native PrismaGPU configuration */
    localparam int FIFO_DEPTH = 16;
    localparam int COUNT_WIDTH = $clog2(FIFO_DEPTH + 1);

    /* Match triangle_multiply_ip PipeStages in project_config.tcl */
    localparam int MULTIPLIER_LATENCY = 3;

    logic [31:0] vertex_base, vertex_end, primitive_base, primitive_end;
    logic [COUNT_WIDTH - 1:0] input_count, output_count;
    logic [127:0] vertex_data, primitive_data;
    logic push, pop, stream_end, gpu_busy, raster_done;

    gpu_ddr_interface raster_read();
    gpu_ddr_interface raster_write();

    prismaGPU #(
        .INPUT_FIFO_DEPTH   ( FIFO_DEPTH         ),
        .OUTPUT_FIFO_DEPTH  ( FIFO_DEPTH         ),
        .MULTIPLIER_LATENCY ( MULTIPLIER_LATENCY )
    ) core (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .interrupt_o ( interrupt_o ),
        .busy_o      ( gpu_busy    ),
        .done_o      ( raster_done ),

        .reg_write_i         ( write_i & !reject_write ),
        .reg_write_address_i ( write_address_i         ),
        .reg_write_data_i    ( write_data_i            ),
        .reg_write_strobe_i  ( write_strobe_i          ),
        .reg_write_error_o   ( register_error          ),

        .reg_read_i         ( read_core      ),
        .reg_read_address_i ( read_address_i ),
        .reg_read_data_o    ( register_data  ),
        .reg_read_error_o   ( read_error_o   ),

        .vertex_buffer_base_o    ( vertex_base    ),
        .vertex_buffer_end_o     ( vertex_end     ),
        .primitive_buffer_base_o ( primitive_base ),
        .primitive_buffer_end_o  ( primitive_end  ),

        .ge_done_i           ( feeder_done    ),
        .write_i             ( push           ),
        .write_data_i        ( vertex_data    ),
        .input_word_count_o  ( input_count    ),
        .read_i              ( pop            ),
        .read_data_o         ( primitive_data ),
        .output_word_count_o ( output_count   ),

        .stream_end_i ( stream_end   ),
        .read_ddr     ( raster_read  ),
        .write_ddr    ( raster_write )
    );


//====================================================================================
//      DDR CHANNELS
//====================================================================================

    gpu_geometry_ddr #(
        .FIFO_DEPTH ( FIFO_DEPTH )
    ) geometry_memory (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .start_i       ( start & !write_error_o      ),
        .soft_reset_i  ( soft_reset & !write_error_o ),
        .direct_i      ( selected_mode               ),
        .gpu_busy_i    ( gpu_busy                    ),
        .raster_done_i ( raster_done                 ),
        .stream_end_o  ( stream_end                  ),
        .busy_o        ( feeder_busy                 ),
        .done_o        ( feeder_done                 ),
        .error_o       ( feeder_error                ),

        .vertex_base_i    ( vertex_base    ),
        .vertex_end_i     ( vertex_end     ),
        .primitive_base_i ( primitive_base ),
        .primitive_end_i  ( primitive_end  ),

        .input_count_i ( input_count ),
        .push_o        ( push        ),
        .vertex_data_o ( vertex_data ),

        .output_count_i   ( output_count   ),
        .pop_o            ( pop            ),
        .primitive_data_i ( primitive_data ),

        .vertex_channel    ( vertex_channel    ),
        .primitive_channel ( primitive_channel )
    );

    gpu_raster_ddr raster_reader (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .raster ( raster_read  ),
        .memory ( read_channel )
    );

    gpu_raster_ddr raster_writer (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .raster ( raster_write  ),
        .memory ( write_channel )
    );

endmodule : gpu

`endif

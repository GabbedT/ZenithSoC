`ifndef GPU_RASTER_DDR_SV
    `define GPU_RASTER_DDR_SV

module gpu_raster_ddr (
    input logic clk_i,
    input logic rst_n_i,

    gpu_ddr_interface.slave raster,
    dev2ddr_interface.master memory
);

//====================================================================================
//      APERTURE CHECK AND ADDRESS TRANSLATION
//====================================================================================

    /* Each raster port waits for its response before presenting the next beat
     * Reject invalid addresses locally so truncation cannot alias valid DDR */
    logic in_range, reject_read, reject_write;

    assign in_range = (raster.trx_addr[31:27] == 5'b10000) & (raster.trx_addr[3:0] == '0);
    assign raster.ready = !in_range | memory.ready;

    assign memory.trx_req  = raster.trx_req & in_range;
    assign memory.trx_addr = raster.trx_addr[26:0];
    assign memory.trx_type = raster.trx_type;
    assign memory.wdata    = raster.wdata;
    assign memory.wstrobe  = raster.wstrobe;

        always_ff @(posedge clk_i) begin
            if (!rst_n_i) begin
                reject_read <= 1'b0;
                reject_write <= 1'b0;
            end else begin
                reject_read <= raster.trx_req & !in_range & !raster.trx_type;
                reject_write <= raster.trx_req & !in_range & raster.trx_type;
            end
        end

    assign raster.rdata = memory.rdata;
    assign raster.read_valid = memory.read_valid | reject_read;
    assign raster.read_error = memory.read_error | reject_read;
    assign raster.write_valid = memory.write_valid | reject_write;
    assign raster.write_error = memory.write_error | reject_write;

endmodule : gpu_raster_ddr

`endif

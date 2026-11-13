`ifndef AXI_MASTER_SV
    `define AXI_MASTER_SV

module axi_master (
    /* Global signals */
    input logic axi_ACLK, 
    input logic axi_ARESETN, 


    /* AXI connectivity */
    axi_write_interface.master write_channel, 
    axi_read_interface.master read_channel, 


    /* Write request informations */
    input logic write_start_i,
    input logic [31:0] write_address_i,
    input logic [31:0] write_data_i,
    input logic [3:0] write_strobe_i,

    output logic write_done_o,
    output logic write_cts_o,


    /* Read request informations */
    input logic read_start_i,
    input logic read_invalid_i,
    input logic [31:0] read_address_i,
    
    output logic [31:0] read_data_o,
    output logic read_done_o,
    output logic read_cts_o,


    /* Status */
    output axi_response_t write_response_o,
    output axi_response_t read_response_o
);

    /* One buffered request per direction. CTS acknowledges input capture, not
     * a downstream grant. A requester may change its payload after start & CTS. */
    logic write_active, read_active, read_issued, read_cancelled;
    logic read_pending;
    logic write_accept, read_accept, read_complete, read_cancel_pending;

    assign write_cts_o = (!write_active | write_done_o);
    assign write_accept = write_start_i & write_cts_o;
    assign write_channel.BREADY = 1'b1;
    assign write_done_o = write_active & write_channel.BVALID;
    assign write_response_o = write_done_o ? write_channel.BRESP : OKAY;

    always_ff @(posedge axi_ACLK) begin
        if (write_accept) begin
            write_channel.AWADDR <= write_address_i;
            write_channel.WDATA <= write_data_i;
            write_channel.WSTRB <= write_strobe_i;
        end
    end

    always_ff @(posedge axi_ACLK `ifdef ASYNC or negedge axi_ARESETN `endif) begin
        if (!axi_ARESETN) begin
            write_active <= 1'b0;
            write_channel.AWVALID <= 1'b0;
            write_channel.WVALID <= 1'b0;
        end else begin
            if (write_done_o) write_active <= 1'b0;

            if (write_channel.AWREADY) write_channel.AWVALID <= 1'b0;

            if (write_channel.WREADY) write_channel.WVALID <= 1'b0;

            if (write_accept) begin
                write_active <= 1'b1;
                write_channel.AWVALID <= 1'b1;
                write_channel.WVALID <= 1'b1;
            end
        end
    end

    /* Cancellation before address acceptance removes the request. Once a
     * slave accepted it, drain its response before reusing this master's slot.
     * Other masters' reads and responses are never affected by invalidation. */
    assign read_channel.ARVALID = read_pending & !read_invalid_i;
    assign read_channel.RREADY = 1'b1;
    assign read_complete = read_active & read_channel.RVALID;
    assign read_cancel_pending = read_invalid_i & read_active & !read_issued;
    assign read_cts_o = (!read_active | read_complete | read_cancel_pending) & !read_invalid_i;
    assign read_accept = read_start_i & read_cts_o;
    assign read_done_o = read_complete & !read_cancelled & !read_invalid_i;
    assign read_data_o = read_channel.RDATA;
    assign read_response_o = read_done_o ? read_channel.RRESP : OKAY;

    always_ff @(posedge axi_ACLK) begin
        if (read_accept) read_channel.ARADDR <= read_address_i;
    end

    always_ff @(posedge axi_ACLK `ifdef ASYNC or negedge axi_ARESETN `endif) begin
        if (!axi_ARESETN) begin
            read_active <= 1'b0;
            read_pending <= 1'b0;
            read_issued <= 1'b0;
            read_cancelled <= 1'b0;
        end else begin
            if (read_channel.ARVALID & read_channel.ARREADY) begin
                read_pending <= 1'b0;
                read_issued <= 1'b1;
            end

            if (read_invalid_i & read_active) begin
                read_pending <= 1'b0;
                read_cancelled <= 1'b1;
            end

            if (read_complete | read_cancel_pending) begin
                read_active <= 1'b0;
                read_issued <= 1'b0;
            end
            
            if (read_accept) begin
                read_active <= 1'b1;
                read_pending <= 1'b1;
                read_issued <= 1'b0;
                read_cancelled <= 1'b0;
            end
        end
    end

endmodule : axi_master

`endif

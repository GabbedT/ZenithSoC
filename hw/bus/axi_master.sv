`ifndef AXI_MASTER_SV
    `define AXI_MASTER_SV

module axi_master #(
    parameter bit PIPELINED_READ = 1'b0,
    parameter int READ_DEPTH     = 4
) (
    /* Global signals */
    input logic axi_ACLK,
    input logic axi_ARESETN,

    /* AXI connectivity */
    axi_write_interface.master write_channel,
    axi_read_interface.master read_channel,

    /* Write request */
    input logic write_start_i,
    input logic [31:0] write_address_i,
    input logic [31:0] write_data_i,
    input logic [3:0] write_strobe_i,

    output logic write_done_o,
    output logic write_cts_o,

    /* Read request */
    input logic read_start_i,
    input logic read_invalid_i,
    input logic [31:0] read_address_i,

    output logic [31:0] read_data_o,
    output logic read_done_o,
    output logic read_cts_o,

    /* Transaction status */
    output axi_response_t write_response_o,
    output axi_response_t read_response_o
);

    /* Write control */
    logic write_active, write_accept;

    /* Read control */
    logic read_pending, read_cancelled, read_accept, read_complete;

//=========================================================================
//      WRITE CHANNEL
//=========================================================================

    /* Allow a new request on the same cycle the previous write completes */
    assign write_cts_o  = !write_active | write_done_o;
    assign write_accept = write_start_i & write_cts_o;

    /* Always accept write responses */
    assign write_channel.BREADY = 1'b1;

    assign write_done_o     = write_active & write_channel.BVALID;
    assign write_response_o = write_done_o ? write_channel.BRESP : OKAY;

        /* Capture write address, data and byte strobes */
        always_ff @(posedge axi_ACLK) begin
            if (write_accept) begin
                write_channel.AWADDR <= write_address_i;
                write_channel.WDATA  <= write_data_i;
                write_channel.WSTRB  <= write_strobe_i;
            end
        end


        /* Manage a single outstanding write transaction */
        always_ff @(posedge axi_ACLK `ifdef ASYNC or negedge axi_ARESETN `endif) begin
            if (!axi_ARESETN) begin
                write_active          <= 1'b0;
                write_channel.AWVALID <= 1'b0;
                write_channel.WVALID  <= 1'b0;
            end else begin

                /* Retire the completed transaction */
                if (write_done_o) begin
                    write_active <= 1'b0;
                end

                /* Address and data handshakes may occur independently */
                if (write_channel.AWREADY) begin
                    write_channel.AWVALID <= 1'b0;
                end

                if (write_channel.WREADY) begin
                    write_channel.WVALID <= 1'b0;
                end

                /* New requests take priority over transaction completion */
                if (write_accept) begin
                    write_active          <= 1'b1;
                    write_channel.AWVALID <= 1'b1;
                    write_channel.WVALID  <= 1'b1;
                end
            end
        end


//=========================================================================
//      READ CHANNEL
//=========================================================================

    /* Native request handshake */
    assign read_accept = read_start_i & read_cts_o;


    /* Capture the read address */
    always_ff @(posedge axi_ACLK) begin
        if (read_accept) begin
            read_channel.ARADDR <= read_address_i;
        end
    end


    /* Always drain AXI responses, including cancelled transactions */
    assign read_channel.RREADY = 1'b1;

    /* Suppress invalidated responses on the native interface */
    assign read_done_o     = read_complete & !read_cancelled & !read_invalid_i;
    assign read_data_o     = read_channel.RDATA;
    assign read_response_o = read_done_o ? read_channel.RRESP : OKAY;


//=========================================================================
//      PIPELINED READ
//=========================================================================

    if (PIPELINED_READ) begin : pipelined_read

        localparam int COUNT_WIDTH = $clog2(READ_DEPTH + 1);

        /* Reserved slots include pending and outstanding requests */
        logic [COUNT_WIDTH - 1:0] reserved;
        logic [COUNT_WIDTH - 1:0] next_reserved;

        logic address_slot_free, credit_available, cancel_pending;


        /* AXI address channel */
        assign read_channel.ARVALID = read_pending & !read_invalid_i & !read_cancelled;

        /* Transaction completion and pending request cancellation */
        assign read_complete  = (reserved != '0) & read_channel.RVALID;
        assign cancel_pending = read_invalid_i & read_pending;


        /* The address register can be reused after an AR handshake */
        assign address_slot_free = !read_pending | read_channel.ARREADY;

        /* A completed read immediately frees one transaction slot */
        assign credit_available = (int'(reserved) < READ_DEPTH) | read_complete;

        /* Block new requests while draining cancelled transactions */
        assign read_cts_o = address_slot_free & credit_available & !read_invalid_i & !read_cancelled;


        /*
         * Reserve one slot for each accepted request.
         * Completion and cancellation may release two slots simultaneously.
         */
        assign next_reserved = reserved
                             + COUNT_WIDTH'(read_accept)
                             - COUNT_WIDTH'(read_complete)
                             - COUNT_WIDTH'(cancel_pending);


            /* Pipeline control */
            always_ff @(posedge axi_ACLK `ifdef ASYNC or negedge axi_ARESETN `endif) begin
                if (!axi_ARESETN) begin
                    reserved       <= '0;
                    read_pending   <= 1'b0;
                    read_cancelled <= 1'b0;
                end else begin

                    reserved <= next_reserved;

                    /* Release the address register after issue or cancellation */
                    if (read_channel.ARREADY | read_invalid_i) begin
                        read_pending <= 1'b0;
                    end

                    /* A new request may replace the issued address immediately */
                    if (read_accept) begin
                        read_pending <= 1'b1;
                    end

                    /* Invalidate all outstanding reads */
                    if (read_invalid_i) begin
                        read_cancelled <= 1'b1;
                    end

                    /* Resume normal operation once the pipeline is empty */
                    if (next_reserved == '0) begin
                        read_cancelled <= 1'b0;
                    end
                end
            end


        /* Ensure the number of reserved slots never exceeds capacity */
        `ifdef SV_ASSERTION
            assert property (
                @(posedge axi_ACLK) disable iff (!axi_ARESETN)
                int'(reserved) <= READ_DEPTH
            );
        `endif


//=========================================================================
//      SERIAL READ
//=========================================================================

    end else begin : serial_read

        logic read_active, read_issued, cancel_pending;


        /* AXI address channel */
        assign read_channel.ARVALID = read_pending & !read_invalid_i;

        /* Transaction completion */
        assign read_complete = read_active & read_channel.RVALID;

        /* Only unissued requests can be discarded immediately */
        assign cancel_pending = read_invalid_i & read_active & !read_issued;

        /* Allow back-to-back reads while limiting outstanding requests to one */
        assign read_cts_o = (!read_active | read_complete | cancel_pending) & !read_invalid_i;


        /* Serial transaction control */
        always_ff @(posedge axi_ACLK `ifdef ASYNC or negedge axi_ARESETN `endif) begin
            if (!axi_ARESETN) begin
                read_active    <= 1'b0;
                read_pending   <= 1'b0;
                read_issued    <= 1'b0;
                read_cancelled <= 1'b0;
            end else begin

                /* Address accepted by the AXI slave */
                if (read_channel.ARVALID & read_channel.ARREADY) begin
                    read_pending <= 1'b0;
                    read_issued  <= 1'b1;
                end

                /* Discard pending requests and suppress outstanding responses */
                if (read_invalid_i & read_active) begin
                    read_pending   <= 1'b0;
                    read_cancelled <= 1'b1;
                end

                /* Retire completed or cancelled unissued transactions */
                if (read_complete | cancel_pending) begin
                    read_active <= 1'b0;
                    read_issued <= 1'b0;
                end

                /* New requests take priority over transaction completion */
                if (read_accept) begin
                    read_active    <= 1'b1;
                    read_pending   <= 1'b1;
                    read_issued    <= 1'b0;
                    read_cancelled <= 1'b0;
                end
            end
        end

    end

endmodule : axi_master

`endif
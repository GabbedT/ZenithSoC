`ifndef AXI_SLAVE_SV
    `define AXI_SLAVE_SV

//=============================================================================
// AXI SLAVE
//=============================================================================

/*
 * Bridges AXI transactions to the native peripheral interface.
 *
 * Write transactions use a single registered response.
 * Read transactions support either serial or pipelined operation.
 * Pipelined reads use a response FIFO to handle AXI backpressure.
 */

module axi_slave #(
    /* Inclusive slave address range */
    parameter LOW_SLAVE_ADDRESS  = 32'h0000_0000,
    parameter HIGH_SLAVE_ADDRESS = 32'hFFFF_FFFF,

    /* Read configuration */
    parameter bit PIPELINED_READ = 1'b0,
    parameter int READ_DEPTH     = 4
) (
    /* Global signals */
    input logic axi_ACLK,
    input logic axi_ARESETN,

    /* AXI connectivity */
    axi_write_interface.slave write_channel,
    axi_read_interface.slave  read_channel,

    /* Write router control */
    input  logic write_bus_taken_i,
    output logic write_match_o,
    output logic write_busy_o,

    /* Read router control */
    input  logic read_bus_taken_i,
    output logic read_match_o,
    output logic read_busy_o,

    /* Native write interface */
    input logic write_error_i,
    input logic write_done_i,
    input logic write_busy_i,
    input logic write_ready_i,

    output logic [31:0] write_address_o,
    output logic [31:0] write_data_o,
    output logic [3:0]  write_strobe_o,
    output logic        write_request_o,

    /* Native read interface */
    input logic [31:0] read_data_i,
    input logic        read_error_i,
    input logic        read_done_i,
    input logic        read_busy_i,
    input logic        read_ready_i,

    output logic [31:0] read_address_o,
    output logic        read_request_o
);

//=========================================================================
//      INTERNAL SIGNALS
//=========================================================================

    /* Address decoding */
    logic write_address_match, read_address_match;

    /* Transaction control */
    logic write_available, read_available;

    logic write_response_accepted, read_response_accepted;

    /* Last accepted read address */
    logic [31:0] accepted_read_address;


//=========================================================================
//      ADDRESS DECODING
//=========================================================================

    /* Check whether the requested address belongs to this slave. */
    assign write_address_match = (write_channel.AWADDR >= LOW_SLAVE_ADDRESS) &
                                 (write_channel.AWADDR <= HIGH_SLAVE_ADDRESS);

    assign read_address_match = (read_channel.ARADDR >= LOW_SLAVE_ADDRESS) &
                                (read_channel.ARADDR <= HIGH_SLAVE_ADDRESS);

    /* Report address matches only for valid requests. */
    assign write_match_o = write_address_match & write_channel.AWVALID;
    assign read_match_o  = read_address_match  & read_channel.ARVALID;


//=========================================================================
//      WRITE REQUEST
//=========================================================================

    /* Accept writes when both the peripheral and the bus are available. */
    assign write_available = write_ready_i & !write_busy_i & !write_bus_taken_i;

    /* Address and data channels share the same readiness signal. */
    assign write_channel.AWREADY = write_available;
    assign write_channel.WREADY  = write_available;

    /* Forward the transaction to the peripheral on a valid handshake. */
    assign write_request_o = write_channel.WVALID & write_channel.WREADY & write_match_o;

    /* Native write payload */
    assign write_address_o = write_channel.AWADDR;
    assign write_data_o    = write_channel.WDATA;
    assign write_strobe_o  = write_channel.WSTRB;

    assign write_busy_o = write_busy_i;


//=========================================================================
//      WRITE RESPONSE
//=========================================================================

    assign write_response_accepted = write_channel.BVALID & write_channel.BREADY;


    /* Hold the response until the master accepts it. */
    always_ff @(posedge axi_ACLK `ifdef ASYNC or negedge axi_ARESETN `endif) begin : write_handshake
        if (!axi_ARESETN) begin
            write_channel.BVALID <= 1'b0;
            write_channel.BRESP  <= OKAY;
        end else begin

            /* Register the peripheral response upon completion. */
            if (write_done_i) begin
                write_channel.BVALID <= 1'b1;
                write_channel.BRESP  <= write_error_i ? SLVERR : OKAY;

            end else if (write_response_accepted) begin
                write_channel.BVALID <= 1'b0;
                write_channel.BRESP  <= OKAY;
            end
        end
    end : write_handshake


//=========================================================================
//      WRITE ASSERTIONS
//=========================================================================

    `ifdef SV_ASSERTION

        /* BVALID must remain asserted while the master is stalled. */
        assert property (
            @(posedge axi_ACLK)
            (write_channel.BVALID & !write_channel.BREADY) |=>
            write_channel.BVALID
        );

    `endif


//=========================================================================
//      READ REQUEST
//=========================================================================

    /* Common availability conditions for both read configurations. */
    assign read_available = read_ready_i & !read_busy_i & !read_bus_taken_i;

    /* Forward the read request upon address acceptance. */
    assign read_request_o = read_channel.ARVALID & read_channel.ARREADY & read_match_o;

    assign read_busy_o = read_busy_i;

    /* Read response handshake */
    assign read_response_accepted = read_channel.RVALID & read_channel.RREADY;


//=========================================================================
//      READ ADDRESS REGISTER
//=========================================================================

    /*
     * Preserve the last accepted address for peripherals that decode
     * the address upon transaction completion.
     */

        always_ff @(posedge axi_ACLK) begin
            if (read_request_o) begin
                accepted_read_address <= read_channel.ARADDR;
            end
        end

    /* Bypass the address register during request acceptance. */
    assign read_address_o = read_request_o ? read_channel.ARADDR : accepted_read_address;


//=========================================================================
//      PIPELINED READ
//=========================================================================

    if (PIPELINED_READ) begin : pipelined_read

        localparam int COUNT_WIDTH   = $clog2(READ_DEPTH + 1);
        localparam int POINTER_WIDTH = (READ_DEPTH > 1) ? $clog2(READ_DEPTH) : 1;

        /*
         * Each FIFO entry stores the peripheral response.
         *
         * [32]   Error flag
         * [31:0] Read data
         */
        logic [32:0] response_memory [READ_DEPTH];

        /* Accepted requests awaiting an AXI response handshake */
        logic [COUNT_WIDTH-1:0] reserved;

        /* Completed responses currently stored in the FIFO */
        logic [COUNT_WIDTH-1:0] count;

        /* FIFO pointers */
        logic [POINTER_WIDTH-1:0] head, tail;

        /* FIFO control */
        logic fifo_empty, slot_available, push, pop;


    //=====================================================================
    //      FIFO CONTROL
    //=====================================================================

        /* Push completed responses and pop consumed responses. */
        assign push = read_done_i;
        assign pop  = read_response_accepted;

        assign fifo_empty = (count == '0);

        /*
         * Reserve a response slot before accepting each request.
         * A simultaneous pop allows immediate reuse of a reserved slot.
         */
        assign slot_available = (int'(reserved) < READ_DEPTH) | pop;

        assign read_channel.ARREADY = read_available & slot_available;


    //=====================================================================
    //      FIFO OUTPUT
    //=====================================================================

        /* Present the oldest completed response to the master. */
        assign read_channel.RVALID = !fifo_empty;
        assign read_channel.RDATA  = response_memory[head][31:0];
        assign read_channel.RRESP  = response_memory[head][32] ? SLVERR : OKAY;


    //=====================================================================
    //      FIFO MEMORY AND POINTERS
    //=====================================================================

        /*
         * Responses are stored in peripheral completion order.
         * Explicit pointer wrapping supports non-power-of-two depths.
         */

        always_ff @(posedge axi_ACLK `ifdef ASYNC or negedge axi_ARESETN `endif) begin
            if (!axi_ARESETN) begin
                head <= '0;
                tail <= '0;
            end else begin

                /* Store the completed peripheral response. */
                if (push) begin
                    response_memory[tail] <= {read_error_i, read_data_i};

                    tail <= (int'(tail) == READ_DEPTH - 1) ? '0 : tail + 1'b1;
                end

                /* Advance to the next response after an AXI handshake. */
                if (pop) begin
                    head <= (int'(head) == READ_DEPTH - 1) ? '0 : head + 1'b1;
                end
            end
        end


    //=====================================================================
    //      RESERVED SLOTS
    //=====================================================================

        /*
         * A slot is reserved when a request is accepted and released
         * when the corresponding AXI response is consumed.
         *
         * Reserved slots include both in-flight and buffered reads.
         */

        always_ff @(posedge axi_ACLK `ifdef ASYNC or negedge axi_ARESETN `endif) begin
            if (!axi_ARESETN) begin
                reserved <= '0;
            end else begin

                case ({read_request_o, pop})
                    2'b10: begin
                        reserved <= reserved + 1'b1;
                    end

                    2'b01: begin
                        reserved <= reserved - 1'b1;
                    end

                    /* No change on simultaneous acceptance and release. */
                    default: begin
                    end
                endcase
            end
        end


    //=====================================================================
    //      FIFO OCCUPANCY
    //=====================================================================

        /* Track completed responses waiting for AXI consumption. */
        always_ff @(posedge axi_ACLK `ifdef ASYNC or negedge axi_ARESETN `endif) begin
            if (!axi_ARESETN) begin
                count <= '0;
            end else begin

                case ({push, pop})
                    2'b10: begin
                        count <= count + 1'b1;
                    end

                    2'b01: begin
                        count <= count - 1'b1;
                    end

                    /* Simultaneous push and pop preserve occupancy. */
                    default: begin
                    end
                endcase
            end
        end


    //=====================================================================
    //      PIPELINE ASSERTIONS
    //=====================================================================

        `ifdef SV_ASSERTION

            /* Buffered responses cannot exceed reserved slots. */
            assert property (
                @(posedge axi_ACLK) disable iff (!axi_ARESETN)
                count <= reserved
            );

            /* Reserved slots must remain within FIFO capacity. */
            assert property (
                @(posedge axi_ACLK) disable iff (!axi_ARESETN)
                int'(reserved) <= READ_DEPTH
            );

            /* A peripheral response requires an existing reservation. */
            assert property (
                @(posedge axi_ACLK) disable iff (!axi_ARESETN)
                read_done_i |-> reserved != '0
            );

        `endif


//=========================================================================
//      SERIAL READ
//=========================================================================

    end else begin : serial_read

        /* Request acceptance is controlled by peripheral availability. */
        assign read_channel.ARREADY = read_available;


    //=====================================================================
    //      READ DATA REGISTER
    //=====================================================================

        /* Capture read data upon peripheral completion. */
        always_ff @(posedge axi_ACLK) begin : read_transaction_info
            if (read_done_i) begin
                read_channel.RDATA <= read_data_i;
            end
        end : read_transaction_info


    //=====================================================================
    //      READ RESPONSE
    //=====================================================================

        /* Hold the response until the master accepts it. */
        always_ff @(posedge axi_ACLK `ifdef ASYNC or negedge axi_ARESETN `endif) begin : read_handshake
            if (!axi_ARESETN) begin
                read_channel.RVALID <= 1'b0;
                read_channel.RRESP  <= OKAY;
            end else begin

                /* Register the peripheral response upon completion. */
                if (read_done_i) begin
                    read_channel.RVALID <= 1'b1;
                    read_channel.RRESP  <= read_error_i ? SLVERR : OKAY;

                end else if (read_response_accepted) begin
                    read_channel.RVALID <= 1'b0;
                end
            end
        end : read_handshake

    end


//=========================================================================
//      READ ASSERTIONS
//=========================================================================

    `ifdef SV_ASSERTION

        /* Keep the read response valid and stable during backpressure. */
        assert property (
            @(posedge axi_ACLK) disable iff (!axi_ARESETN)
            (read_channel.RVALID & !read_channel.RREADY) |=>
            read_channel.RVALID &
            $stable({read_channel.RDATA, read_channel.RRESP})
        );

    `endif

endmodule : axi_slave

`endif
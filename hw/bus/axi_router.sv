`ifndef AXI_ROUTER_SV
    `define AXI_ROUTER_SV

module axi_router #(
    parameter int N_SLAVE  = 2,
    parameter int N_MASTER = 2,

    parameter int LOW_SLAVE_ADDRESS  [N_SLAVE] = '{N_SLAVE{'0}},
    parameter int HIGH_SLAVE_ADDRESS [N_SLAVE] = '{N_SLAVE{'1}},

    parameter logic [N_SLAVE-1:0] PIPELINED_READ = '0,
    parameter int READ_DEPTH = 4
) (
    /* Global signals */
    input logic clk_i,
    input logic rst_n_i,

    /* Master-side interfaces */
    axi_write_interface.slave master_write_channel [N_MASTER-1:0],
    axi_read_interface.slave  master_read_channel  [N_MASTER-1:0],

    /* Slave-side interfaces */
    axi_write_interface.master slave_write_channel [N_SLAVE-1:0],
    axi_read_interface.master  slave_read_channel  [N_SLAVE-1:0]
);


    localparam int COUNT_WIDTH = $clog2(READ_DEPTH + 1);

//=========================================================================
//      MASTER-SIDE SIGNALS
//=========================================================================

    /* Write address and data */
    logic [N_MASTER-1:0][31:0] master_awaddr;
    logic [N_MASTER-1:0][31:0] master_wdata;
    logic [N_MASTER-1:0][3:0]  master_wstrb;

    /* Write control */
    logic [N_MASTER-1:0] master_wvalid;
    logic [N_MASTER-1:0] master_awready;
    logic [N_MASTER-1:0] master_bvalid;
    logic [N_MASTER-1:0] master_bready;

    /* Read address and data */
    logic [N_MASTER-1:0][31:0] master_araddr;
    logic [N_MASTER-1:0][31:0] master_rdata;

    /* Read control */
    logic [N_MASTER-1:0] master_arvalid;
    logic [N_MASTER-1:0] master_arready;
    logic [N_MASTER-1:0] master_rvalid;
    logic [N_MASTER-1:0] master_rready;

    /* Transaction responses */
    axi_response_t [N_MASTER-1:0] master_bresp;
    axi_response_t [N_MASTER-1:0] master_rresp;


//=========================================================================
//      ADDRESS DECODING AND TRANSACTION TRACKING
//=========================================================================

    /* Address decoding matrices indexed by [master][slave] */
    logic [N_MASTER-1:0][N_SLAVE-1:0] write_match;
    logic [N_MASTER-1:0][N_SLAVE-1:0] read_match;

    /* Decode error tracking */
    logic [N_MASTER-1:0] write_error;
    logic [N_MASTER-1:0] read_error;

    /* Per-master outstanding read tracking */
    logic [N_MASTER-1:0][N_SLAVE-1:0]     read_target;
    logic [N_MASTER-1:0][COUNT_WIDTH-1:0] read_count;
    logic [N_MASTER-1:0]                  read_available;


//=========================================================================
//      ARBITRATION AND ROUTING SIGNALS
//=========================================================================

    /* Arbitration matrices indexed by [slave][master] */
    logic [N_SLAVE-1:0][N_MASTER-1:0] write_request;
    logic [N_SLAVE-1:0][N_MASTER-1:0] read_request;

    logic [N_SLAVE-1:0][N_MASTER-1:0] write_grant;
    logic [N_SLAVE-1:0][N_MASTER-1:0] read_grant;

    /* Master associated with the next read response */
    logic [N_SLAVE-1:0][N_MASTER-1:0] read_owner;

    /* Write transaction control */
    logic [N_SLAVE-1:0] write_issued;
    logic [N_SLAVE-1:0] write_accept;
    logic [N_SLAVE-1:0] write_release;

    /* Read transaction control */
    logic [N_SLAVE-1:0] read_accept;
    logic [N_SLAVE-1:0] read_release;
    logic [N_SLAVE-1:0] read_pop;
    logic [N_SLAVE-1:0] read_room;


//=========================================================================
//      SLAVE-SIDE SIGNALS
//=========================================================================

    /* Write control */
    logic [N_SLAVE-1:0] slave_awready;
    logic [N_SLAVE-1:0] slave_bvalid;

    /* Read control and data */
    logic [N_SLAVE-1:0]       slave_arready;
    logic [N_SLAVE-1:0]       slave_rvalid;
    logic [N_SLAVE-1:0][31:0] slave_rdata;

    /* Transaction responses */
    axi_response_t [N_SLAVE-1:0] slave_bresp;
    axi_response_t [N_SLAVE-1:0] slave_rresp;


//=========================================================================
//      MASTER-SIDE LOGIC
//=========================================================================

    for (genvar m = 0; m < N_MASTER; m++) begin : masters

        logic write_address_error, read_address_error;

        logic read_address_accepted, read_response_accepted, read_slot_available;


    //=====================================================================
    //      MASTER INTERFACE MAPPING
    //=====================================================================

        /* Write address and data channels must be valid together */
        assign master_awaddr[m] = master_write_channel[m].AWADDR;
        assign master_wdata[m]  = master_write_channel[m].WDATA;
        assign master_wstrb[m]  = master_write_channel[m].WSTRB;

        assign master_wvalid[m] = master_write_channel[m].AWVALID & master_write_channel[m].WVALID;

        assign master_bready[m] = master_write_channel[m].BREADY;

        /* Read address and response channels */
        assign master_araddr[m]  = master_read_channel[m].ARADDR;
        assign master_arvalid[m] = master_read_channel[m].ARVALID;
        assign master_rready[m]  = master_read_channel[m].RREADY;


        /* Write handshake and response */
        assign master_write_channel[m].AWREADY = master_awready[m];
        assign master_write_channel[m].WREADY  = master_awready[m];
        assign master_write_channel[m].BVALID  = master_bvalid[m];
        assign master_write_channel[m].BRESP   = master_bresp[m];

        /* Read handshake and response */
        assign master_read_channel[m].ARREADY = master_arready[m];
        assign master_read_channel[m].RVALID  = master_rvalid[m];
        assign master_read_channel[m].RRESP   = master_rresp[m];
        assign master_read_channel[m].RDATA   = master_rdata[m];


    //=====================================================================
    //      ADDRESS DECODING
    //=====================================================================

        /* Unmapped addresses generate a local DECERR response */
        assign write_address_error = (write_match[m] == '0);
        assign read_address_error  = (read_match[m]  == '0);

        /* Read transaction handshakes */
        assign read_address_accepted  = master_arvalid[m] & master_arready[m];
        assign read_response_accepted = master_rvalid[m]  & master_rready[m];


        /*
         * A master may switch slave when no reads are outstanding
         * or when its last outstanding response is being consumed.
         */
        assign read_available[m] = (read_count[m] == '0) | ((read_count[m] == 1) & read_response_accepted);

        /* Reuse a transaction slot immediately after completion */
        assign read_slot_available = (int'(read_count[m]) < READ_DEPTH) | read_response_accepted;


        for (genvar s = 0; s < N_SLAVE; s++) begin : decode
            logic read_target_allowed;

            /* Inclusive slave address ranges */
            assign write_match[m][s] = (master_awaddr[m] >= $unsigned(LOW_SLAVE_ADDRESS[s])) &
                                       (master_awaddr[m] <= $unsigned(HIGH_SLAVE_ADDRESS[s]));

            assign read_match[m][s] = (master_araddr[m] >= $unsigned(LOW_SLAVE_ADDRESS[s])) &
                                      (master_araddr[m] <= $unsigned(HIGH_SLAVE_ADDRESS[s]));


            /* Forward valid write requests to the matching slave */
            assign write_request[s][m] = master_wvalid[m] & write_match[m][s] & !write_error[m];

            /* Outstanding reads must target the same slave */
            assign read_target_allowed = read_available[m] | read_target[m][s];

            assign read_request[s][m] = master_arvalid[m] & read_match[m][s] & !read_error[m] &
                                        read_target_allowed & read_slot_available;
        end


    //=====================================================================
    //      MASTER RESPONSE ROUTING
    //=====================================================================

        always_comb begin
            /* Accept unmapped requests locally */
            master_awready[m] = write_address_error & !write_error[m];
            master_arready[m] = read_address_error & !read_error[m] & read_available[m];

            /* Default response for unmapped addresses */
            master_bvalid[m] = write_error[m];
            master_rvalid[m] = read_error[m];

            master_bresp[m] = write_error[m] ? DECERR : OKAY;
            master_rresp[m] = read_error[m]  ? DECERR : OKAY;

            master_rdata[m] = '0;


            for (int s = 0; s < N_SLAVE; s++) begin
                /* Forward slave readiness to the granted master */
                master_awready[m] |= write_grant[s][m] & !write_issued[s] & slave_awready[s];
                master_arready[m] |= read_grant[s][m] & read_request[s][m] & read_room[s] & slave_arready[s];

                /* Write ownership is retained until the B handshake */
                if (write_grant[s][m] & write_issued[s]) begin
                    master_bvalid[m] |= slave_bvalid[s];
                    master_bresp[m]   = slave_bresp[s];
                end

                /* Read ownership is determined by the FIFO head */
                if (read_owner[s][m]) begin
                    master_rvalid[m] |= slave_rvalid[s];
                    master_rresp[m]   = slave_rresp[s];
                    master_rdata[m]   = slave_rdata[s];
                end
            end
        end


    //=====================================================================
    //      DECODE ERROR AND OUTSTANDING READ TRACKING
    //=====================================================================

        always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
            if (!rst_n_i) begin
                write_error[m] <= 1'b0;
                read_error[m]  <= 1'b0;
                read_count[m]  <= '0;
                read_target[m] <= '0;
            end else begin

                /* Hold the write error until the response is consumed */
                if (master_bvalid[m] & master_bready[m]) begin
                    write_error[m] <= 1'b0;
                end

                if (master_wvalid[m] & master_awready[m] & write_address_error) begin
                    write_error[m] <= 1'b1;
                end


                /* Hold the read error until the response is consumed */
                if (read_response_accepted) begin
                    read_error[m] <= 1'b0;
                end

                /* Track the slave associated with outstanding reads */
                if (read_address_accepted) begin
                    read_target[m] <= read_match[m];

                    if (read_address_error) begin
                        read_error[m] <= 1'b1;
                    end
                end


                /* Simultaneous request and response leave the count unchanged */
                case ({read_address_accepted, read_response_accepted})
                    2'b10: begin
                        read_count[m] <= read_count[m] + 1'b1;
                    end

                    2'b01: begin
                        read_count[m] <= read_count[m] - 1'b1;
                    end

                    default: begin
                    end
                endcase
            end
        end


    //=====================================================================
    //      MASTER ASSERTIONS
    //=====================================================================

        `ifdef SV_ASSERTION

            /* Each address must match at most one slave */
            assert property (
                @(posedge clk_i) disable iff (!rst_n_i)
                master_wvalid[m] |-> $onehot0(write_match[m])
            );

            assert property (
                @(posedge clk_i) disable iff (!rst_n_i)
                master_arvalid[m] |-> $onehot0(read_match[m])
            );

            /* Outstanding reads must remain within the configured depth */
            assert property (
                @(posedge clk_i) disable iff (!rst_n_i)
                int'(read_count[m]) <= READ_DEPTH
            );

        `endif

    end


//=========================================================================
//      SLAVE-SIDE LOGIC
//=========================================================================

    for (genvar s = 0; s < N_SLAVE; s++) begin : slaves

        /*
         * Serial slaves require a single ownership entry.
         * Pipelined slaves can track up to READ_DEPTH outstanding reads.
         */
        localparam int OWNER_DEPTH       = PIPELINED_READ[s] ? READ_DEPTH : 1;
        localparam int OWNER_COUNT_WIDTH = $clog2(OWNER_DEPTH + 1);
        localparam int POINTER_WIDTH     = (OWNER_DEPTH > 1) ? $clog2(OWNER_DEPTH) : 1;

        /* Selected master address and data */
        logic [31:0] awaddr, araddr, wdata;
        logic [3:0]  wstrb;

        /* Arbitration control */
        logic write_request_valid, read_request_valid, read_grant_active;

        /* Read ownership FIFO */
        logic [N_MASTER-1:0] owner_memory [OWNER_DEPTH];

        logic [POINTER_WIDTH-1:0] head, tail;
        logic [OWNER_COUNT_WIDTH-1:0] count;

        logic fifo_empty, fifo_has_space;


    //=====================================================================
    //      WRITE ARBITRATION
    //=====================================================================

        axi_arbiter #(N_MASTER) write_arbiter (
            .clk_i   ( clk_i   ),
            .rst_n_i ( rst_n_i ),

            .request_i ( write_request[s] ),
            .release_i ( write_release[s] ),

            .grant_o ( write_grant[s] )
        );


    //=====================================================================
    //      READ ARBITRATION
    //=====================================================================

        axi_arbiter #(N_MASTER) read_arbiter (
            .clk_i   ( clk_i   ),
            .rst_n_i ( rst_n_i ),

            .request_i ( read_request[s] ),
            .release_i ( read_release[s] ),

            .grant_o ( read_grant[s] )
        );


    //=====================================================================
    //      MASTER SELECTION
    //=====================================================================

        /* One-hot multiplexers select the granted master's payload */
        always_comb begin
            awaddr = '0;
            wdata  = '0;
            wstrb  = '0;
            araddr = '0;

            for (int m = 0; m < N_MASTER; m++) begin
                /* Write payload */
                awaddr |= master_awaddr[m] & {32{write_grant[s][m]}};
                wdata  |= master_wdata[m]  & {32{write_grant[s][m]}};
                wstrb  |= master_wstrb[m]  & {4{write_grant[s][m]}};

                /* Read payload */
                araddr |= master_araddr[m] & {32{read_grant[s][m]}};
            end
        end


    //=====================================================================
    //      SLAVE WRITE CHANNEL
    //=====================================================================

        /* Forward the selected write payload */
        assign slave_write_channel[s].AWADDR = awaddr;
        assign slave_write_channel[s].WDATA  = wdata;
        assign slave_write_channel[s].WSTRB  = wstrb;

        /* The granted master must still hold a valid request */
        assign write_request_valid = |(write_grant[s] & write_request[s]);

        /* Issue address and data together */
        assign slave_write_channel[s].AWVALID = write_request_valid & !write_issued[s];
        assign slave_write_channel[s].WVALID = slave_write_channel[s].AWVALID;


        /* Forward response readiness from the owning master */
        assign slave_write_channel[s].BREADY = (|(write_grant[s] & master_bready)) & write_issued[s];

        /* Both write channels must be ready simultaneously */
        assign slave_awready[s] = slave_write_channel[s].AWREADY & slave_write_channel[s].WREADY;

        assign slave_bvalid[s] = slave_write_channel[s].BVALID;
        assign slave_bresp[s]  = slave_write_channel[s].BRESP;


        /* Retain the write grant until the response is consumed */
        assign write_accept[s]  = slave_write_channel[s].AWVALID & slave_awready[s];
        assign write_release[s] = slave_bvalid[s] & slave_write_channel[s].BREADY;


    //=====================================================================
    //      SLAVE READ CHANNEL
    //=====================================================================

        /* FIFO status */
        assign fifo_empty     = (count == '0);
        assign fifo_has_space = (int'(count) < OWNER_DEPTH);

        /* The oldest outstanding request owns the next response */
        assign read_owner[s] = fifo_empty ? '0 : owner_memory[head];

        /* A simultaneous pop allows a new request even when full */
        assign read_room[s] = fifo_has_space | read_pop[s];


        /* Read arbitration status */
        assign read_request_valid = |(read_grant[s] & read_request[s]);
        assign read_grant_active  = (read_grant[s] != '0);

        /* Forward the selected read address */
        assign slave_read_channel[s].ARADDR = araddr;
        assign slave_read_channel[s].ARVALID = read_request_valid & read_room[s];

        /* Only the response owner controls RREADY */
        assign slave_read_channel[s].RREADY = |(read_owner[s] & master_rready);


        /* Slave response mapping */
        assign slave_arready[s] = slave_read_channel[s].ARREADY;
        assign slave_rvalid[s]  = slave_read_channel[s].RVALID;
        assign slave_rresp[s]   = slave_read_channel[s].RRESP;
        assign slave_rdata[s]   = slave_read_channel[s].RDATA;


        /* Push on address acceptance and pop on response acceptance */
        assign read_accept[s] = slave_read_channel[s].ARVALID & slave_arready[s];
        assign read_pop[s]    = slave_rvalid[s] & slave_read_channel[s].RREADY;

        /* Release arbitration after acceptance or request withdrawal */
        assign read_release[s] = read_accept[s] | (read_grant_active & !read_request_valid);


    //=====================================================================
    //      WRITE TRANSACTION TRACKING
    //=====================================================================

        always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
            if (!rst_n_i) begin
                write_issued[s] <= 1'b0;
            end else begin

                /* Clear ownership after the write response handshake */
                if (write_release[s]) begin
                    write_issued[s] <= 1'b0;
                end

                /* Prevent repeated issue while waiting for the response */
                if (write_accept[s]) begin
                    write_issued[s] <= 1'b1;
                end
            end
        end


    //=====================================================================
    //      READ OWNERSHIP FIFO
    //=====================================================================

        /*
         * Store the one-hot master grant for each accepted read.
         * Slaves must return responses in request order.
         *
         * Explicit pointer wrapping supports non-power-of-two depths.
         */

        always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
            if (!rst_n_i) begin
                head  <= '0;
                tail  <= '0;
                count <= '0;
            end else begin

                /* Push the requesting master into the FIFO */
                if (read_accept[s]) begin
                    owner_memory[tail] <= read_grant[s];

                    tail <= (int'(tail) == OWNER_DEPTH - 1) ? '0 : tail + 1'b1;
                end


                /* Remove the owner of the completed read */
                if (read_pop[s]) begin
                    head <= (int'(head) == OWNER_DEPTH - 1) ? '0 : head + 1'b1;
                end


                /* Simultaneous push and pop preserve FIFO occupancy */
                case ({read_accept[s], read_pop[s]})
                    2'b10: begin
                        count <= count + 1'b1;
                    end

                    2'b01: begin
                        count <= count - 1'b1;
                    end

                    default: begin
                    end
                endcase
            end
        end


    //=====================================================================
    //      SLAVE ASSERTIONS
    //=====================================================================

        `ifdef SV_ASSERTION

            /* Prevent ownership FIFO overflow */
            assert property (
                @(posedge clk_i) disable iff (!rst_n_i)
                int'(count) <= OWNER_DEPTH
            );

            /* Every read response must have a corresponding owner */
            assert property (
                @(posedge clk_i) disable iff (!rst_n_i)
                slave_rvalid[s] |-> count != '0
            );

        `endif

    end

endmodule : axi_router

`endif
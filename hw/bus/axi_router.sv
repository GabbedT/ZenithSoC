`ifndef AXI_ROUTER_SV
`define AXI_ROUTER_SV

/* Single-beat fabric: one outstanding transaction per direction, independent
 * round-robin grants, and ownership held until the response handshake. */
module axi_router #(
    parameter int N_SLAVE = 2,
    parameter int N_MASTER = 2,
    parameter int LOW_SLAVE_ADDRESS [N_SLAVE] = '{N_SLAVE{'0}},
    parameter int HIGH_SLAVE_ADDRESS [N_SLAVE] = '{N_SLAVE{'1}}
) (
    input logic clk_i,
    input logic rst_n_i,

    axi_write_interface.slave master_write_channel [N_MASTER-1:0],
    axi_read_interface.slave master_read_channel [N_MASTER-1:0],

    axi_write_interface.master slave_write_channel [N_SLAVE-1:0],
    axi_read_interface.master slave_read_channel [N_SLAVE-1:0]
);

    logic [N_MASTER-1:0] write_request, read_request, write_grant, read_grant;
    logic [N_MASTER-1:0][31:0] master_awaddr, master_wdata, master_araddr;
    logic [N_MASTER-1:0][3:0] master_wstrb;
    logic [N_MASTER-1:0] master_bready, master_rready;

    logic [N_SLAVE-1:0] write_match, read_match, write_target, read_target;
    logic [N_SLAVE-1:0] slave_awready, slave_wready, slave_bvalid;
    logic [N_SLAVE-1:0] slave_arready, slave_rvalid;
    logic [N_SLAVE-1:0][31:0] slave_rdata;
    axi_response_t [N_SLAVE-1:0] slave_bresp, slave_rresp;

    logic [31:0] awaddr, wdata, araddr, rdata;
    logic [3:0] wstrb;
    logic awvalid, arvalid, write_ready, read_ready, bvalid, rvalid, bready, rready;
    logic write_issued, read_issued, write_decode_error, read_decode_error;
    logic write_accept, read_accept, write_release, read_release;
    axi_response_t bresp, rresp;

    axi_arbiter #(N_MASTER) write_arbiter (
        .clk_i     ( clk_i         ), 
        .rst_n_i   ( rst_n_i       ), 
        .request_i ( write_request ),
        .release_i ( write_release ), 
        .grant_o   ( write_grant   )
    );
    axi_arbiter #(N_MASTER) read_arbiter (
        .clk_i     ( clk_i        ), 
        .rst_n_i   ( rst_n_i      ), 
        .request_i ( read_request ),
        .release_i ( read_release ), 
        .grant_o   ( read_grant   )
    );

    for (genvar m = 0; m < N_MASTER; m++) begin : masters
        // The native master adapter presents address and write data together.
        assign write_request[m] = master_write_channel[m].AWVALID & master_write_channel[m].WVALID;
        assign read_request[m] = master_read_channel[m].ARVALID;

        assign master_awaddr[m] = master_write_channel[m].AWADDR;
        assign master_wdata[m] = master_write_channel[m].WDATA;
        assign master_wstrb[m] = master_write_channel[m].WSTRB;
        assign master_araddr[m] = master_read_channel[m].ARADDR;
        assign master_bready[m] = master_write_channel[m].BREADY;
        assign master_rready[m] = master_read_channel[m].RREADY;

        assign master_write_channel[m].AWREADY = write_grant[m] & write_ready & !write_issued & rst_n_i;
        assign master_write_channel[m].WREADY = write_grant[m] & write_ready & !write_issued & rst_n_i;
        assign master_write_channel[m].BVALID = write_grant[m] & bvalid & rst_n_i;
        assign master_write_channel[m].BRESP = bresp;

        assign master_read_channel[m].ARREADY = read_grant[m] & read_ready & !read_issued & rst_n_i;
        assign master_read_channel[m].RVALID = read_grant[m] & rvalid & rst_n_i;
        assign master_read_channel[m].RRESP = rresp;
        assign master_read_channel[m].RDATA = rdata;
    end

    always_comb begin
        /* Default Values */
        awaddr = '0;
        wdata = '0;
        wstrb = '0;
        araddr = '0;

        for (int m = 0; m < N_MASTER; m++) begin
            awaddr |= master_awaddr[m] & {32{write_grant[m]}};
            wdata  |= master_wdata[m]  & {32{write_grant[m]}};
            wstrb  |= master_wstrb[m]  & {4{write_grant[m]}};
            araddr |= master_araddr[m] & {32{read_grant[m]}};
        end
    end


    assign awvalid = |(write_grant & write_request) & !write_issued & rst_n_i;
    assign arvalid = |(read_grant & read_request) & !read_issued & rst_n_i;
    assign bready = |(write_grant & master_bready);
    assign rready = |(read_grant & master_rready);

    for (genvar s = 0; s < N_SLAVE; s++) begin : slaves
        assign write_match[s] = awaddr >= $unsigned(LOW_SLAVE_ADDRESS[s]) & awaddr <= $unsigned(HIGH_SLAVE_ADDRESS[s]);
        assign read_match[s] = araddr >= $unsigned(LOW_SLAVE_ADDRESS[s]) & araddr <= $unsigned(HIGH_SLAVE_ADDRESS[s]);

        /* AXI Out */
        assign slave_write_channel[s].AWADDR = awaddr;
        assign slave_write_channel[s].WDATA = wdata;
        assign slave_write_channel[s].WSTRB = wstrb;
        assign slave_write_channel[s].AWVALID = awvalid & write_match[s];
        assign slave_write_channel[s].WVALID = awvalid & write_match[s];
        assign slave_write_channel[s].BREADY = bready & write_issued & write_target[s];

        assign slave_read_channel[s].ARADDR = araddr;
        assign slave_read_channel[s].ARVALID = arvalid & read_match[s];
        assign slave_read_channel[s].RREADY = rready & read_issued & read_target[s];

        /* AXI In */
        assign slave_awready[s] = slave_write_channel[s].AWREADY;
        assign slave_wready[s] = slave_write_channel[s].WREADY;
        assign slave_bvalid[s] = slave_write_channel[s].BVALID;
        assign slave_bresp[s] = slave_write_channel[s].BRESP;
        assign slave_arready[s] = slave_read_channel[s].ARREADY;
        assign slave_rvalid[s] = slave_read_channel[s].RVALID;
        assign slave_rresp[s] = slave_read_channel[s].RRESP;
        assign slave_rdata[s] = slave_read_channel[s].RDATA;
    end

    /* Unmapped requests handshake locally, then receive one DECERR response */
    assign write_ready = (write_match == '0) | (|(write_match & slave_awready & slave_wready));
    assign read_ready = (read_match == '0) | (|(read_match & slave_arready));

    assign write_accept = awvalid & write_ready;
    assign read_accept = arvalid & read_ready;

    assign bvalid = write_issued & (write_decode_error | (|(write_target & slave_bvalid)));
    assign rvalid = read_issued & (read_decode_error | (|(read_target & slave_rvalid)));

    assign write_release = bvalid & bready;
    assign read_release = (rvalid & rready) | (!read_issued & read_grant != '0 & !(|(read_grant & read_request)));

    always_comb begin
        /* Default Values */
        bresp = write_decode_error ? DECERR : OKAY;
        rresp = read_decode_error ? DECERR : OKAY;
        rdata = '0;

        for (int s = 0; s < N_SLAVE; s++) begin
            if (write_target[s]) begin
                bresp = slave_bresp[s];
            end

            if (read_target[s]) begin
                rresp = slave_rresp[s];
            end

            rdata |= slave_rdata[s] & {32{read_target[s]}};
        end
    end

    always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
        if (!rst_n_i) begin
            write_issued <= 1'b0;
            read_issued <= 1'b0;
            write_target <= '0;
            read_target <= '0;
            write_decode_error <= 1'b0;
            read_decode_error <= 1'b0;
        end else begin
            if (write_release) write_issued <= 1'b0;

            if (read_release) read_issued <= 1'b0;

            if (write_accept) begin
                write_issued <= 1'b1;
                write_target <= write_match;
                write_decode_error <= (write_match == '0);
            end

            if (read_accept) begin
                read_issued <= 1'b1;
                read_target <= read_match;
                read_decode_error <= (read_match == '0);
            end
        end
    end

    `ifdef SV_ASSERTION
        assert property (@(posedge clk_i) disable iff (!rst_n_i) awvalid |-> $onehot0(write_match));
        assert property (@(posedge clk_i) disable iff (!rst_n_i) arvalid |-> $onehot0(read_match));
    `endif
    
endmodule : axi_router

`endif

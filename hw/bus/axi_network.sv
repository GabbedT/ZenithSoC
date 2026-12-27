`ifndef AXI_NETWORK_SV
    `define AXI_NETWORK_SV

module axi_network #(
    /* Number of masters and slaves */
    parameter AXI_SLAVE_NUMBER = 2,

    /* Slave's address boundaries */
    parameter int LOW_SLAVE_ADDRESS [AXI_SLAVE_NUMBER] = '{AXI_SLAVE_NUMBER{'0}},
    parameter int HIGH_SLAVE_ADDRESS [AXI_SLAVE_NUMBER] = '{AXI_SLAVE_NUMBER{'1}},
    parameter int AXI_MASTER_NUMBER = 2,
    parameter logic [AXI_MASTER_NUMBER-1:0] PIPELINED_READ_MASTERS = '0,
    parameter logic [AXI_SLAVE_NUMBER-1:0] PIPELINED_READ_SLAVES = '0,
    parameter int READ_DEPTH = 4
) (
    /* Global signals */
    input logic axi_ACLK,
    input logic axi_ARESETN,
    output logic [AXI_MASTER_NUMBER - 1:0] axi_write_error_o,
    output logic [AXI_MASTER_NUMBER - 1:0] axi_read_error_o,

    /* Master write interface */
    input logic [AXI_MASTER_NUMBER - 1:0] write_start_i,
    input logic [AXI_MASTER_NUMBER - 1:0][31:0] write_address_i,
    input logic [AXI_MASTER_NUMBER - 1:0][31:0] write_data_i,
    input logic [AXI_MASTER_NUMBER - 1:0][3:0] write_strobe_i,
    output logic [AXI_MASTER_NUMBER - 1:0] write_done_o,
    output logic [AXI_MASTER_NUMBER - 1:0] write_cts_o,

    /* Master read interface */
    input logic [AXI_MASTER_NUMBER - 1:0] read_start_i,
    input logic [AXI_MASTER_NUMBER - 1:0] read_invalid_i,
    input logic [AXI_MASTER_NUMBER - 1:0][31:0] read_address_i,
    output logic [AXI_MASTER_NUMBER - 1:0][31:0] read_data_o,
    output logic [AXI_MASTER_NUMBER - 1:0] read_done_o,
    output logic [AXI_MASTER_NUMBER - 1:0] read_cts_o,


    /* Slave write interface */
    input logic [AXI_SLAVE_NUMBER - 1:0] write_error_i,
    input logic [AXI_SLAVE_NUMBER - 1:0] write_done_i,
    input logic [AXI_SLAVE_NUMBER - 1:0] write_busy_i,
    input logic [AXI_SLAVE_NUMBER - 1:0] write_ready_i,
    output logic [AXI_SLAVE_NUMBER - 1:0][31:0] write_address_o,
    output logic [AXI_SLAVE_NUMBER - 1:0][31:0] write_data_o,
    output logic [AXI_SLAVE_NUMBER - 1:0][3:0] write_strobe_o,
    output logic [AXI_SLAVE_NUMBER - 1:0] write_request_o,

    /* Slave read interface */
    input logic [AXI_SLAVE_NUMBER - 1:0][31:0] read_data_i,
    input logic [AXI_SLAVE_NUMBER - 1:0] read_error_i,
    input logic [AXI_SLAVE_NUMBER - 1:0] read_done_i,
    input logic [AXI_SLAVE_NUMBER - 1:0] read_busy_i,
    input logic [AXI_SLAVE_NUMBER - 1:0] read_ready_i,
    output logic [AXI_SLAVE_NUMBER - 1:0][31:0] read_address_o,
    output logic [AXI_SLAVE_NUMBER - 1:0] read_request_o
);

//====================================================================================
//      AXI MASTER INTERFACE LOGIC
//====================================================================================

    axi_write_interface axi_master_write_channel[AXI_MASTER_NUMBER - 1:0]();
    axi_read_interface axi_master_read_channel[AXI_MASTER_NUMBER - 1:0]();
    axi_response_t [AXI_MASTER_NUMBER - 1:0] write_response, read_response;

    for (genvar m = 0; m < AXI_MASTER_NUMBER; m++) begin : masters
        axi_master #(
            .PIPELINED_READ ( PIPELINED_READ_MASTERS[m] ),
            .READ_DEPTH     ( READ_DEPTH                )
        ) endpoint (
            .axi_ACLK    ( axi_ACLK    ),
            .axi_ARESETN ( axi_ARESETN ),

            .write_channel ( axi_master_write_channel[m] ),
            .read_channel  ( axi_master_read_channel[m]  ),

            .write_start_i    (write_start_i[m]   ),
            .write_address_i  (write_address_i[m] ),
            .write_data_i     (write_data_i[m]    ),
            .write_strobe_i   (write_strobe_i[m]  ),
            .write_done_o     (write_done_o[m]    ),
            .write_cts_o      (write_cts_o[m]     ),
            .write_response_o (write_response[m]  ),

            .read_start_i    ( read_start_i[m]   ),
            .read_invalid_i  ( read_invalid_i[m] ),
            .read_address_i  ( read_address_i[m] ),
            .read_data_o     ( read_data_o[m]    ),
            .read_done_o     ( read_done_o[m]    ),
            .read_cts_o      ( read_cts_o[m]     ),
            .read_response_o ( read_response[m]  )
        );

        assign axi_write_error_o[m] = write_done_o[m] & write_response[m][1];
        assign axi_read_error_o[m] = read_done_o[m] & read_response[m][1];
    end

//====================================================================================
//      AXI SLAVE INTERFACE LOGIC
//====================================================================================

    /* AXI Interconnection */
    axi_write_interface axi_slave_write_channel[AXI_SLAVE_NUMBER - 1:0]();
    axi_read_interface axi_slave_read_channel[AXI_SLAVE_NUMBER - 1:0]();
    

    genvar i; generate

        for (i = 0; i < AXI_SLAVE_NUMBER; ++i) begin 
            axi_slave #(
                .LOW_SLAVE_ADDRESS  ( LOW_SLAVE_ADDRESS[i]     ),
                .HIGH_SLAVE_ADDRESS ( HIGH_SLAVE_ADDRESS[i]    ),
                .PIPELINED_READ     ( PIPELINED_READ_SLAVES[i] ),
                .READ_DEPTH         ( READ_DEPTH               )
            ) axi_slave_interface (
                .axi_ACLK    ( axi_ACLK    ), 
                .axi_ARESETN ( axi_ARESETN ), 

                .write_channel ( axi_slave_write_channel[i] ),
                .read_channel  ( axi_slave_read_channel[i]  ),

                .write_bus_taken_i ( 1'b0 ),
                .write_match_o     (      ),
                .write_busy_o      (      ),
                .read_bus_taken_i  ( 1'b0 ),
                .read_match_o      (      ),
                .read_busy_o       (      ),

                .write_error_i   ( write_error_i[i]   ),
                .write_done_i    ( write_done_i[i]    ),
                .write_busy_i    ( write_busy_i[i]    ),
                .write_ready_i   ( write_ready_i[i]   ),
                .write_address_o ( write_address_o[i] ),
                .write_data_o    ( write_data_o[i]    ),
                .write_strobe_o  ( write_strobe_o[i]  ),
                .write_request_o ( write_request_o[i] ), 

                .read_data_i    ( read_data_i[i]    ),
                .read_error_i   ( read_error_i[i]   ),
                .read_done_i    ( read_done_i[i]    ),
                .read_busy_i    ( read_busy_i[i]    ),
                .read_ready_i   ( read_ready_i[i]   ),
                .read_address_o ( read_address_o[i] ),
                .read_request_o ( read_request_o[i] )
            );
        end

    endgenerate


//====================================================================================
//      AXI ROUTER LOGIC
//====================================================================================

    axi_router #(
        .N_SLAVE  ( AXI_SLAVE_NUMBER  ),
        .N_MASTER ( AXI_MASTER_NUMBER ),
        .PIPELINED_READ ( PIPELINED_READ_SLAVES ),
        .READ_DEPTH ( READ_DEPTH ),
        
        .LOW_SLAVE_ADDRESS  ( LOW_SLAVE_ADDRESS  ),
        .HIGH_SLAVE_ADDRESS ( HIGH_SLAVE_ADDRESS )
    ) router (
        .clk_i   ( axi_ACLK    ),
        .rst_n_i ( axi_ARESETN ),

        .master_write_channel ( axi_master_write_channel ),
        .master_read_channel  ( axi_master_read_channel  ),

        .slave_write_channel ( axi_slave_write_channel ),
        .slave_read_channel  ( axi_slave_read_channel  )
    );

endmodule : axi_network

`endif

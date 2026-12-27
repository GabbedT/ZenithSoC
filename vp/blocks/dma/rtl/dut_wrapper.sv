`timescale 1ns/1ns

module dut_wrapper (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        write_i,
    input  logic [31:0] write_address_i,
    input  logic [31:0] write_data_i,
    input  logic [3:0]  write_strobe_i,
    output logic        write_done_o,
    output logic        write_error_o,

    input  logic        read_i,
    input  logic [31:0] read_address_i,
    output logic [31:0] read_data_o,
    output logic        read_done_o,
    output logic        read_error_o,

    output logic        interrupt_o
);

//====================================================================================
//      CPU inspection windows
//====================================================================================

    /* Spike owns its DDR address space, so expose the simulated memories
     * at offsets 0x1000 and 0x2000 from the DMA register base */
    logic [31:0] ram [64];
    logic [127:0] dram [16];
    logic [31:0] register_data;
    logic register_write, register_read;
    logic register_write_error, register_read_error;
    logic [31:0] requests, rejected;
    logic four_pending;

    assign register_write = write_i && write_address_i < 8;
    assign register_read = read_i && read_address_i < 8;
    assign write_done_o = write_i;
    assign read_done_o = read_i;
    assign write_error_o = register_write_error;
    assign read_error_o = register_read_error;
    assign interrupt_o = 1'b0;

    always_comb begin
        case (read_address_i[11:10])
            1: read_data_o = ram[read_address_i[5:0]];
            2: read_data_o = dram[read_address_i[5:2]][read_address_i[1:0] * 32 +: 32];
            default: begin
                case (read_address_i)
                    8: read_data_o = requests;
                    9: read_data_o = rejected;
                    10: read_data_o = 32'(four_pending);
                    default: read_data_o = register_data;
                endcase
            end
        endcase
    end

//====================================================================================
//      AXI and DDR responses
//====================================================================================

    logic read_request, write_request, ready;
    logic [31:0] read_address, write_address, write_data;
    logic [3:0] write_strobe;
    logic write_done, write_error;
    dev2ddr_interface ddr();

    /* Periodic stalls and five cycles of read latency allow four outstanding
     * AXI reads, including younger responses after a fault */
    logic [2:0] phase;
    localparam int LATENCY = 5;
    logic [LATENCY - 1:0] valid, failed;
    logic [31:0] response [LATENCY];

    assign ready = phase != 0;
    assign ddr.ready = phase[1];

    logic accept_read, accept_write, accept_ddr;
    assign accept_read = read_request && ready;
    assign accept_write = write_request && ready;
    assign accept_ddr = ddr.trx_req && ddr.ready;

    /* Only the first 256 bytes of each bus are backed by memory */
    logic read_mapped, write_mapped, ddr_mapped;
    assign read_mapped = read_address[31:8] == NCMEM_BASE_ADDRESS[31:8];
    assign write_mapped = write_address[31:8] == NCMEM_BASE_ADDRESS[31:8];
    assign ddr_mapped = ddr.trx_addr[26:8] == 0;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            phase <= '0;
            requests <= '0;
            rejected <= '0;
            four_pending <= 0;
            valid <= '0;
            write_done <= 0;
            ddr.read_valid <= 0;
            ddr.write_valid <= 0;
        end else begin
            phase <= phase + 1;
            requests <= requests + 32'(accept_read) + 32'(accept_write) + 32'(accept_ddr);
            if (register_write_error || register_read_error) begin
                rejected <= rejected + 1;
            end

            /* Firmware polling can miss a premature completion by several cycles */
            if (!dut.busy && (|valid || write_done || ddr.read_valid || ddr.write_valid)) begin
                $fatal(1, "DMA released ownership with outstanding responses");
            end
            if ($countones(valid) == 4) begin
                four_pending <= 1;
            end

            valid <= {valid[LATENCY - 2:0], accept_read};
            failed <= {failed[LATENCY - 2:0], !read_mapped};
            response[0] <= ram[read_address[7:2]];
            for (int i = 1; i < LATENCY; ++i) begin
                response[i] <= response[i - 1];
            end

            write_done <= accept_write;
            write_error <= !write_mapped;
            ddr.read_valid <= accept_ddr && !ddr.trx_type;
            ddr.write_valid <= accept_ddr && ddr.trx_type;
            ddr.read_error <= !ddr_mapped;
            ddr.write_error <= !ddr_mapped;
            ddr.rdata <= dram[ddr.trx_addr[7:4]];
        end
    end

    always_ff @(posedge clk) begin
        for (int lane = 0; lane < 4; ++lane) begin
            if (accept_write && write_mapped && write_strobe[lane]) begin
                ram[write_address[7:2]][lane * 8 +: 8] <= write_data[lane * 8 +: 8];
            end
        end

        if (accept_ddr && ddr.trx_type && ddr_mapped) begin
            for (int lane = 0; lane < 16; ++lane) begin
                if (ddr.wstrobe[lane]) begin
                    dram[ddr.trx_addr[7:4]][lane * 8 +: 8] <= ddr.wdata[lane * 8 +: 8];
                end
            end
        end

        /* Firmware initializes memory with full-word stores while idle */
        if (write_i) begin
            case (write_address_i[11:10])
                1: ram[write_address_i[5:0]] <= write_data_i;
                2: dram[write_address_i[5:2]][write_address_i[1:0] * 32 +: 32] <= write_data_i;
                default: begin end
            endcase
        end
    end

//====================================================================================
//      DMA under test
//====================================================================================

    dma dut (
        .clk_i   ( clk   ),
        .rst_n_i ( rst_n ),

        .write_i         ( register_write       ),
        .write_address_i ( write_address_i[2:0] ),
        .write_data_i    ( write_data_i         ),
        .write_strobe_i  ( write_strobe_i       ),
        .write_error_o   ( register_write_error ),
        .write_done_o    (                      ),

        .read_i         ( register_read       ),
        .read_address_i ( read_address_i[2:0] ),
        .read_data_o    ( register_data       ),
        .read_error_o   ( register_read_error ),
        .read_done_o    (                     ),

        .axi_write_request_o ( write_request ),
        .axi_write_address_o ( write_address ),
        .axi_write_data_o    ( write_data    ),
        .axi_write_strobe_o  ( write_strobe  ),
        .axi_write_ready_i   ( ready         ),
        .axi_write_done_i    ( write_done    ),
        .axi_write_error_i   ( write_error   ),

        .axi_read_request_o ( read_request          ),
        .axi_read_address_o ( read_address          ),
        .axi_read_ready_i   ( ready                 ),
        .axi_read_done_i    ( valid[LATENCY - 1]    ),
        .axi_read_error_i   ( failed[LATENCY - 1]   ),
        .axi_read_data_i    ( response[LATENCY - 1] ),

        .ddr_channel ( ddr )
    );

endmodule

`ifndef AXI_ARBITER_SV
    `define AXI_ARBITER_SV

module axi_arbiter #(
    parameter int N_MASTER = 2
) (
    input logic clk_i,
    input logic rst_n_i,
    input logic [N_MASTER-1:0] request_i,
    input logic release_i,
    output logic [N_MASTER-1:0] grant_o
);
    localparam int INDEX_WIDTH = (N_MASTER > 1) ? $clog2(N_MASTER) : 1;

    logic [INDEX_WIDTH-1:0] next_master;
    logic [N_MASTER-1:0] owner;

    always_comb begin
        grant_o = owner;

        if (owner == '0) begin
            for (int offset = 0; offset < N_MASTER; offset++) begin
                if (int'(next_master) + offset < N_MASTER) begin
                    if (grant_o == '0 && request_i[int'(next_master) + offset]) begin
                        grant_o[int'(next_master) + offset] = 1'b1;
                    end
                end else begin
                    if (grant_o == '0 && request_i[int'(next_master) + offset - N_MASTER]) begin
                        grant_o[int'(next_master) + offset - N_MASTER] = 1'b1;
                    end
                end
            end
        end
    end

    always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
        if (!rst_n_i) begin
            owner <= '0;
            next_master <= '0;
        end else if (release_i) begin
            owner <= '0;

            for (int m = 0; m < N_MASTER; m++) begin
                if (grant_o[m]) begin
                    next_master <= (m == N_MASTER-1) ? '0 : INDEX_WIDTH'(m + 1);
                end
            end
        end else begin
            owner <= grant_o;
        end
    end

    `ifdef SV_ASSERTION
        assert property (@(posedge clk_i) disable iff (!rst_n_i) $onehot0(grant_o));
        assert property (@(posedge clk_i) disable iff (!rst_n_i)
            (grant_o != '0 && !release_i) |=> $stable(grant_o));
    `endif
endmodule

`endif

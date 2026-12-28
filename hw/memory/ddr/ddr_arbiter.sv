`ifndef DDR_ARBITER_SV
    `define DDR_ARBITER_SV

module ddr_arbiter #(
    parameter REQUEST_BUFFER_SIZE = 8,
    parameter OWNER_BUFFER_SIZE = 32,
    parameter VGA_MAX_CONSECUTIVE = 8
) (
    input logic clk_i,
    input logic rst_n_i,

    dev2ddr_interface.slave cache_channel,
    dev2ddr_interface.slave vga_channel,
    dev2ddr_interface.slave dma_channel,

    dev2ddr_interface.slave gpu_vertex_channel,
    dev2ddr_interface.slave gpu_primitive_channel,
    dev2ddr_interface.slave gpu_read_channel,
    dev2ddr_interface.slave gpu_write_channel,

    dev2ddr_interface.master memory_channel,

    input logic vga_urgent_i
);

    localparam int CACHE         = 0;
    localparam int VGA           = 1;
    localparam int DMA           = 2;
    localparam int GPU_VERTEX    = 3;
    localparam int GPU_PRIMITIVE = 4;
    localparam int GPU_READ      = 5;
    localparam int GPU_WRITE     = 6;
    localparam int CLIENTS       = 7;

    localparam int OWNER_WIDTH = $clog2(CLIENTS);
    typedef logic [OWNER_WIDTH - 1:0] owner_t;
    typedef logic [CLIENTS - 1:0] client_mask_t;

    typedef struct packed {
        logic operation;
        logic [26:0] address;
        logic [127:0] data;
        logic [15:0] strobe;
    } request_packet_t;

    request_packet_t request_packet [CLIENTS];
    client_mask_t request_pending, grant;


//====================================================================================
//      CACHE AND VGA REQUEST BUFFERS
//====================================================================================

    request_packet_t cache_write_packet, vga_write_packet;
    logic cache_write, cache_empty, cache_full;
    logic vga_write, vga_empty, vga_full;

    /* Keep the existing queues so cache and display fetches can run ahead of DDR */
    assign cache_write_packet = {cache_channel.trx_type, cache_channel.trx_addr, cache_channel.wdata, cache_channel.wstrobe};
    assign vga_write_packet = {vga_channel.trx_type, vga_channel.trx_addr, vga_channel.wdata, vga_channel.wstrobe};

    assign cache_channel.ready = !cache_full;
    assign cache_write = cache_channel.trx_req & cache_channel.ready;

    assign vga_channel.ready = !vga_full;
    assign vga_write = vga_channel.trx_req & vga_channel.ready;

    assign request_pending[CACHE] = !cache_empty;
    assign request_pending[VGA] = !vga_empty;

    synchronous_buffer #(
        .BUFFER_DEPTH           ( REQUEST_BUFFER_SIZE     ),
        .DATA_WIDTH             ( $bits(request_packet_t) ),
        .FIRST_WORD_FALL_TROUGH ( 1                       )
    ) cache_request_buffer (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .write_i ( cache_write  ),
        .read_i  ( grant[CACHE] ),

        .empty_o ( cache_empty ),
        .full_o  ( cache_full  ),

        .write_data_i ( cache_write_packet    ),
        .read_data_o  ( request_packet[CACHE] )
    );

    synchronous_buffer #(
        .BUFFER_DEPTH           ( REQUEST_BUFFER_SIZE     ),
        .DATA_WIDTH             ( $bits(request_packet_t) ),
        .FIRST_WORD_FALL_TROUGH ( 1                       )
    ) vga_request_buffer (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .write_i ( vga_write  ),
        .read_i  ( grant[VGA] ),

        .empty_o ( vga_empty ),
        .full_o  ( vga_full  ),

        .write_data_i ( vga_write_packet    ),
        .read_data_o  ( request_packet[VGA] )
    );


//====================================================================================
//      DMA AND GPU REQUESTS
//====================================================================================

    /* DMA and the GPU already stage their own requests */
    assign request_pending[DMA] = dma_channel.trx_req;
    assign request_pending[GPU_VERTEX] = gpu_vertex_channel.trx_req;
    assign request_pending[GPU_PRIMITIVE] = gpu_primitive_channel.trx_req;
    assign request_pending[GPU_READ] = gpu_read_channel.trx_req;
    assign request_pending[GPU_WRITE] = gpu_write_channel.trx_req;

    assign request_packet[DMA] = {dma_channel.trx_type, dma_channel.trx_addr, dma_channel.wdata, dma_channel.wstrobe};
    assign request_packet[GPU_VERTEX] = '{operation: 1'b0, address: gpu_vertex_channel.trx_addr, data: '0, strobe: '0};
    assign request_packet[GPU_PRIMITIVE] = {1'b1, gpu_primitive_channel.trx_addr, gpu_primitive_channel.wdata, gpu_primitive_channel.wstrobe};
    assign request_packet[GPU_READ] = '{operation: 1'b0, address: gpu_read_channel.trx_addr, data: '0, strobe: '0};
    assign request_packet[GPU_WRITE] = {1'b1, gpu_write_channel.trx_addr, gpu_write_channel.wdata, gpu_write_channel.wstrobe};

    assign dma_channel.ready = grant[DMA];
    assign gpu_vertex_channel.ready = grant[GPU_VERTEX];
    assign gpu_primitive_channel.ready = grant[GPU_PRIMITIVE];
    assign gpu_read_channel.ready = grant[GPU_READ];
    assign gpu_write_channel.ready = grant[GPU_WRITE];


//====================================================================================
//      REQUEST ARBITRATION
//====================================================================================

    /* Separate turns retain the place of a requester while its owner FIFO is full */
    client_mask_t read_waiting, write_waiting;
    client_mask_t read_regular, write_regular;
    client_mask_t read_turn, write_turn, next_turn;
    client_mask_t read_grant, write_grant;

    logic prefer_write;
    logic read_owner_full, write_owner_full;
    logic held;
    logic urgent_vga, vga_priority;
    logic other_eligible, same_operation_eligible;

    localparam int VGA_COUNT_WIDTH = (VGA_MAX_CONSECUTIVE > 0) ? $clog2(VGA_MAX_CONSECUTIVE + 1) : 1;
    localparam logic [VGA_COUNT_WIDTH - 1:0] VGA_LIMIT = VGA_COUNT_WIDTH'(VGA_MAX_CONSECUTIVE);

    logic [VGA_COUNT_WIDTH - 1:0] vga_consecutive, vga_read_consecutive, vga_write_consecutive;
    logic [VGA_COUNT_WIDTH - 1:0] vga_operation_consecutive;

    function automatic client_mask_t first_request(input client_mask_t pending);
        logic found;

        found = 1'b0;
        for (int client = 0; client < CLIENTS; client++) begin
            first_request[client] = pending[client] & !found;
            found |= pending[client];
        end
    endfunction

    for (genvar client = 0; client < CLIENTS; client++) begin : request_masks
        assign read_waiting[client] = request_pending[client] & !request_packet[client].operation & !read_owner_full;
        assign write_waiting[client] = request_pending[client] & request_packet[client].operation & !write_owner_full;
    end

    localparam client_mask_t VGA_MASK = client_mask_t'(1) << VGA;

    assign urgent_vga = vga_urgent_i & (read_waiting[VGA] | write_waiting[VGA]);

    assign other_eligible = |((read_waiting | write_waiting) & ~VGA_MASK);
    assign same_operation_eligible = request_packet[VGA].operation ? |(write_waiting & ~VGA_MASK) : 
                                                                     |(read_waiting & ~VGA_MASK);

    assign vga_operation_consecutive = request_packet[VGA].operation ? vga_write_consecutive : vga_read_consecutive;

    /* The global budget protects the other direction, and the per-direction
     * budget protects clients that share VGA's owner FIFO when credits reopen */
    always_comb begin
        vga_priority = urgent_vga;

        if (other_eligible && (vga_consecutive == VGA_LIMIT)) begin
            vga_priority = 1'b0;
        end

        if (same_operation_eligible && (vga_operation_consecutive == VGA_LIMIT)) begin
            vga_priority = 1'b0;
        end
    end

    assign read_regular = (urgent_vga && other_eligible) ? read_waiting & ~VGA_MASK : read_waiting;
    assign write_regular = (urgent_vga && other_eligible) ? write_waiting & ~VGA_MASK : write_waiting;

    /* Choose after the last regular winner and wrap to the start when needed */
    assign read_grant = (|(read_regular & read_turn)) ? first_request(read_regular & read_turn) : first_request(read_regular);
    assign write_grant = (|(write_regular & write_turn)) ? first_request(write_regular & write_turn) : first_request(write_regular);

        always_comb begin
            grant = '0;

            if (!held) begin
                if (vga_priority) begin
                    grant[VGA] = 1'b1;
                end else if ((|write_grant) && (prefer_write || !(|read_grant))) begin
                    grant = write_grant;
                end else begin
                    grant = read_grant;
                end
            end
        end

    assign next_turn[0] = 1'b0;

    for (genvar client = 1; client < CLIENTS; client++) begin : turn_masks
        assign next_turn[client] = |grant[client - 1:0];
    end

    logic issue_request, issue_write;

    assign issue_request = |grant;
    assign issue_write = |(grant & write_waiting);

        always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
            if (!rst_n_i) begin
                read_turn <= '0;
                write_turn <= '0;
                prefer_write <= 1'b0;
            end else if (issue_request && !vga_priority) begin
                prefer_write <= !issue_write;

                if (issue_write) begin
                    write_turn <= next_turn;
                end else begin
                    read_turn <= next_turn;
                end
            end
        end

        always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
            if (!rst_n_i) begin
                vga_consecutive <= '0;
                vga_read_consecutive <= '0;
                vga_write_consecutive <= '0;
            end else if (issue_request) begin
                if (!grant[VGA]) begin
                    vga_consecutive <= '0;
                end else if (vga_consecutive != VGA_LIMIT) begin
                    vga_consecutive <= vga_consecutive + 1'b1;
                end

                if (!issue_write) begin
                    if (!grant[VGA]) begin
                        vga_read_consecutive <= '0;
                    end else if (vga_read_consecutive != VGA_LIMIT) begin
                        vga_read_consecutive <= vga_read_consecutive + 1'b1;
                    end
                end else begin
                    if (!grant[VGA]) begin
                        vga_write_consecutive <= '0;
                    end else if (vga_write_consecutive != VGA_LIMIT) begin
                        vga_write_consecutive <= vga_write_consecutive + 1'b1;
                    end
                end
            end
        end


//====================================================================================
//      MEMORY REQUEST AND BACKPRESSURE
//====================================================================================

    request_packet_t selected_packet, held_packet;
    owner_t selected_owner, held_owner;
    logic memory_accept;

        /* A one-hot mux leaves the payload off the round-robin control path until
        * grant selection is complete */
        always_comb begin
            selected_packet = held ? held_packet : '0;
            selected_owner = held ? held_owner : '0;

            for (int client = 0; client < CLIENTS; client++) begin
                if (grant[client]) begin
                    selected_packet |= request_packet[client];
                    selected_owner |= owner_t'(client);
                end
            end
        end

    assign memory_channel.trx_req = held | issue_request;
    assign memory_channel.trx_type = selected_packet.operation;
    assign memory_channel.trx_addr = selected_packet.address;
    assign memory_channel.wdata = selected_packet.data;
    assign memory_channel.wstrobe = selected_packet.strobe;
    assign memory_accept = memory_channel.trx_req & memory_channel.ready;

        /* Bypass the shared skid slot when memory accepts immediately. A stall
        * reserves the selected request and keeps it stable until memory accepts
        * it. No other request can consume its owner credit while the slot is held */
        always_ff @(posedge clk_i `ifdef ASYNC or negedge rst_n_i `endif) begin
            if (!rst_n_i) begin
                held <= 1'b0;
            end else if (memory_channel.ready) begin
                held <= 1'b0;
            end else if (issue_request) begin
                held <= 1'b1;
            end
        end

        always_ff @(posedge clk_i) begin
            if (issue_request && !memory_channel.ready) begin
                held_packet <= selected_packet;
                held_owner <= selected_owner;
            end
        end


//====================================================================================
//      RESPONSE OWNER TRACKING
//====================================================================================

    owner_t read_owner, write_owner;
    logic read_owner_empty, read_owner_push, read_owner_pop;
    logic write_owner_empty, write_owner_push, write_owner_pop;

    /* The memory channel returns each operation type in acceptance order */
    assign read_owner_push = memory_accept & !memory_channel.trx_type;
    assign write_owner_push = memory_accept & memory_channel.trx_type;
    assign read_owner_pop = memory_channel.read_valid & !read_owner_empty;
    assign write_owner_pop = memory_channel.write_valid & !write_owner_empty;

    synchronous_buffer #(
        .BUFFER_DEPTH           ( OWNER_BUFFER_SIZE ),
        .DATA_WIDTH             ( OWNER_WIDTH       ),
        .FIRST_WORD_FALL_TROUGH ( 1                 )
    ) read_owner_buffer (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .write_i ( read_owner_push ),
        .read_i  ( read_owner_pop  ),

        .empty_o ( read_owner_empty ),
        .full_o  ( read_owner_full  ),

        .write_data_i ( selected_owner ),
        .read_data_o  ( read_owner     )
    );

    synchronous_buffer #(
        .BUFFER_DEPTH           ( OWNER_BUFFER_SIZE ),
        .DATA_WIDTH             ( OWNER_WIDTH       ),
        .FIRST_WORD_FALL_TROUGH ( 1                 )
    ) write_owner_buffer (
        .clk_i   ( clk_i   ),
        .rst_n_i ( rst_n_i ),

        .write_i ( write_owner_push ),
        .read_i  ( write_owner_pop  ),

        .empty_o ( write_owner_empty ),
        .full_o  ( write_owner_full  ),

        .write_data_i ( selected_owner ),
        .read_data_o  ( write_owner    )
    );

    client_mask_t read_valid, write_valid;
    client_mask_t read_error, write_error;

    /* Read data is shared. Only its owner sees valid and any accompanying error */
    for (genvar client = 0; client < CLIENTS; client++) begin : response_routes
        assign read_valid[client] = read_owner_pop & (read_owner == owner_t'(client));
        assign read_error[client] = read_valid[client] & memory_channel.read_error;
        
        assign write_valid[client] = write_owner_pop & (write_owner == owner_t'(client));
        assign write_error[client] = write_valid[client] & memory_channel.write_error;
    end

    assign cache_channel.read_valid  = read_valid[CACHE];
    assign cache_channel.read_error  = read_error[CACHE];
    assign cache_channel.rdata       = memory_channel.rdata;
    assign cache_channel.write_valid = write_valid[CACHE];
    assign cache_channel.write_error = write_error[CACHE];

    assign vga_channel.read_valid  = read_valid[VGA];
    assign vga_channel.read_error  = read_error[VGA];
    assign vga_channel.rdata       = memory_channel.rdata;
    assign vga_channel.write_valid = write_valid[VGA];
    assign vga_channel.write_error = write_error[VGA];

    assign dma_channel.read_valid  = read_valid[DMA];
    assign dma_channel.read_error  = read_error[DMA];
    assign dma_channel.rdata       = memory_channel.rdata;
    assign dma_channel.write_valid = write_valid[DMA];
    assign dma_channel.write_error = write_error[DMA];

    assign gpu_vertex_channel.read_valid  = read_valid[GPU_VERTEX];
    assign gpu_vertex_channel.read_error  = read_error[GPU_VERTEX];
    assign gpu_vertex_channel.rdata       = memory_channel.rdata;
    assign gpu_vertex_channel.write_valid = 1'b0;
    assign gpu_vertex_channel.write_error = 1'b0;

    assign gpu_primitive_channel.read_valid  = 1'b0;
    assign gpu_primitive_channel.read_error  = 1'b0;
    assign gpu_primitive_channel.rdata       = '0;
    assign gpu_primitive_channel.write_valid = write_valid[GPU_PRIMITIVE];
    assign gpu_primitive_channel.write_error = write_error[GPU_PRIMITIVE];

    assign gpu_read_channel.read_valid  = read_valid[GPU_READ];
    assign gpu_read_channel.read_error  = read_error[GPU_READ];
    assign gpu_read_channel.rdata       = memory_channel.rdata;
    assign gpu_read_channel.write_valid = 1'b0;
    assign gpu_read_channel.write_error = 1'b0;

    assign gpu_write_channel.read_valid  = 1'b0;
    assign gpu_write_channel.read_error  = 1'b0;
    assign gpu_write_channel.rdata       = '0;
    assign gpu_write_channel.write_valid = write_valid[GPU_WRITE];
    assign gpu_write_channel.write_error = write_error[GPU_WRITE];


//====================================================================================
//      ASSERTIONS
//====================================================================================

`ifndef SYNTHESIS

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i)
        memory_channel.read_valid |-> !read_owner_empty)
        else $error("DDR read response has no owner");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i)
        memory_channel.write_valid |-> !write_owner_empty)
        else $error("DDR write completion has no owner");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i)
        !(read_owner_push && read_owner_full) && !(write_owner_push && write_owner_full))
        else $error("DDR arbiter overflowed an owner FIFO");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i)
        memory_channel.trx_req && !memory_channel.ready |=>
        memory_channel.trx_req && $stable({memory_channel.trx_type, memory_channel.trx_addr,
                                         memory_channel.wdata, memory_channel.wstrobe}))
        else $error("DDR arbiter changed its request while stalled");

    assert property (@(posedge clk_i)
        disable iff (!rst_n_i)
        $onehot0(grant))
        else $error("DDR arbiter selected multiple requesters");

`endif

endmodule : ddr_arbiter

`endif

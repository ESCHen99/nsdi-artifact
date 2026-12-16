import reg_tree_pkg::*;
module cust_log (
    input clk,
    input rstn,

    input  reg_tree_req_t  tree_req,
    output reg_tree_resp_t tree_resp,

    // AXI AW
    output logic [11:0]              awid,
    output logic [63:0]              awaddr,
    output logic [5:0]               awuser,
    output logic                     awvalid,
    input                            awready,

    // AXI W
    output logic [511:0]             wdata,
    output logic [(512/8)-1:0]       wstrb,
    output logic                     wlast,
    output logic                     wvalid,
    input                            wready,

    // AXI B
    input [11:0]                     bid,
    input [1:0]                      bresp,
    input [3:0]                      buser,
    input                            bvalid,
    output logic                     bready,

    // AXI-ST H2D
    input  logic                     ip2cafu_axisth0_tvalid,
    input  logic  [71:0]             ip2cafu_axisth0_tdata,
    output logic                     cafu2ip_axisth0_tready,

    input  logic                     ip2cafu_axisth1_tvalid,
    input  logic  [71:0]             ip2cafu_axisth1_tdata,
    output logic                     cafu2ip_axisth1_tready,

    // Observation inputs
    input  logic                     read_valid,
    input  logic [63:0]              read_addr,
    input  logic                     write_valid,
    input  logic [63:0]              write_addr
);

    // -------------------------------------------------------
    // Reg tree registers
    // -------------------------------------------------------
    //   offset 0 : ctrl        — bit 0 = enable, bit 1 = clear_counter (auto-clear strobe)
    //   offset 1 : ctrl_base_h0
    //   offset 2 : ctrl_base_h1
    //   offset 3 : ctrl_high_h0
    //   offset 4 : ctrl_high_h1
    //   offset 5 : h0_counter  (RO)
    //   offset 6 : h1_counter  (RO)
    //   offset 7 : status      (RO) — bit 0 = ctrl_ready, bit 1 = dbg_h0_rdy, bit 2 = dbg_h1_rdy, bit 3 = dbg_axi_rdy
    //   offset 8 : debug       (RO) — [31:0] = stats_state, [35:32] = axi_state
    //   offset 9 : b_accept_counter (RO) — # of B-channel handshakes accepted (cleared by clear_counter)

    logic        ctrl_enable;
    logic        ctrl_clear_counter;
    logic [63:0] ctrl_base_h0;
    logic [63:0] ctrl_base_h1;
    logic [63:0] ctrl_high_h0;
    logic [63:0] ctrl_high_h1;

    wire reg_wr = tree_req.valid && tree_req.wr;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            ctrl_enable        <= 0;
            ctrl_clear_counter <= 0;
            ctrl_base_h0       <= '0;
            ctrl_base_h1       <= '0;
            ctrl_high_h0       <= '0;
            ctrl_high_h1       <= '0;
        end else begin
            // Auto-clear strobe
            ctrl_clear_counter <= 0;

            if (reg_wr) begin
                case (tree_req.offset)
                    0: {ctrl_clear_counter, ctrl_enable} <= tree_req.wdata[1:0];
                    1: ctrl_base_h0 <= tree_req.wdata;
                    2: ctrl_base_h1 <= tree_req.wdata;
                    3: ctrl_high_h0 <= tree_req.wdata;
                    4: ctrl_high_h1 <= tree_req.wdata;
                    default: ;
                endcase
            end
        end
    end

    // Read path
    logic [63:0] reg_rdata;
    always_comb begin
        reg_rdata = 64'hDEAD_BEEF;
        case (tree_req.offset)
            0: reg_rdata = 64'(ctrl_enable);
            1: reg_rdata = ctrl_base_h0;
            2: reg_rdata = ctrl_base_h1;
            3: reg_rdata = ctrl_high_h0;
            4: reg_rdata = ctrl_high_h1;
            5: reg_rdata = h0_counter;
            6: reg_rdata = h1_counter;
            7: reg_rdata = 64'({dbg_axi_rdy, dbg_h1_rdy, dbg_h0_rdy, ctrl_ready});
            8: reg_rdata = 64'({axi_state, 32'(state)});
            9: reg_rdata = b_accept_counter;
            default: ;
        endcase
    end

    // Response (one-cycle latency)
    always_ff @(posedge clk) begin
        if (!rstn) tree_resp <= '0;
        else begin
            tree_resp.ack   <= tree_req.valid;
            tree_resp.rdata <= reg_rdata;
        end
    end

    // -------------------------------------------------------
    // AXI-ST tie-offs (just sampling, always ready)
    // -------------------------------------------------------
    assign cafu2ip_axisth0_tready = 1;
    assign cafu2ip_axisth1_tready = 1;

    // -------------------------------------------------------
    // Counters
    // -------------------------------------------------------
    logic [63:0] h0_counter;
    logic [63:0] h1_counter;

    always_ff @(posedge clk) begin
        if (!rstn || ctrl_clear_counter) begin
            h0_counter <= 0;
            h1_counter <= 0;
        end else begin
            if (ip2cafu_axisth0_tvalid) h0_counter <= h0_counter + 1;
            if (ip2cafu_axisth1_tvalid) h1_counter <= h1_counter + 1;
        end
    end

    // -------------------------------------------------------
    // B-channel accept counter (debug)
    // -------------------------------------------------------
    logic [63:0] b_accept_counter;
    always_ff @(posedge clk) begin
        if (!rstn || ctrl_clear_counter) b_accept_counter <= '0;
        else if (bvalid && bready)       b_accept_counter <= b_accept_counter + 1;
    end

    // -------------------------------------------------------
    // Status
    // -------------------------------------------------------
    wire ctrl_ready  = (state == IDLE_t) && fifo_empty;
    wire dbg_h0_rdy  = !fifo_full;
    wire dbg_h1_rdy  = !fifo_full;
    wire dbg_axi_rdy = can_alloc_aw && !fifo_empty;
    logic [3:0] axi_state;
    assign axi_state = {fifo_full, fifo_empty, aw_ack, w_ack};

    // -------------------------------------------------------
    // FIFO
    // -------------------------------------------------------
    logic [63:0] timestamp;
    always_ff @(posedge clk) begin
        if (!rstn || ctrl_clear_counter) timestamp <= 0;
        else timestamp <= timestamp + 1;
    end

    localparam FIFO_WIDTH = 64 + 1 + 1 + 1 + 1 + 72 + 72 + 64 + 64;
    logic fifo_push, fifo_pop, fifo_empty, fifo_full;
    logic [FIFO_WIDTH-1:0] fifo_data_wr, fifo_data_rd;

    assign fifo_data_wr = { timestamp,
                            ip2cafu_axisth1_tvalid,
                            ip2cafu_axisth0_tvalid,
                            read_valid,
                            write_valid,
                            ip2cafu_axisth1_tdata,
                            ip2cafu_axisth0_tdata,
                            read_addr,
                            write_addr };
    assign fifo_push = (state == SAMPLE_t) && (ip2cafu_axisth1_tvalid || ip2cafu_axisth0_tvalid || read_valid || write_valid) && !fifo_full;
    assign fifo_pop = !fifo_empty && ((state == IDLE_t) || ((state == SAMPLE_t) && transaction_complete));

    fifo #(
        .WIDTH(FIFO_WIDTH),
        .DEPTH(256),
        .REG_OUT(1)
    ) fifo_instance (
        .clk(clk),
        .rstn(rstn),
        .push(fifo_push),
        .pop(fifo_pop),
        .data_wr(fifo_data_wr),
        .data_rd(fifo_data_rd),
        .empty(fifo_empty),
        .full(fifo_full)
    );

    // -------------------------------------------------------
    // Control state machine
    // -------------------------------------------------------
    typedef enum {IDLE_t, SAMPLE_t} state_t;
    state_t state, next_state;
    always_ff @(posedge clk) begin
        if (!rstn) state <= IDLE_t;
        else state <= next_state;
    end

    wire want_stop = (addr >= ctrl_high_h0) || !ctrl_enable;
    wire internal_idle = (skid_awvalid == 0) && (skid_wvalid == 0) && !aw_ack && !w_ack && (inflight_aw_count == 0);

    always_comb begin
        next_state = state;
        case (state)
            IDLE_t: if (ctrl_enable && fifo_empty) next_state = SAMPLE_t;
            SAMPLE_t: begin
                if (want_stop) begin
                    if (transaction_complete) next_state = IDLE_t;
                    if (internal_idle) next_state = IDLE_t;
                end
            end
        endcase
    end

    // -------------------------------------------------------
    // ADDR sequencer
    // -------------------------------------------------------
    logic [63:0] addr;
    always_ff @(posedge clk) begin
        if (!rstn) addr <= 64'h4080000000;
        else begin
            if (state == IDLE_t) addr <= ctrl_base_h0;
            if (state == SAMPLE_t) begin
                if (transaction_complete) begin
                    if (addr < ctrl_high_h0) addr <= addr + 64;
                end
            end
        end
    end

    // -------------------------------------------------------
    // ID sequencer
    // -------------------------------------------------------
    logic [8:0] next_fresh_awid;
    logic [7:0] fl_aw_dout;
    logic       fl_aw_empty, fl_aw_full;

    wire        fresh_aw_avail = next_fresh_awid < 256;
    wire        can_alloc_aw   = !fl_aw_empty || fresh_aw_avail;
    wire [7:0]  alloc_awid     = fl_aw_empty ? next_fresh_awid[7:0] : fl_aw_dout;

    wire fl_aw_ret = skid_bready && skid_bvalid;
    wire fl_aw_pop = transaction_complete && !fl_aw_empty;

    always_ff @(posedge clk) begin
        if (!rstn) next_fresh_awid <= 0;
        else if (transaction_complete && fl_aw_empty && fresh_aw_avail)
            next_fresh_awid <= next_fresh_awid + 1;
    end

    fifo #(.WIDTH(8), .DEPTH(256), .REG_OUT(1)) u_fl_aw (
        .clk     (clk),
        .rstn    (rstn),
        .push    (fl_aw_ret),
        .pop     (fl_aw_pop),
        .data_wr (skid_bid[7:0]),
        .data_rd (fl_aw_dout),
        .empty   (fl_aw_empty),
        .full    (fl_aw_full)
    );

    // In-flight counters
    logic [8:0] inflight_aw_count;

    always_ff @(posedge clk) begin
        if (!rstn) inflight_aw_count <= 0;
        else case ({transaction_complete, fl_aw_ret})
            2'b10: inflight_aw_count <= inflight_aw_count + 1;
            2'b01: inflight_aw_count <= inflight_aw_count - 1;
        endcase
    end

    // -------------------------------------------------------
    // AXI Interfacing
    // -------------------------------------------------------
    logic aw_ack, w_ack;
    wire transaction_complete = (aw_ack || (skid_awvalid && skid_awready)) && (w_ack || (skid_wvalid && skid_wready));

    always_ff @(posedge clk) begin
        if (!rstn) begin
            aw_ack <= 0;
             w_ack <= 0;
        end else begin
            if (state == SAMPLE_t) begin
                if (transaction_complete) begin
                    aw_ack <= 0;
                     w_ack <= 0;
                end else begin
                    if (skid_awvalid && skid_awready) aw_ack <= 1;
                    if (skid_wvalid  && skid_wready)   w_ack <= 1;
                end
            end else begin
                aw_ack <= 0;
                 w_ack <= 0;
            end
        end
    end

    // -------------------------------------------------------
    // SKID Buffers
    // -------------------------------------------------------

    // AW channel — output (internal → port)
    logic        skid_awvalid;
    logic        skid_awready;
    logic [63:0] skid_awaddr;
    logic [11:0] skid_awid;
    logic [ 5:0] skid_awuser;

    localparam AW_W = 64 + 12 + 6; // 82

    skid_buffer #(.WIDTH(AW_W)) u_skid_aw (
        .clk     (clk),
        .rstn    (rstn),
        .s_valid (skid_awvalid),
        .s_ready (skid_awready),
        .s_data  ({skid_awaddr, skid_awid, skid_awuser}),
        .m_valid (awvalid),
        .m_ready (awready),
        .m_data  ({awaddr, awid, awuser})
    );

    // W channel — output (internal → port)
    logic         skid_wvalid;
    logic         skid_wready;
    logic [511:0] skid_wdata;
    logic [ 63:0] skid_wstrb;
    logic         skid_wlast;

    localparam W_W = 512 + 64 + 1; // 577

    skid_buffer #(.WIDTH(W_W)) u_skid_w (
        .clk     (clk),
        .rstn    (rstn),
        .s_valid (skid_wvalid),
        .s_ready (skid_wready),
        .s_data  ({skid_wdata, skid_wstrb, skid_wlast}),
        .m_valid (wvalid),
        .m_ready (wready),
        .m_data  ({wdata, wstrb, wlast})
    );

    // B channel — input (port → internal)
    logic        skid_bvalid;
    logic        skid_bready;
    logic [11:0] skid_bid;

    localparam B_W = 12;

    skid_buffer #(.WIDTH(B_W)) u_skid_b (
        .clk     (clk),
        .rstn    (rstn),
        .s_valid (bvalid),
        .s_ready (bready),
        .s_data  (bid),
        .m_valid (skid_bvalid),
        .m_ready (skid_bready),
        .m_data  (skid_bid)
    );

    assign skid_awid    = alloc_awid;
    assign skid_awaddr  = addr;
    assign skid_awuser  = 6'b11_0000; // HDM and Bypass host
    assign skid_awvalid = (state == SAMPLE_t) && !aw_ack && !fifo_empty && can_alloc_aw && !want_stop;
    assign skid_wdata   = fifo_data_rd;
    assign skid_wstrb   = 64'hffff_ffff_ffff_ffff;
    assign skid_wlast   = 1'b1;
    assign skid_wvalid  = (state == SAMPLE_t) && !w_ack  && !fifo_empty && can_alloc_aw && !want_stop;
    assign skid_bready  = 1'b1;

endmodule

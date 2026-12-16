// ============================================================================
// req_ring (FSM rewrite): owns the request ring buffer with strict serial
// AXI behavior — at most one outstanding transaction per channel.
//
// Loop:
//   if !batch_empty:
//     if ring full     -> poll req_head (blocking on R)
//     else             -> push entry    (blocking on B)
//
// Entries carry valid=1 at bit 511. Host detects via valid bit, clears
// valid=0 and advances req_head when consumed. FPGA tracks req_tail
// locally; cached_req_head is updated by polls.
//
// AXI ID: awid sub-id and arid sub-id are always 0 (only one outstanding).
// Caller must keep enable steady while transactions are in flight, since
// !enable resets the FSM.
// ============================================================================

module req_ring #(
    parameter int unsigned BATCH_FIFO_DEPTH = 64
) (
    input clk,
    input rstn,

    input  logic        enable,
    input  logic [63:0] req_base_addr,
    input  logic [ 5:0] req_log2_depth,
    input  logic [63:0] req_head_addr,
    input  logic [ 6:0] awuser_buf,
    input  logic [ 5:0] aruser_ptr,

    input  logic        req_valid,
    output logic        req_ready,
    input  logic [31:0] req_key,
    input  logic [63:0] req_timestamp,

    output logic                awvalid,
    input  logic                awready,
    output logic [63:0]         awaddr,
    output logic [11:0]         awid,
    output logic [ 6:0]         awuser,
    output logic [ 2:0]         awsize,
    output logic [ 1:0]         awburst,
    output logic [ 5:0]         awatop,

    output logic                wvalid,
    input  logic                wready,
    output logic [511:0]        wdata,
    output logic [ 63:0]        wstrb,

    input  logic                bvalid,
    output logic                bready,
    input  logic [11:0]         bid,
    input  logic [ 1:0]         bresp,
    input  logic [ 6:0]         buser,

    output logic                arvalid,
    input  logic                arready,
    output logic [63:0]         araddr,
    output logic [11:0]         arid,
    output logic [ 6:0]         aruser,
    output logic [ 2:0]         arsize,
    output logic [ 1:0]         arburst,

    input  logic                rvalid,
    output logic                rready,
    input  logic [11:0]         rid,
    input  logic [511:0]        rdata,
    input  logic [ 1:0]         rresp,
    input  logic [ 6:0]         ruser,

    // Per-state debug counters: state_sum[i] = cycles spent in state i,
    // state_count[i] = #entries to state i. SW computes avg = sum/count.
    // Indexed by state_t value: 0=S_IDLE, 1=S_PUSH, 2=S_WAIT_B,
    // 3=S_POLL, 4=S_WAIT_R. Reset on rstn or enable rise.
    output logic [63:0]         state_sum   [5],
    output logic [63:0]         state_count [5]
);

    // ------------------------------------------------------------------
    // Constants
    // ------------------------------------------------------------------
    // ID layout: [11]=don't-care, [10]=0 (req_ring), [9:8]=op, [7:0]=0
    localparam [1:0] RD_REQ_HEAD_ID_PREFIX  = 2'd0;
    localparam [1:0] B_REQ_BUFFER_ID_PREFIX = 2'd2;

    localparam [2:0]  CACHE_LINE_AWSIZE = 3'b110;
    localparam int    CACHE_LINE_SHIFT  = 6;
    localparam [63:0] REQ_ENTRY_WSTRB   = 64'h8000_0000_0000_FFFF;

    // ------------------------------------------------------------------
    // Skid buffers
    // ------------------------------------------------------------------
    localparam AW_SKID_W = 64 + 12 + 7 + 3 + 2 + 6;
    localparam W_SKID_W  = 512 + 64;
    localparam AR_SKID_W = 64 + 12 + 7 + 3 + 2;
    localparam B_SKID_W  = 12 + 2 + 7;
    localparam R_SKID_W  = 12 + 512 + 2 + 7;

    logic                skid_awvalid, skid_awready;
    logic [63:0]         skid_awaddr;
    logic [11:0]         skid_awid;
    logic [ 6:0]         skid_awuser;
    logic [ 2:0]         skid_awsize;
    logic [ 1:0]         skid_awburst;
    logic [ 5:0]         skid_awatop;

    logic                skid_wvalid, skid_wready;
    logic [511:0]        skid_wdata;
    logic [ 63:0]        skid_wstrb;

    logic                skid_arvalid, skid_arready;
    logic [63:0]         skid_araddr;
    logic [11:0]         skid_arid;
    logic [ 6:0]         skid_aruser;
    logic [ 2:0]         skid_arsize;
    logic [ 1:0]         skid_arburst;

    logic                skid_bvalid, skid_bready;
    logic [11:0]         skid_bid;
    logic [ 1:0]         skid_bresp;
    logic [ 6:0]         skid_buser;

    logic                skid_rvalid, skid_rready;
    logic [11:0]         skid_rid;
    logic [511:0]        skid_rdata;
    logic [ 1:0]         skid_rresp;
    logic [ 6:0]         skid_ruser;

    skid_buffer #(.WIDTH(AW_SKID_W)) u_skid_aw (
        .clk     (clk),
        .rstn    (rstn),
        .s_valid (skid_awvalid),
        .s_ready (skid_awready),
        .s_data  ({skid_awaddr, skid_awid, skid_awuser,
                   skid_awsize, skid_awburst, skid_awatop}),
        .m_valid (awvalid),
        .m_ready (awready),
        .m_data  ({awaddr, awid, awuser, awsize, awburst, awatop})
    );

    skid_buffer #(.WIDTH(W_SKID_W)) u_skid_w (
        .clk     (clk),
        .rstn    (rstn),
        .s_valid (skid_wvalid),
        .s_ready (skid_wready),
        .s_data  ({skid_wdata, skid_wstrb}),
        .m_valid (wvalid),
        .m_ready (wready),
        .m_data  ({wdata, wstrb})
    );

    skid_buffer #(.WIDTH(AR_SKID_W)) u_skid_ar (
        .clk     (clk),
        .rstn    (rstn),
        .s_valid (skid_arvalid),
        .s_ready (skid_arready),
        .s_data  ({skid_araddr, skid_arid, skid_aruser,
                   skid_arsize, skid_arburst}),
        .m_valid (arvalid),
        .m_ready (arready),
        .m_data  ({araddr, arid, aruser, arsize, arburst})
    );

    skid_buffer #(.WIDTH(B_SKID_W)) u_skid_b (
        .clk     (clk),
        .rstn    (rstn),
        .s_valid (bvalid),
        .s_ready (bready),
        .s_data  ({bid, bresp, buser}),
        .m_valid (skid_bvalid),
        .m_ready (skid_bready),
        .m_data  ({skid_bid, skid_bresp, skid_buser})
    );

    skid_buffer #(.WIDTH(R_SKID_W)) u_skid_r (
        .clk     (clk),
        .rstn    (rstn),
        .s_valid (rvalid),
        .s_ready (rready),
        .s_data  ({rid, rdata, rresp, ruser}),
        .m_valid (skid_rvalid),
        .m_ready (skid_rready),
        .m_data  ({skid_rid, skid_rdata, skid_rresp, skid_ruser})
    );

    assign skid_bready = 1'b1;
    assign skid_rready = 1'b1;

    // ------------------------------------------------------------------
    // Response decode
    // ------------------------------------------------------------------
    wire b_req_buffer = skid_bvalid && skid_bready &&
                        (skid_bid[9:8] == B_REQ_BUFFER_ID_PREFIX);
    wire r_req_head   = skid_rvalid && skid_rready &&
                        (skid_rid[9:8] == RD_REQ_HEAD_ID_PREFIX);

    // ------------------------------------------------------------------
    // Enable rising edge — flushes batch FIFO so a new run starts clean
    // ------------------------------------------------------------------
    logic enable_prev;
    always_ff @(posedge clk) begin
        if (!rstn) enable_prev <= 0;
        else       enable_prev <= enable;
    end
    wire enable_rise = enable && !enable_prev;
    wire drain_mode  = !enable;

    // ------------------------------------------------------------------
    // Batch FIFO (decouples upstream key+timestamp stream)
    // ------------------------------------------------------------------
    localparam int BATCH_W = 32 + 64;

    logic                  batch_push, batch_pop, batch_empty, batch_full;
    logic [BATCH_W-1:0]    batch_dout;

    fifo #(
        .WIDTH(BATCH_W),
        .DEPTH(BATCH_FIFO_DEPTH),
        .REG_OUT(1)
    ) u_batch_fifo (
        .clk    (clk),
        .rstn   (rstn && !enable_rise),
        .push   (batch_push),
        .pop    (batch_pop),
        .data_wr({req_timestamp, req_key}),
        .data_rd(batch_dout),
        .empty  (batch_empty),
        .full   (batch_full)
    );

    wire [31:0] batch_key = batch_dout[31:0];
    wire [63:0] batch_ts  = batch_dout[95:32];

    assign req_ready  = drain_mode || !batch_full;
    assign batch_push = req_valid && req_ready && !drain_mode;

    // ------------------------------------------------------------------
    // Ring pointers
    // ------------------------------------------------------------------
    logic [31:0] req_tail;
    logic [31:0] cached_req_head;
    wire [31:0] req_mask      = (32'd1 << req_log2_depth) - 32'd1;
    wire [31:0] req_tail_next = (req_tail + 32'd1) & req_mask;
    wire        req_full      = (req_tail_next == cached_req_head);

    // ------------------------------------------------------------------
    // FSM
    //   S_IDLE   : decide; -> S_PUSH if room, S_POLL if full
    //   S_PUSH   : drive AW+W, wait both handshakes; -> S_WAIT_B
    //   S_WAIT_B : wait for B; -> S_IDLE
    //   S_POLL   : drive AR; -> S_WAIT_R
    //   S_WAIT_R : wait for R; -> S_IDLE
    // ------------------------------------------------------------------
    typedef enum logic [2:0] {
        S_IDLE,
        S_PUSH,
        S_WAIT_B,
        S_POLL,
        S_WAIT_R
    } state_t;
    state_t state;

    logic aw_ack_r, w_ack_r;

    wire push_active = (state == S_PUSH);
    wire poll_active = (state == S_POLL);

    wire aw_handshake = skid_awvalid && skid_awready;
    wire w_handshake  = skid_wvalid  && skid_wready;
    wire aw_w_done    = push_active && (aw_handshake || aw_ack_r) &&
                                       (w_handshake  || w_ack_r);

    wire ar_done = poll_active && skid_arvalid && skid_arready;

    always_ff @(posedge clk) begin
        if (!rstn || !enable) begin
            aw_ack_r <= 0;
            w_ack_r  <= 0;
        end else if (!push_active || aw_w_done) begin
            aw_ack_r <= 0;
            w_ack_r  <= 0;
        end else begin
            if (aw_handshake) aw_ack_r <= 1;
            if (w_handshake)  w_ack_r  <= 1;
        end
    end

    always_ff @(posedge clk) begin
        if (!rstn || !enable) state <= S_IDLE;
        else case (state)
            S_IDLE: begin
                if (!batch_empty) begin
                    if (req_full) state <= S_POLL;
                    else          state <= S_PUSH;
                end
            end
            S_PUSH:   if (aw_w_done)    state <= S_WAIT_B;
            S_WAIT_B: if (b_req_buffer) state <= S_IDLE;
            S_POLL:   if (ar_done)      state <= S_WAIT_R;
            S_WAIT_R: if (r_req_head)   state <= S_IDLE;
            default:                    state <= S_IDLE;
        endcase
    end

    // ------------------------------------------------------------------
    // Drive skid inputs
    // ------------------------------------------------------------------
    assign skid_awvalid = push_active && !aw_ack_r;
    assign skid_awid    = {2'b00, B_REQ_BUFFER_ID_PREFIX, 8'h00};
    assign skid_awaddr  = req_base_addr +
                          ({32'd0, req_tail} << CACHE_LINE_SHIFT);
    assign skid_awuser  = awuser_buf;
    assign skid_awsize  = CACHE_LINE_AWSIZE;
    assign skid_awburst = 2'b00;
    assign skid_awatop  = 6'd0;

    assign skid_wvalid  = push_active && !w_ack_r;
    // valid=1 at bit 511; key+req_timestamp at bits [95:0]
    assign skid_wdata   = {1'b1, 415'd0, batch_ts, batch_key};
    assign skid_wstrb   = REQ_ENTRY_WSTRB;

    assign skid_arvalid = poll_active;
    assign skid_arid    = {2'b00, RD_REQ_HEAD_ID_PREFIX, 8'h00};
    assign skid_araddr  = req_head_addr;
    assign skid_aruser  = {1'b0, aruser_ptr};
    assign skid_arsize  = CACHE_LINE_AWSIZE;
    assign skid_arburst = 2'b00;

    // ------------------------------------------------------------------
    // Pointer + batch FIFO updates
    // ------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (!rstn || !enable) begin
            req_tail        <= '0;
            cached_req_head <= '0;
        end else begin
            if (push_active && aw_w_done)
                req_tail <= req_tail_next;
            if (state == S_WAIT_R && r_req_head)
                cached_req_head <= skid_rdata[31:0] & req_mask;
        end
    end

    assign batch_pop = drain_mode ? !batch_empty
                                  : (push_active && aw_w_done);

    // ------------------------------------------------------------------
    // Per-state sojourn / visit counters
    //
    // Pipelined for routing: combinational one-hot pulses near the FSM,
    // registered into pulse vectors, then each counter has its own
    // dedicated enable bit (no shared state-decode path). This lets the
    // counters be placed far from the FSM without timing pressure.
    // ------------------------------------------------------------------
    state_t state_prev;
    always_ff @(posedge clk) begin
        if (!rstn) state_prev <= S_IDLE;
        else       state_prev <= state;
    end

    // Stage 1: combinational one-hot pulses, gated by enable
    logic [4:0] in_state_now, entered_now;
    always_comb begin
        in_state_now = '0;
        entered_now  = '0;
        if (enable) begin
            in_state_now[state] = 1'b1;
            if (state != state_prev)
                entered_now[state] = 1'b1;
        end
    end

    // Stage 2: pipeline register — single shared register per ring
    logic [4:0] in_state_d, entered_d;
    always_ff @(posedge clk) begin
        if (!rstn) begin
            in_state_d <= '0;
            entered_d  <= '0;
        end else begin
            in_state_d <= in_state_now;
            entered_d  <= entered_now;
        end
    end

    // Stage 3: independent counters — each one has its own enable bit
    always_ff @(posedge clk) begin
        if (!rstn || enable_rise) begin
            for (int i = 0; i < 5; i++) begin
                state_sum[i]   <= 64'd0;
                state_count[i] <= 64'd0;
            end
        end else begin
            for (int i = 0; i < 5; i++) begin
                if (in_state_d[i]) state_sum[i]   <= state_sum[i]   + 64'd1;
                if (entered_d[i])  state_count[i] <= state_count[i] + 64'd1;
            end
        end
    end

endmodule

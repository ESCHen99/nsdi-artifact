// ============================================================================
// resp_ring (FSM rewrite): owns the response ring buffer with two
// concurrent FSMs sharing the AXI master.
//
// Main FSM (poll/drain) — drives AR:
//   M_IDLE       : reset / !enable parking state ; -> M_POLL_TAIL
//   M_POLL_TAIL  : drive AR for resp_tail_addr   ; -> M_WAIT_TAIL_R
//   M_WAIT_TAIL_R: wait for R                    ;
//                  if new tail != resp_head      -> M_DRAIN
//                  else                          -> M_POLL_TAIL
//   M_DRAIN      : drive AR for entry @ resp_head; -> M_WAIT_DRAIN_R
//   M_WAIT_DRAIN_R: wait for R, resp_head++      ; -> M_POLL_TAIL
//
// Publish FSM — drives AW+W (async, fire-and-forget w.r.t. main FSM):
//   P_IDLE   : if resp_head != published, snapshot pub_value -> P_PUSH
//   P_PUSH   : drive AW+W, wait both handshakes  -> P_WAIT_B
//   P_WAIT_B : on B, published_resp_head <= pub_value -> P_IDLE
//
// Coalescing: if resp_head advances while a publish is in flight, the
// next P_IDLE -> P_PUSH grabs the latest resp_head, so we publish at most
// the most-recent value once per round trip.
//
// One outstanding transaction per channel; awid/arid sub-id always 0.
// ============================================================================

module resp_ring (
    input clk,
    input rstn,

    input  logic        enable,
    input  logic [63:0] resp_base_addr,
    input  logic [ 5:0] resp_log2_depth,
    input  logic [63:0] resp_tail_addr,
    input  logic [63:0] resp_head_addr,
    input  logic [ 6:0] awuser_ptr,
    input  logic [ 5:0] aruser_ptr,
    input  logic [ 5:0] aruser_buf,

    input  logic [63:0] timestamp,
    input  logic        clear_stats,
    output logic [63:0] avg_lat_sum,
    output logic [63:0] avg_lat_count,
    output logic        lat_sample_valid,
    output logic [63:0] lat_sample,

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

    // Per-state debug counters. SW computes avg = sum/count.
    // main_state_t: 0=M_IDLE, 1=M_POLL_TAIL, 2=M_WAIT_TAIL_R,
    //               3=M_DRAIN, 4=M_WAIT_DRAIN_R
    // pub_state_t : 0=P_IDLE,  1=P_PUSH,      2=P_WAIT_B
    // Reset on rstn or enable rise.
    output logic [63:0]         main_state_sum   [5],
    output logic [63:0]         main_state_count [5],
    output logic [63:0]         pub_state_sum    [3],
    output logic [63:0]         pub_state_count  [3]
);

    // ------------------------------------------------------------------
    // Constants
    // ------------------------------------------------------------------
    // ID layout: [11]=don't-care, [10]=1 (resp_ring), [9:8]=op, [7:0]=0
    localparam [1:0] RD_RESP_TAIL_ID_PREFIX   = 2'd1;
    localparam [1:0] RD_RESP_BUFFER_ID_PREFIX = 2'd2;
    localparam [1:0] B_RESP_HEAD_ID_PREFIX    = 2'd0;

    localparam [2:0]  CACHE_LINE_AWSIZE = 3'b110;
    localparam int    CACHE_LINE_SHIFT  = 6;
    localparam [63:0] HEAD_ENTRY_WSTRB  = 64'h0000_0000_0000_FFFF;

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
    wire b_resp_head   = skid_bvalid && skid_bready &&
                         (skid_bid[9:8] == B_RESP_HEAD_ID_PREFIX);
    wire r_resp_tail   = skid_rvalid && skid_rready &&
                         (skid_rid[9:8] == RD_RESP_TAIL_ID_PREFIX);
    wire r_resp_buffer = skid_rvalid && skid_rready &&
                         (skid_rid[9:8] == RD_RESP_BUFFER_ID_PREFIX);

    // ------------------------------------------------------------------
    // Ring pointers
    // ------------------------------------------------------------------
    logic [31:0] resp_head;
    logic [31:0] cached_resp_tail;
    logic [31:0] published_resp_head;
    wire  [31:0] resp_mask = (32'd1 << resp_log2_depth) - 32'd1;

    wire [31:0] tail_value_new = skid_rdata[31:0] & resp_mask;

    // ------------------------------------------------------------------
    // Main FSM (poll tail, drain entries)
    // ------------------------------------------------------------------
    typedef enum logic [2:0] {
        M_IDLE,
        M_POLL_TAIL,
        M_WAIT_TAIL_R,
        M_DRAIN,
        M_WAIT_DRAIN_R
    } main_state_t;
    main_state_t mstate;

    wire poll_active  = (mstate == M_POLL_TAIL);
    wire drain_active = (mstate == M_DRAIN);

    wire ar_handshake = skid_arvalid && skid_arready;
    wire poll_ar_done  = poll_active  && ar_handshake;
    wire drain_ar_done = drain_active && ar_handshake;

    always_ff @(posedge clk) begin
        if (!rstn || !enable) mstate <= M_IDLE;
        else case (mstate)
            M_IDLE:                            mstate <= M_POLL_TAIL;
            M_POLL_TAIL:   if (poll_ar_done)  mstate <= M_WAIT_TAIL_R;
            M_WAIT_TAIL_R: if (r_resp_tail)
                               mstate <= (resp_head != tail_value_new)
                                          ? M_DRAIN : M_POLL_TAIL;
            M_DRAIN:       if (drain_ar_done) mstate <= M_WAIT_DRAIN_R;
            M_WAIT_DRAIN_R: if (r_resp_buffer) mstate <= M_POLL_TAIL;
            default:                           mstate <= M_IDLE;
        endcase
    end

    // ------------------------------------------------------------------
    // Publish FSM (async AW+W)
    // ------------------------------------------------------------------
    typedef enum logic [1:0] {
        P_IDLE,
        P_PUSH,
        P_WAIT_B
    } pub_state_t;
    pub_state_t pstate;

    logic [31:0] pub_value;
    logic        pub_aw_ack_r, pub_w_ack_r;

    wire pub_active    = (pstate == P_PUSH);
    wire pub_aw_hs     = skid_awvalid && skid_awready;
    wire pub_w_hs      = skid_wvalid  && skid_wready;
    wire pub_aw_w_done = pub_active && (pub_aw_hs || pub_aw_ack_r) &&
                                       (pub_w_hs  || pub_w_ack_r );

    wire publish_dirty = (resp_head != published_resp_head);

    always_ff @(posedge clk) begin
        if (!rstn || !enable) begin
            pub_aw_ack_r <= 0;
            pub_w_ack_r  <= 0;
        end else if (!pub_active || pub_aw_w_done) begin
            pub_aw_ack_r <= 0;
            pub_w_ack_r  <= 0;
        end else begin
            if (pub_aw_hs) pub_aw_ack_r <= 1;
            if (pub_w_hs)  pub_w_ack_r  <= 1;
        end
    end

    always_ff @(posedge clk) begin
        if (!rstn || !enable) begin
            pstate    <= P_IDLE;
            pub_value <= '0;
        end else case (pstate)
            P_IDLE: if (publish_dirty) begin
                pub_value <= resp_head;
                pstate    <= P_PUSH;
            end
            P_PUSH:   if (pub_aw_w_done) pstate <= P_WAIT_B;
            P_WAIT_B: if (b_resp_head)   pstate <= P_IDLE;
            default:                     pstate <= P_IDLE;
        endcase
    end

    // ------------------------------------------------------------------
    // Drive skid inputs
    // ------------------------------------------------------------------
    // AR shared between poll-tail and drain. Both can't be active at the
    // same time (mstate is one-hot), so muxing on drain_active is safe.
    assign skid_arvalid = poll_active || drain_active;
    assign skid_arid    = drain_active ? {2'b01, RD_RESP_BUFFER_ID_PREFIX, 8'h00}
                                       : {2'b01, RD_RESP_TAIL_ID_PREFIX,   8'h00};
    assign skid_araddr  = drain_active ? (resp_base_addr +
                                          ({32'd0, resp_head} << CACHE_LINE_SHIFT))
                                       : resp_tail_addr;
    assign skid_aruser  = drain_active ? {1'b0, aruser_buf}
                                       : {1'b0, aruser_ptr};
    assign skid_arsize  = CACHE_LINE_AWSIZE;
    assign skid_arburst = 2'b00;

    // AW+W: publish FSM only.
    assign skid_awvalid = pub_active && !pub_aw_ack_r;
    assign skid_awid    = {2'b01, B_RESP_HEAD_ID_PREFIX, 8'h00};
    assign skid_awaddr  = resp_head_addr;
    assign skid_awuser  = awuser_ptr;
    assign skid_awsize  = CACHE_LINE_AWSIZE;
    assign skid_awburst = 2'b00;
    assign skid_awatop  = 6'd0;

    assign skid_wvalid  = pub_active && !pub_w_ack_r;
    assign skid_wdata   = {480'd0, pub_value};
    assign skid_wstrb   = HEAD_ENTRY_WSTRB;

    // ------------------------------------------------------------------
    // Pointer updates
    // ------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (!rstn || !enable) begin
            resp_head           <= '0;
            cached_resp_tail    <= '0;
            published_resp_head <= '0;
        end else begin
            if (mstate == M_WAIT_TAIL_R && r_resp_tail)
                cached_resp_tail <= tail_value_new;
            if (mstate == M_WAIT_DRAIN_R && r_resp_buffer)
                resp_head <= (resp_head + 32'd1) & resp_mask;
            if (pstate == P_WAIT_B && b_resp_head)
                published_resp_head <= pub_value;
        end
    end

    // ------------------------------------------------------------------
    // Average round-trip latency (host's req timestamp echoed in payload)
    // ------------------------------------------------------------------
    logic enable_prev;
    always_ff @(posedge clk) begin
        if (!rstn) enable_prev <= 0;
        else       enable_prev <= enable;
    end
    wire enable_rise = enable && !enable_prev;

    logic        sample_valid_p0, sample_valid_p1;
    logic [63:0] sample_ts_p0;
    logic [63:0] sample_base_p0;
    logic [63:0] sample_lat_p1;

    always_ff @(posedge clk) begin
        if (!rstn || enable_rise || clear_stats) begin
            sample_valid_p0 <= 0;
            sample_valid_p1 <= 0;
            avg_lat_sum     <= '0;
            avg_lat_count   <= '0;
        end else begin
            sample_valid_p0 <= r_resp_buffer;
            if (r_resp_buffer) begin
                sample_ts_p0   <= timestamp;
                sample_base_p0 <= skid_rdata[95:32];
            end

            sample_valid_p1 <= sample_valid_p0;
            if (sample_valid_p0)
                sample_lat_p1 <= sample_ts_p0 - sample_base_p0;

            if (sample_valid_p1) begin
                avg_lat_sum   <= avg_lat_sum   + sample_lat_p1;
                avg_lat_count <= avg_lat_count + 64'd1;
            end
        end
    end

    assign lat_sample_valid = sample_valid_p1;
    assign lat_sample       = sample_lat_p1;

    // ------------------------------------------------------------------
    // Per-state sojourn / visit counters (main FSM + publish FSM)
    //
    // Pipelined for routing: combinational one-hot pulses near each FSM,
    // registered into pulse vectors, then each counter has its own
    // dedicated enable bit (no shared state-decode path). This lets the
    // counters be placed far from the FSM without timing pressure.
    // ------------------------------------------------------------------
    main_state_t mstate_prev;
    pub_state_t  pstate_prev;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            mstate_prev <= M_IDLE;
            pstate_prev <= P_IDLE;
        end else begin
            mstate_prev <= mstate;
            pstate_prev <= pstate;
        end
    end

    // Stage 1: combinational one-hot pulses, gated by enable
    logic [4:0] m_in_now, m_entered_now;
    logic [2:0] p_in_now, p_entered_now;

    always_comb begin
        m_in_now      = '0;
        m_entered_now = '0;
        p_in_now      = '0;
        p_entered_now = '0;
        if (enable) begin
            m_in_now[mstate] = 1'b1;
            if (mstate != mstate_prev) m_entered_now[mstate] = 1'b1;

            p_in_now[pstate] = 1'b1;
            if (pstate != pstate_prev) p_entered_now[pstate] = 1'b1;
        end
    end

    // Stage 2: pipeline registers
    logic [4:0] m_in_d, m_entered_d;
    logic [2:0] p_in_d, p_entered_d;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            m_in_d      <= '0;
            m_entered_d <= '0;
            p_in_d      <= '0;
            p_entered_d <= '0;
        end else begin
            m_in_d      <= m_in_now;
            m_entered_d <= m_entered_now;
            p_in_d      <= p_in_now;
            p_entered_d <= p_entered_now;
        end
    end

    // Stage 3: independent counters per state
    always_ff @(posedge clk) begin
        if (!rstn || enable_rise) begin
            for (int i = 0; i < 5; i++) begin
                main_state_sum[i]   <= 64'd0;
                main_state_count[i] <= 64'd0;
            end
            for (int i = 0; i < 3; i++) begin
                pub_state_sum[i]   <= 64'd0;
                pub_state_count[i] <= 64'd0;
            end
        end else begin
            for (int i = 0; i < 5; i++) begin
                if (m_in_d[i])      main_state_sum[i]   <= main_state_sum[i]   + 64'd1;
                if (m_entered_d[i]) main_state_count[i] <= main_state_count[i] + 64'd1;
            end
            for (int i = 0; i < 3; i++) begin
                if (p_in_d[i])      pub_state_sum[i]   <= pub_state_sum[i]   + 64'd1;
                if (p_entered_d[i]) pub_state_count[i] <= pub_state_count[i] + 64'd1;
            end
        end
    end

endmodule

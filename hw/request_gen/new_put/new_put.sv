import reg_tree_pkg::*;

// ============================================================================
// new_put: split put.sv by ring buffer instead of by AXI direction.
//
// Same module ports and same register offsets as put.sv / simple_put.sv so
// accel.sv wiring, tb_put, and host SW are unaffected.
//
// Internal structure:
//   - req_ring   : owns the request  ring buffer (push entry,
//                  poll head). AXI id[10]=0.
//   - resp_ring  : owns the response ring buffer (poll tail, drain entries,
//                  publish head). AXI id[10]=1.
//   - put_mux    : 2:1 round-robin mux (fair, skip when one side idle).
//                  Slot 0 = req_ring, slot 1 = resp_ring. Routes B/R back
//                  by id[ROUTE_OFFSET=10] (bit 11 is owned by accel.sv's
//                  outer mux for slot routing).
//
// Registers in this V1 are stubs: only the offsets needed to drive the rings
// (enable, base addrs, log2 depths, tail/head ptr addrs, aw/aruser) are
// functional. Histogram, debug, batch and per-state-cycle registers accept
// writes silently and read back zero / stub values to keep host SW probes
// behaving.
// ============================================================================

module new_put #(
    parameter int unsigned BATCH_FIFO_DEPTH = 64
) (
    input clk,
    input rstn,

    input  reg_tree_req_t  tree_req,
    output reg_tree_resp_t tree_resp,

    // Request input (from zipf_generator, put requests only)
    input  logic        req_valid,
    output logic        req_ready,
    input  logic [31:0] req_key,
    input  logic [63:0] req_timestamp,
    input  logic [63:0] timestamp,

    // AXI AW
    output logic        awvalid,
    input  logic        awready,
    output logic [63:0] awaddr,
    output logic [11:0] awid,
    output logic [ 6:0] awuser,
    output logic [ 2:0] awsize,
    output logic [ 1:0] awburst,
    output logic [ 5:0] awatop,

    // AXI W
    output logic         wvalid,
    input  logic         wready,
    output logic [511:0] wdata,
    output logic [ 63:0] wstrb,
    output logic         wlast,

    // AXI B
    input  logic        bvalid,
    output logic        bready,
    input  logic [11:0] bid,

    // AXI AR
    output logic        arvalid,
    input  logic        arready,
    output logic [63:0] araddr,
    output logic [11:0] arid,
    output logic [ 5:0] aruser,

    // AXI R
    input  logic         rvalid,
    output logic         rready,
    input  logic [11:0]  rid,
    input  logic [511:0] rdata
);

    // ------------------------------------------------------------------
    // Constants (mirror simple_put.sv:104-138)
    // ------------------------------------------------------------------
    localparam [63:0] MAGIC = 64'hFEED_FACE;

    localparam int unsigned REG_CTRL                  = 0;
    localparam int unsigned REG_REQ_BASE_ADDR         = 1;
    localparam int unsigned REG_REQ_LOG2_DEPTH        = 2;
    localparam int unsigned REG_REQ_TAIL_ADDR         = 3;
    localparam int unsigned REG_REQ_HEAD_ADDR         = 4;
    localparam int unsigned REG_RESP_BASE_ADDR        = 5;
    localparam int unsigned REG_RESP_LOG2_DEPTH       = 6;
    localparam int unsigned REG_RESP_TAIL_ADDR        = 7;
    localparam int unsigned REG_RESP_HEAD_ADDR        = 8;
    localparam int unsigned REG_AW_USER               = 9;
    localparam int unsigned REG_AR_USER               = 10;

    // Latency histogram (mirrors get.sv:121-127 layout)
    localparam int unsigned HIST_LATENCY_W      = 64;
    localparam int unsigned HIST_NUM_EXACT_BINS = 512;
    localparam int unsigned HIST_SHIFT_W        = (HIST_LATENCY_W <= 1) ? 1 : $clog2(HIST_LATENCY_W);
    localparam int unsigned HIST_RD_ADDR_W      = $clog2(HIST_NUM_EXACT_BINS + 2);

    localparam int unsigned REG_HIST_CLEAR            = 15;
    localparam int unsigned REG_HIST_INIT_DONE        = 16;
    localparam int unsigned REG_HIST_BIN_SHIFT_CFG    = 17;
    localparam int unsigned REG_HIST_RD_ADDR          = 18;
    localparam int unsigned REG_HIST_RD_TRIGGER       = 19;
    localparam int unsigned REG_HIST_RD_DATA_VALID    = 20;
    localparam int unsigned REG_HIST_RD_DATA          = 21;

    localparam int unsigned REG_AVG_LAT_SUM           = 28;
    localparam int unsigned REG_AVG_LAT_COUNT         = 29;

    // Per-state debug counters, laid out as {sum, count} pairs:
    //   32..41 : req_ring  [S_IDLE, S_PUSH, S_WAIT_B, S_POLL, S_WAIT_R]
    //   42..51 : resp main [M_IDLE, M_POLL_TAIL, M_WAIT_TAIL_R, M_DRAIN, M_WAIT_DRAIN_R]
    //   52..57 : resp pub  [P_IDLE, P_PUSH, P_WAIT_B]
    // For state i in region: offset_base + 2*i = sum, +2*i+1 = count.
    localparam int unsigned REG_STAT_BASE             = 32;
    localparam int unsigned REG_STAT_COUNT            = 26;

    // ------------------------------------------------------------------
    // Register file
    // ------------------------------------------------------------------
    logic        reg_enable;
    logic [63:0] reg_req_base_addr;
    logic [ 5:0] reg_req_log2_depth;
    logic [63:0] reg_req_tail_addr;
    logic [63:0] reg_req_head_addr;
    logic [63:0] reg_resp_base_addr;
    logic [ 5:0] reg_resp_log2_depth;
    logic [63:0] reg_resp_tail_addr;
    logic [63:0] reg_resp_head_addr;
    logic [ 6:0] reg_awuser [1:0];   // [0]=ptr txns, [1]=buf txns
    logic [ 5:0] reg_aruser [1:0];   // [0]=ptr txns, [1]=buf txns

    logic [HIST_SHIFT_W-1:0]   reg_hist_bin_shift_cfg;
    logic [HIST_RD_ADDR_W-1:0] reg_hist_rd_addr;

    wire reg_wr = tree_req.valid && tree_req.wr;
    wire hist_clear      = reg_wr && (tree_req.offset == REG_HIST_CLEAR)      && tree_req.wdata[0];
    wire hist_rd_trigger = reg_wr && (tree_req.offset == REG_HIST_RD_TRIGGER) && tree_req.wdata[0];

    always_ff @(posedge clk) begin
        if (!rstn) begin
            reg_enable          <= 0;
            reg_req_base_addr   <= '0;
            reg_req_log2_depth  <= '0;
            reg_req_tail_addr   <= '0;
            reg_req_head_addr   <= '0;
            reg_resp_base_addr  <= '0;
            reg_resp_log2_depth <= '0;
            reg_resp_tail_addr  <= '0;
            reg_resp_head_addr  <= '0;
            reg_awuser[0]       <= '0;
            reg_awuser[1]       <= '0;
            reg_aruser[0]       <= '0;
            reg_aruser[1]       <= '0;
            reg_hist_bin_shift_cfg <= '0;
            reg_hist_rd_addr       <= '0;
        end else if (reg_wr) begin
            case (tree_req.offset)
                REG_CTRL:            reg_enable          <= tree_req.wdata[0];
                REG_REQ_BASE_ADDR:   reg_req_base_addr   <= tree_req.wdata;
                REG_REQ_LOG2_DEPTH:  reg_req_log2_depth  <= tree_req.wdata[5:0];
                REG_REQ_TAIL_ADDR:   reg_req_tail_addr   <= tree_req.wdata;
                REG_REQ_HEAD_ADDR:   reg_req_head_addr   <= tree_req.wdata;
                REG_RESP_BASE_ADDR:  reg_resp_base_addr  <= tree_req.wdata;
                REG_RESP_LOG2_DEPTH: reg_resp_log2_depth <= tree_req.wdata[5:0];
                REG_RESP_TAIL_ADDR:  reg_resp_tail_addr  <= tree_req.wdata;
                REG_RESP_HEAD_ADDR:  reg_resp_head_addr  <= tree_req.wdata;
                REG_AW_USER: begin
                    reg_awuser[0] <= tree_req.wdata[ 6: 0];
                    reg_awuser[1] <= tree_req.wdata[13: 7];
                end
                REG_AR_USER: begin
                    reg_aruser[0] <= tree_req.wdata[ 5: 0];
                    reg_aruser[1] <= tree_req.wdata[11: 6];
                end
                REG_HIST_BIN_SHIFT_CFG: reg_hist_bin_shift_cfg <= tree_req.wdata[HIST_SHIFT_W-1:0];
                REG_HIST_RD_ADDR:       reg_hist_rd_addr       <= tree_req.wdata[HIST_RD_ADDR_W-1:0];
                default: ; // stubbed offsets accept the write silently
            endcase
        end
    end

    logic [63:0] reg_rdata;
    wire [31:0] stat_offset_rel = tree_req.offset - REG_STAT_BASE;
    wire        stat_in_range   = (tree_req.offset >= REG_STAT_BASE) &&
                                  (stat_offset_rel < REG_STAT_COUNT);

    always_comb begin
        case (tree_req.offset)
            REG_CTRL:            reg_rdata = MAGIC;
            REG_REQ_BASE_ADDR:   reg_rdata = reg_req_base_addr;
            REG_REQ_LOG2_DEPTH:  reg_rdata = 64'(reg_req_log2_depth);
            REG_REQ_TAIL_ADDR:   reg_rdata = reg_req_tail_addr;
            REG_REQ_HEAD_ADDR:   reg_rdata = reg_req_head_addr;
            REG_RESP_BASE_ADDR:  reg_rdata = reg_resp_base_addr;
            REG_RESP_LOG2_DEPTH: reg_rdata = 64'(reg_resp_log2_depth);
            REG_RESP_TAIL_ADDR:  reg_rdata = reg_resp_tail_addr;
            REG_RESP_HEAD_ADDR:  reg_rdata = reg_resp_head_addr;
            REG_AW_USER:         reg_rdata = {50'd0, reg_awuser[1], reg_awuser[0]};
            REG_AR_USER:         reg_rdata = {52'd0, reg_aruser[1], reg_aruser[0]};
            REG_HIST_CLEAR:           reg_rdata = '0;
            REG_HIST_INIT_DONE:       reg_rdata = 64'(hist_init_done);
            REG_HIST_BIN_SHIFT_CFG:   reg_rdata = 64'(reg_hist_bin_shift_cfg);
            REG_HIST_RD_ADDR:         reg_rdata = 64'(reg_hist_rd_addr);
            REG_HIST_RD_TRIGGER:      reg_rdata = '0;
            REG_HIST_RD_DATA_VALID:   reg_rdata = 64'(hist_rd_data_valid_q);
            REG_HIST_RD_DATA:         reg_rdata = hist_rd_data_q;
            REG_AVG_LAT_SUM:     reg_rdata = avg_lat_sum;
            REG_AVG_LAT_COUNT:   reg_rdata = avg_lat_count;
            default:             reg_rdata = stat_in_range
                                              ? all_stats[stat_offset_rel[4:0]]
                                              : '0;
        endcase
    end

    always_ff @(posedge clk) begin
        if (!rstn) tree_resp <= '0;
        else begin
            tree_resp.ack   <= tree_req.valid;
            tree_resp.rdata <= reg_rdata;
        end
    end

    // ------------------------------------------------------------------
    // Latency telemetry from resp_ring (read out via REG_AVG_LAT_*)
    // ------------------------------------------------------------------
    logic [63:0] avg_lat_sum;
    logic [63:0] avg_lat_count;
    logic        lat_sample_valid;
    logic [63:0] lat_sample;

    // ------------------------------------------------------------------
    // Latency histogram (512 exact bins + overflow + total).
    // SW reads bins via REG_HIST_RD_ADDR/TRIGGER/DATA and computes
    // p95/p99 by cumulative scan.
    // ------------------------------------------------------------------
    logic                    hist_init_done;
    logic                    hist_rd_data_valid;
    logic [63:0]             hist_rd_data;
    logic                    hist_rd_data_valid_q;
    logic [63:0]             hist_rd_data_q;

    histogram #(
        .LATENCY_W      (HIST_LATENCY_W),
        .COUNTER_W      (64),
        .NUM_EXACT_BINS (HIST_NUM_EXACT_BINS)
    ) u_latency_histogram (
        .clk            (clk),
        .rstn           (rstn),
        .clear          (hist_clear),
        .init_done      (hist_init_done),
        .bin_shift_cfg  (reg_hist_bin_shift_cfg),
        .sample_valid   (lat_sample_valid),
        .sample_latency (lat_sample),
        .rd_addr        (reg_hist_rd_addr),
        .rd_valid       (hist_rd_trigger),
        .rd_data_valid  (hist_rd_data_valid),
        .rd_data        (hist_rd_data)
    );

    // Latch hist read response so SW can poll RD_DATA_VALID then RD_DATA
    // without a race against the hist read pipeline (mirrors corono_stat.sv).
    always_ff @(posedge clk) begin
        if (!rstn || hist_clear) begin
            hist_rd_data_valid_q <= 0;
            hist_rd_data_q       <= '0;
        end else if (hist_rd_trigger) begin
            hist_rd_data_valid_q <= 0;
        end else if (hist_rd_data_valid) begin
            hist_rd_data_valid_q <= 1;
            hist_rd_data_q       <= hist_rd_data;
        end
    end

    // ------------------------------------------------------------------
    // Per-state debug counters from rings, flattened for register read
    // ------------------------------------------------------------------
    logic [63:0] req_state_sum    [5];
    logic [63:0] req_state_count  [5];
    logic [63:0] main_state_sum   [5];
    logic [63:0] main_state_count [5];
    logic [63:0] pub_state_sum    [3];
    logic [63:0] pub_state_count  [3];

    logic [63:0] all_stats [REG_STAT_COUNT];
    for (genvar i = 0; i < 5; i++) begin : gen_stat_req
        assign all_stats[2*i]       = req_state_sum[i];
        assign all_stats[2*i + 1]   = req_state_count[i];
    end
    for (genvar i = 0; i < 5; i++) begin : gen_stat_main
        assign all_stats[10 + 2*i]     = main_state_sum[i];
        assign all_stats[10 + 2*i + 1] = main_state_count[i];
    end
    for (genvar i = 0; i < 3; i++) begin : gen_stat_pub
        assign all_stats[20 + 2*i]     = pub_state_sum[i];
        assign all_stats[20 + 2*i + 1] = pub_state_count[i];
    end

    // ------------------------------------------------------------------
    // Inter-module wires: ring slaves <-> mux <-> external AXI
    // ------------------------------------------------------------------
    logic [1:0]                slv_awvalid;
    logic [1:0]                slv_awready;
    logic [1:0] [63:0]         slv_awaddr;
    logic [1:0] [11:0]         slv_awid;
    logic [1:0] [ 6:0]         slv_awuser;
    logic [1:0] [ 2:0]         slv_awsize;
    logic [1:0] [ 1:0]         slv_awburst;
    logic [1:0] [ 5:0]         slv_awatop;

    logic [1:0]                slv_wvalid;
    logic [1:0]                slv_wready;
    logic [1:0] [511:0]        slv_wdata;
    logic [1:0] [ 63:0]        slv_wstrb;

    logic [1:0]                slv_arvalid;
    logic [1:0]                slv_arready;
    logic [1:0] [63:0]         slv_araddr;
    logic [1:0] [11:0]         slv_arid;
    logic [1:0] [ 6:0]         slv_aruser;
    logic [1:0] [ 2:0]         slv_arsize;
    logic [1:0] [ 1:0]         slv_arburst;

    logic [1:0]                slv_bvalid;
    logic [1:0]                slv_bready;
    logic [1:0] [11:0]         slv_bid;
    logic [1:0] [ 1:0]         slv_bresp;
    logic [1:0] [ 6:0]         slv_buser;

    logic [1:0]                slv_rvalid;
    logic [1:0]                slv_rready;
    logic [1:0] [11:0]         slv_rid;
    logic [1:0] [511:0]        slv_rdata;
    logic [1:0] [ 1:0]         slv_rresp;
    logic [1:0] [ 6:0]         slv_ruser;

    // ------------------------------------------------------------------
    // req_ring (slot 0)
    // ------------------------------------------------------------------
    req_ring #(
        .BATCH_FIFO_DEPTH(BATCH_FIFO_DEPTH)
    ) u_req_ring (
        .clk            (clk),
        .rstn           (rstn),

        .enable         (reg_enable),
        .req_base_addr  (reg_req_base_addr),
        .req_log2_depth (reg_req_log2_depth),
        .req_head_addr  (reg_req_head_addr),
        .awuser_buf     (reg_awuser[1]),
        .aruser_ptr     (reg_aruser[0]),

        .req_valid      (req_valid),
        .req_ready      (req_ready),
        .req_key        (req_key),
        .req_timestamp  (req_timestamp),

        .awvalid        (slv_awvalid[0]),
        .awready        (slv_awready[0]),
        .awaddr         (slv_awaddr[0]),
        .awid           (slv_awid[0]),
        .awuser         (slv_awuser[0]),
        .awsize         (slv_awsize[0]),
        .awburst        (slv_awburst[0]),
        .awatop         (slv_awatop[0]),

        .wvalid         (slv_wvalid[0]),
        .wready         (slv_wready[0]),
        .wdata          (slv_wdata[0]),
        .wstrb          (slv_wstrb[0]),

        .bvalid         (slv_bvalid[0]),
        .bready         (slv_bready[0]),
        .bid            (slv_bid[0]),
        .bresp          (slv_bresp[0]),
        .buser          (slv_buser[0]),

        .arvalid        (slv_arvalid[0]),
        .arready        (slv_arready[0]),
        .araddr         (slv_araddr[0]),
        .arid           (slv_arid[0]),
        .aruser         (slv_aruser[0]),
        .arsize         (slv_arsize[0]),
        .arburst        (slv_arburst[0]),

        .rvalid         (slv_rvalid[0]),
        .rready         (slv_rready[0]),
        .rid            (slv_rid[0]),
        .rdata          (slv_rdata[0]),
        .rresp          (slv_rresp[0]),
        .ruser          (slv_ruser[0]),

        .state_sum      (req_state_sum),
        .state_count    (req_state_count)
    );

    // ------------------------------------------------------------------
    // resp_ring (slot 1)
    // ------------------------------------------------------------------
    resp_ring u_resp_ring (
        .clk             (clk),
        .rstn            (rstn),

        .enable          (reg_enable),
        .resp_base_addr  (reg_resp_base_addr),
        .resp_log2_depth (reg_resp_log2_depth),
        .resp_tail_addr  (reg_resp_tail_addr),
        .resp_head_addr  (reg_resp_head_addr),
        .awuser_ptr      (reg_awuser[0]),
        .aruser_ptr      (reg_aruser[0]),
        .aruser_buf      (reg_aruser[1]),

        .timestamp        (timestamp),
        .clear_stats      (hist_clear),
        .avg_lat_sum      (avg_lat_sum),
        .avg_lat_count    (avg_lat_count),
        .lat_sample_valid (lat_sample_valid),
        .lat_sample       (lat_sample),

        .awvalid         (slv_awvalid[1]),
        .awready         (slv_awready[1]),
        .awaddr          (slv_awaddr[1]),
        .awid            (slv_awid[1]),
        .awuser          (slv_awuser[1]),
        .awsize          (slv_awsize[1]),
        .awburst         (slv_awburst[1]),
        .awatop          (slv_awatop[1]),

        .wvalid          (slv_wvalid[1]),
        .wready          (slv_wready[1]),
        .wdata           (slv_wdata[1]),
        .wstrb           (slv_wstrb[1]),

        .bvalid          (slv_bvalid[1]),
        .bready          (slv_bready[1]),
        .bid             (slv_bid[1]),
        .bresp           (slv_bresp[1]),
        .buser           (slv_buser[1]),

        .arvalid         (slv_arvalid[1]),
        .arready         (slv_arready[1]),
        .araddr          (slv_araddr[1]),
        .arid            (slv_arid[1]),
        .aruser          (slv_aruser[1]),
        .arsize          (slv_arsize[1]),
        .arburst         (slv_arburst[1]),

        .rvalid          (slv_rvalid[1]),
        .rready          (slv_rready[1]),
        .rid             (slv_rid[1]),
        .rdata           (slv_rdata[1]),
        .rresp           (slv_rresp[1]),
        .ruser           (slv_ruser[1]),

        .main_state_sum   (main_state_sum),
        .main_state_count (main_state_count),
        .pub_state_sum    (pub_state_sum),
        .pub_state_count  (pub_state_count)
    );

    // ------------------------------------------------------------------
    // put_mux: round-robin between slot 0 (req_ring) and slot 1 (resp_ring).
    // If one side is idle the other is granted immediately; the absent side
    // keeps its turn for when it returns. B/R routed by id[10].
    //
    // The mux's tree endpoint is tied off in V1 — software cannot tweak
    // mux_mode at runtime yet. Reset default mux_mode=0 (round-robin).
    // ------------------------------------------------------------------
    logic [ 6:0] mux_mstr_aruser;

    // ROUTE_OFFSET=10 (not 11): the outer axi_priority_mux at accel.sv
    // overrides id[11] for its own slot routing, so we use the next
    // available bit for our internal ring select.
    put_mux #(
        .ID_WIDTH    (12),
        .ROUTE_OFFSET(10),
        .ENDPOINT_ID (8'hFF)   // unused — tree_req tied to '0 below
    ) u_axi_mux (
        .clk          (clk),
        .rstn         (rstn),

        .slv_awvalid  (slv_awvalid),
        .slv_awready  (slv_awready),
        .slv_awaddr   (slv_awaddr),
        .slv_awid     (slv_awid),
        .slv_awuser   (slv_awuser),
        .slv_awsize   (slv_awsize),
        .slv_awburst  (slv_awburst),
        .slv_awatop   (slv_awatop),

        .slv_wvalid   (slv_wvalid),
        .slv_wready   (slv_wready),
        .slv_wdata    (slv_wdata),
        .slv_wstrb    (slv_wstrb),

        .slv_arvalid  (slv_arvalid),
        .slv_arready  (slv_arready),
        .slv_araddr   (slv_araddr),
        .slv_arid     (slv_arid),
        .slv_aruser   (slv_aruser),
        .slv_arsize   (slv_arsize),
        .slv_arburst  (slv_arburst),

        .slv_bvalid   (slv_bvalid),
        .slv_bready   (slv_bready),
        .slv_bid      (slv_bid),
        .slv_bresp    (slv_bresp),
        .slv_buser    (slv_buser),

        .slv_rvalid   (slv_rvalid),
        .slv_rready   (slv_rready),
        .slv_rid      (slv_rid),
        .slv_rdata    (slv_rdata),
        .slv_rresp    (slv_rresp),
        .slv_ruser    (slv_ruser),

        .mstr_awvalid (awvalid),
        .mstr_awready (awready),
        .mstr_awaddr  (awaddr),
        .mstr_awid    (awid),
        .mstr_awuser  (awuser),
        .mstr_awsize  (awsize),
        .mstr_awburst (awburst),
        .mstr_awatop  (awatop),

        .mstr_wvalid  (wvalid),
        .mstr_wready  (wready),
        .mstr_wdata   (wdata),
        .mstr_wstrb   (wstrb),

        .mstr_arvalid (arvalid),
        .mstr_arready (arready),
        .mstr_araddr  (araddr),
        .mstr_arid    (arid),
        .mstr_aruser  (mux_mstr_aruser),  // 7b -> 6b truncation below
        .mstr_arsize  (),                 // dropped: external AR has no arsize
        .mstr_arburst (),                 // dropped: external AR has no arburst

        .mstr_bvalid  (bvalid),
        .mstr_bready  (bready),
        .mstr_bid     (bid),
        .mstr_bresp   (2'b00),            // tied off — external B has no bresp
        .mstr_buser   (7'b0),             // tied off — external B has no buser

        .mstr_rvalid  (rvalid),
        .mstr_rready  (rready),
        .mstr_rid     (rid),
        .mstr_rdata   (rdata),
        .mstr_rresp   (2'b00),            // tied off — external R has no rresp
        .mstr_ruser   (7'b0),             // tied off — external R has no ruser

        .tree_req     ('0),
        .tree_resp    ()
    );

    assign aruser = mux_mstr_aruser[5:0];
    assign wlast  = 1'b1;

endmodule

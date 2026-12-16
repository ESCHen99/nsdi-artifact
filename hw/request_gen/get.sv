import reg_tree_pkg::*;

module get #(
    parameter P0_STAGES = 0,
    parameter int unsigned BATCH_FIFO_DEPTH = 64
) (
    input clk,
    input rstn,

    input  reg_tree_req_t  tree_req,
    output reg_tree_resp_t tree_resp,

    // Request input (from zipf_generator, get requests only)
    input  logic        req_valid,
    output logic        req_ready,
    input  logic [31:0] req_key,
    input  logic [63:0] req_timestamp,
    input  logic [63:0] timestamp,

    // =========================================
    // AXI AW channel
    // =========================================
    output logic awvalid,
    input  logic awready,
    output logic [63:0] awaddr,
    output logic [11:0] awid,
    output logic [ 6:0] awuser,
    output logic [ 2:0] awsize,
    output logic [ 1:0] awburst,
    output logic [ 5:0] awatop,

    // =========================================
    // AXI W channel
    // =========================================
    output logic wvalid,
    input  logic wready,
    output logic [511:0] wdata,
    output logic [ 63:0] wstrb,
    output logic wlast,

    // =========================================
    // AXI B channel
    // =========================================
    input  logic bvalid,
    output logic bready,
    input  logic [11:0] bid,

    // =========================================
    // AXI AR channel
    // =========================================
    output logic arvalid,
    input  logic arready,
    output logic [63:0] araddr,
    output logic [11:0] arid,
    output logic [ 5:0] aruser,

    // =========================================
    // AXI R channel
    // =========================================
    input  logic rvalid,
    output logic rready,
    input  logic [11:0] rid,
    input  logic [511:0] rdata
);

    // =========================================
    // Register Map
    // =========================================
    // OFFSET  NAME                 R/W  DESCRIPTION
    // 0       CTRL/MAGIC           RW   write: bit[0] = enable; read: MAGIC
    // 1       TABLE_BASE_ADDR      RW   base address of HashT in host memory
    // 2       NUM_BUCKETS_POWER    RW   log2(number of buckets)
    // 3       SLOTS_PER_BUCKET_POW RW   log2(slots per bucket)
    // 4       SLOT_KEY_LINES       RW   cache lines per slot key
    // 5       SLOT_DATA_LINES      RW   cache lines per slot data
    // 6       AW_USER              RW   awuser: [6:0]=AW_USER[0] (lock txns), [13:7]=AW_USER[1] (unused)
    // 7       AR_USER              RW   aruser: [5:0]=AR_USER[0] (lock txns), [11:6]=AR_USER[1] (data read txns)
    // 8       SWAP_VALUE           RW   [15:0] CAS swap value
    // 9       COMP_VALUE           RW   [15:0] CAS compare value
    // 10      AWSIZE               RW   [2:0] awsize for CAS
    // 11      AWBURST              RW   [1:0] awburst for CAS
    // 12      AWATOP               RW   [5:0] awatop for CAS
    // 13      WSTRB                RW   [63:0] wstrb for CAS
    // 14      RELEASE_VALUE        RW   [63:0] value written on lock release
    // 15      HIST_CLEAR           W    write bit[0]=1 to clear and restart histogram
    // 16      HIST_INIT_DONE       R    histogram startup/clear scrub complete
    // 17      HIST_BIN_SHIFT_CFG   RW   histogram latency right shift for the next run
    // 18      HIST_RD_ADDR         RW   histogram read address
    // 19      HIST_RD_TRIGGER      W    write bit[0]=1 to start a histogram read
    // 20      HIST_RD_DATA_VALID   R    latched histogram read response valid
    // 21      HIST_RD_DATA         R    latched histogram read response data
    // 22      DEBUG_STATUS         R    packed FSM/handshake/counter snapshot
    // 23      DEBUG_LOCK_ADDR      R    sampled snap_lock_addr
    // 24      DEBUG_KEY_ADDR       R    sampled snap_key_addr
    // 25      DEBUG_DATA_ADDR      R    sampled snap_data_addr
    // 26      DEBUG_REQ_META       R    {snap_timestamp[31:0], snap_key[31:0]}
    // 27      AVG_LAT_SUM          R    running sum of all latencies (cleared by HIST_CLEAR)
    // 28      AVG_LAT_COUNT        R    running count of latency samples
    // =========================================

    localparam [63:0] MAGIC       = 64'hCAFE_BABE;
    localparam int unsigned REG_CTRL                 = 0;
    localparam int unsigned REG_TABLE_BASE_ADDR      = 1;
    localparam int unsigned REG_NUM_BUCKETS_POWER    = 2;
    localparam int unsigned REG_SLOTS_PER_BUCKET_POW = 3;
    localparam int unsigned REG_SLOT_KEY_LINES       = 4;
    localparam int unsigned REG_SLOT_DATA_LINES      = 5;
    localparam int unsigned REG_AW_USER              = 6;
    localparam int unsigned REG_AR_USER              = 7;
    localparam int unsigned REG_SWAP_VALUE           = 8;
    localparam int unsigned REG_COMP_VALUE           = 9;
    localparam int unsigned REG_AWSIZE               = 10;
    localparam int unsigned REG_AWBURST              = 11;
    localparam int unsigned REG_AWATOP               = 12;
    localparam int unsigned REG_WSTRB                = 13;
    localparam int unsigned REG_RELEASE_VALUE        = 14;
    localparam int unsigned HIST_LATENCY_W      = 64;
    localparam int unsigned HIST_SHIFT_W        = ((HIST_LATENCY_W <= 1) ? 1 : $clog2(HIST_LATENCY_W));
    localparam int unsigned HIST_NUM_EXACT_BINS = 512;
    localparam int unsigned HIST_RD_ADDR_W      = $clog2(HIST_NUM_EXACT_BINS + 2);
    localparam int unsigned REG_HIST_CLEAR         = 15;
    localparam int unsigned REG_HIST_INIT_DONE     = 16;
    localparam int unsigned REG_HIST_BIN_SHIFT_CFG = 17;
    localparam int unsigned REG_HIST_RD_ADDR       = 18;
    localparam int unsigned REG_HIST_RD_TRIGGER    = 19;
    localparam int unsigned REG_HIST_RD_DATA_VALID = 20;
    localparam int unsigned REG_HIST_RD_DATA       = 21;
    localparam int unsigned REG_DEBUG_STATUS       = 22;
    localparam int unsigned REG_DEBUG_LOCK_ADDR    = 23;
    localparam int unsigned REG_DEBUG_KEY_ADDR     = 24;
    localparam int unsigned REG_DEBUG_DATA_ADDR    = 25;
    localparam int unsigned REG_DEBUG_REQ_META     = 26;
    localparam int unsigned REG_AVG_LAT_SUM       = 27;
    localparam int unsigned REG_AVG_LAT_COUNT     = 28;
    localparam [11:0] AXI_ID_LOCK_TEST = 12'h001;
    localparam [11:0] AXI_ID_CAS       = 12'h002;
    localparam [11:0] AXI_ID_READ      = 12'h003;
    localparam [11:0] AXI_ID_RELEASE   = 12'h004;
    localparam [ 2:0] RELEASE_AWSIZE   = 3'b011; // 8-byte write (lock word size)
    localparam [63:0] RELEASE_WSTRB    = 64'h0000_0000_0000_00FF;
    localparam AW_W = 64 + 12 + 7 + 3 + 2 + 6;
    localparam W_W  = 512 + 64 + 1;
    localparam B_W  = 12;
    localparam AR_W = 64 + 12 + 6;
    localparam R_W  = 12 + 512;

    logic        reg_enable;
    logic [63:0] reg_table_base_addr;
    logic [ 5:0] reg_num_buckets_power;
    logic [ 5:0] reg_slots_per_bucket_pow;
    logic [ 3:0] reg_slot_key_lines;
    logic [ 3:0] reg_slot_data_lines;
    logic [ 6:0] reg_awuser [1:0];
    logic [ 5:0] reg_aruser [1:0];


    logic [15:0] reg_swap_value;
    logic [15:0] reg_comp_value;
    logic [ 2:0] reg_awsize;
    logic [ 1:0] reg_awburst;
    logic [ 5:0] reg_awatop;
    logic [63:0] reg_wstrb;
    logic [63:0] reg_release_value;
    logic [HIST_SHIFT_W-1:0] reg_hist_bin_shift_cfg;
    logic [HIST_RD_ADDR_W-1:0] reg_hist_rd_addr;
    logic reg_hist_rd_data_valid;
    logic [63:0] reg_hist_rd_data;
    logic [63:0] reg_debug_status;
    logic [63:0] reg_debug_lock_addr;
    logic [63:0] reg_debug_key_addr;
    logic [63:0] reg_debug_data_addr;
    logic [63:0] reg_debug_req_meta;

    logic hist_init_done;
    logic hist_rd_data_valid;
    logic [63:0] hist_rd_data;

    wire reg_wr = tree_req.valid && tree_req.wr;
    wire hist_clear      = reg_wr && (tree_req.offset == REG_HIST_CLEAR) && tree_req.wdata[0];
    wire hist_rd_trigger = reg_wr && (tree_req.offset == REG_HIST_RD_TRIGGER) && tree_req.wdata[0];

    always_ff @(posedge clk) begin
        if (!rstn) begin
            reg_enable               <= 0;
            reg_table_base_addr      <= '0;
            reg_num_buckets_power    <= 6'd12;
            reg_slots_per_bucket_pow <= 6'd5;
            reg_slot_key_lines       <= 4'd1;
            reg_slot_data_lines      <= 4'd2;
            reg_awuser[0]            <= '0;
            reg_awuser[1]            <= '0;
            reg_aruser[0]            <= '0;
            reg_aruser[1]            <= '0;
            reg_swap_value           <= '0;
            reg_comp_value           <= '0;
            reg_awsize               <= '0;
            reg_awburst              <= '0;
            reg_awatop               <= '0;
            reg_wstrb                <= '0;
            reg_release_value        <= '0;
            reg_hist_bin_shift_cfg   <= '0;
            reg_hist_rd_addr         <= '0;
        end else if (reg_wr) begin
            case (tree_req.offset)
                REG_CTRL:                 reg_enable               <= tree_req.wdata[0];
                REG_TABLE_BASE_ADDR:      reg_table_base_addr      <= tree_req.wdata;
                REG_NUM_BUCKETS_POWER:    reg_num_buckets_power    <= tree_req.wdata[5:0];
                REG_SLOTS_PER_BUCKET_POW: reg_slots_per_bucket_pow <= tree_req.wdata[5:0];
                REG_SLOT_KEY_LINES:       reg_slot_key_lines       <= tree_req.wdata[3:0];
                REG_SLOT_DATA_LINES:      reg_slot_data_lines      <= tree_req.wdata[3:0];
                REG_AW_USER: begin reg_awuser[0] <= tree_req.wdata[ 6: 0]; reg_awuser[1] <= tree_req.wdata[13: 7]; end
                REG_AR_USER: begin reg_aruser[0] <= tree_req.wdata[ 5: 0]; reg_aruser[1] <= tree_req.wdata[11: 6]; end
                REG_SWAP_VALUE:           reg_swap_value           <= tree_req.wdata;
                REG_COMP_VALUE:           reg_comp_value           <= tree_req.wdata;
                REG_AWSIZE:               reg_awsize               <= tree_req.wdata;
                REG_AWBURST:              reg_awburst              <= tree_req.wdata;
                REG_AWATOP:               reg_awatop               <= tree_req.wdata;
                REG_WSTRB:                reg_wstrb                <= tree_req.wdata;
                REG_RELEASE_VALUE:        reg_release_value        <= tree_req.wdata;
                REG_HIST_BIN_SHIFT_CFG: reg_hist_bin_shift_cfg <= tree_req.wdata[HIST_SHIFT_W-1:0];
                REG_HIST_RD_ADDR:       reg_hist_rd_addr       <= tree_req.wdata[HIST_RD_ADDR_W-1:0];
                default: ;
            endcase
        end
    end

    logic [63:0] reg_rdata;

    always_comb begin
        reg_rdata = 64'hDEAD_BEEF;
        case (tree_req.offset)
            REG_CTRL:                 reg_rdata = MAGIC;
            REG_TABLE_BASE_ADDR:      reg_rdata = reg_table_base_addr;
            REG_NUM_BUCKETS_POWER:    reg_rdata = 64'(reg_num_buckets_power);
            REG_SLOTS_PER_BUCKET_POW: reg_rdata = 64'(reg_slots_per_bucket_pow);
            REG_SLOT_KEY_LINES:       reg_rdata = 64'(reg_slot_key_lines);
            REG_SLOT_DATA_LINES:      reg_rdata = 64'(reg_slot_data_lines);
            REG_AW_USER:              reg_rdata = {50'd0, reg_awuser[1], reg_awuser[0]};
            REG_AR_USER:              reg_rdata = {52'd0, reg_aruser[1], reg_aruser[0]};
            REG_SWAP_VALUE:           reg_rdata = reg_swap_value;
            REG_COMP_VALUE:           reg_rdata = reg_comp_value;
            REG_AWSIZE:               reg_rdata = reg_awsize;
            REG_AWBURST:              reg_rdata = reg_awburst;
            REG_AWATOP:               reg_rdata = reg_awatop;
            REG_WSTRB:                reg_rdata = reg_wstrb;
            REG_RELEASE_VALUE:        reg_rdata = reg_release_value;
            REG_HIST_CLEAR:         reg_rdata = '0;
            REG_HIST_INIT_DONE:     reg_rdata = 64'(hist_init_done);
            REG_HIST_BIN_SHIFT_CFG: reg_rdata = 64'(reg_hist_bin_shift_cfg);
            REG_HIST_RD_ADDR:       reg_rdata = 64'(reg_hist_rd_addr);
            REG_HIST_RD_TRIGGER:    reg_rdata = '0;
            REG_HIST_RD_DATA_VALID: reg_rdata = 64'(reg_hist_rd_data_valid);
            REG_HIST_RD_DATA:       reg_rdata = reg_hist_rd_data;
            REG_DEBUG_STATUS:       reg_rdata = reg_debug_status;
            REG_DEBUG_LOCK_ADDR:    reg_rdata = reg_debug_lock_addr;
            REG_DEBUG_KEY_ADDR:     reg_rdata = reg_debug_key_addr;
            REG_DEBUG_DATA_ADDR:    reg_rdata = reg_debug_data_addr;
            REG_DEBUG_REQ_META:     reg_rdata = reg_debug_req_meta;
            REG_AVG_LAT_SUM:        reg_rdata = reg_avg_lat_sum;
            REG_AVG_LAT_COUNT:      reg_rdata = reg_avg_lat_count;
            default: ;
        endcase
    end

    always_ff @(posedge clk) begin
        if (!rstn) tree_resp <= '0;
        else begin
            tree_resp.ack   <= tree_req.valid;
            tree_resp.rdata <= reg_rdata;
        end
    end

    always_ff @(posedge clk) begin
        if (!rstn) begin
            reg_hist_rd_data_valid <= 0;
            reg_hist_rd_data       <= '0;
        end else begin
            if (hist_clear || hist_rd_trigger)
                reg_hist_rd_data_valid <= 0;

            if (hist_clear)
                reg_hist_rd_data <= '0;

            if (hist_rd_data_valid) begin
                reg_hist_rd_data_valid <= 1;
                reg_hist_rd_data       <= hist_rd_data;
            end
        end
    end

    // =========================================
    // Batch input FIFO
    // =========================================
    // Decouples the external req_* handshake from the SM and address
    // pipeline.  Without this, a stalled get back-pressures the shared
    // zipf request stream and head-of-line blocks any puts queued behind
    // it (zipf_requests has a single output port; demux is in accel.sv).
    //
    // Cleared on enable rising edge (matches put.sv) so a re-enable
    // starts with an empty queue.
    logic reg_enable_prev;
    always_ff @(posedge clk) begin
        if (!rstn) reg_enable_prev <= 0;
        else       reg_enable_prev <= reg_enable;
    end
    wire enable_rise = reg_enable && !reg_enable_prev;

    localparam int unsigned BATCH_ENTRY_W = 32 + 64;

    logic                     batch_push;
    logic                     batch_pop;
    logic [BATCH_ENTRY_W-1:0] batch_rdata;
    logic                     batch_empty;
    logic                     batch_full;

    fifo #(
        .WIDTH(BATCH_ENTRY_W),
        .DEPTH(BATCH_FIFO_DEPTH),
        .REG_OUT(1)
    ) u_batch_fifo (
        .clk(clk),
        .rstn(rstn && !enable_rise),
        .push(batch_push),
        .pop(batch_pop),
        .data_wr({req_timestamp, req_key}),
        .data_rd(batch_rdata),
        .empty(batch_empty),
        .full(batch_full)
    );

    wire [31:0] batch_key       = batch_rdata[31:0];
    wire [63:0] batch_timestamp = batch_rdata[95:32];

    // Drip one request from the FIFO into the address pipeline only when
    // the SM has consumed the previous result (state==SM_IDLE) and the
    // pipeline has fully drained (!addr_pipe_busy).  This preserves the
    // existing single-in-flight invariant downstream of the FIFO.
    wire pipe_fire = reg_enable && !batch_empty && (state == SM_IDLE) && !addr_pipe_busy;

    // Drain mode: when idling with reg_enable=0, drop incoming requests
    // and pop any leftover FIFO entries so the shared zipf request
    // stream upstream stays unblocked.
    wire drain_mode = !reg_enable;

    assign batch_push = req_valid && req_ready && !drain_mode;
    assign batch_pop  = drain_mode ? !batch_empty : pipe_fire;

    // =========================================
    // Address pipeline (5 stages)
    // =========================================

    logic        p4_valid;
    logic [63:0] p4_lock_addr;
    logic [63:0] p4_key_addr;
    logic [63:0] p4_data_addr;
    logic [31:0] p4_key;
    logic [63:0] p4_timestamp;
    logic        addr_pipe_busy;

    addr_pipeline #(
        .P0_STAGES(P0_STAGES)
    ) u_addr_pipe (
        .clk              (clk),
        .rstn             (rstn),
        .req_valid        (pipe_fire),
        .req_key          (batch_key),
        .req_timestamp    (batch_timestamp),
        .table_base_addr  (reg_table_base_addr),
        .num_buckets_power(reg_num_buckets_power),
        .slots_per_bucket_pow(reg_slots_per_bucket_pow),
        .slot_key_lines   (reg_slot_key_lines),
        .slot_data_lines  (reg_slot_data_lines),
        .out_valid        (p4_valid),
        .lock_addr        (p4_lock_addr),
        .key_addr         (p4_key_addr),
        .data_addr        (p4_data_addr),
        .out_key          (p4_key),
        .out_timestamp    (p4_timestamp),
        .pipe_busy        (addr_pipe_busy)
    );

    //==================================
    // Capture p4
    //==================================

    logic [63:0] snap_lock_addr;
    logic [63:0] snap_key_addr;
    logic [63:0] snap_data_addr;
    logic [31:0] snap_key;
    logic [63:0] snap_timestamp;

    always_ff @(posedge clk) begin
        if(state == SM_IDLE) begin
            snap_lock_addr  <= p4_lock_addr;
            snap_key_addr   <= p4_key_addr;
            snap_data_addr  <= p4_data_addr;
            snap_key        <= p4_key;
            snap_timestamp  <= p4_timestamp;
        end
    end

    //==================================
    // AXI Skid Buffers
    //==================================

    logic        skid_awvalid;
    logic        skid_awready;
    logic [63:0] skid_awaddr;
    logic [11:0] skid_awid;
    logic [ 6:0] skid_awuser;
    logic [ 2:0] skid_awsize;
    logic [ 1:0] skid_awburst;
    logic [ 5:0] skid_awatop;

    logic         skid_wvalid;
    logic         skid_wready;
    logic [511:0] skid_wdata;
    logic [ 63:0] skid_wstrb;
    logic         skid_wlast;

    logic        skid_bvalid;
    logic        skid_bready;
    logic [11:0] skid_bid;

    logic        skid_arvalid;
    logic        skid_arready;
    logic [63:0] skid_araddr;
    logic [11:0] skid_arid;
    logic [ 5:0] skid_aruser;

    logic         skid_rvalid;
    logic         skid_rready;
    logic [11:0]  skid_rid;
    logic [511:0] skid_rdata;

    skid_buffer #(.WIDTH(AW_W)) u_skid_aw (
        .clk     (clk),
        .rstn    (rstn),
        .s_valid (skid_awvalid),
        .s_ready (skid_awready),
        .s_data  ({skid_awaddr, skid_awid, skid_awuser, skid_awsize, skid_awburst, skid_awatop}),
        .m_valid (awvalid),
        .m_ready (awready),
        .m_data  ({awaddr, awid, awuser, awsize, awburst, awatop})
    );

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

    skid_buffer #(.WIDTH(AR_W)) u_skid_ar (
        .clk     (clk),
        .rstn    (rstn),
        .s_valid (skid_arvalid),
        .s_ready (skid_arready),
        .s_data  ({skid_araddr, skid_arid, skid_aruser}),
        .m_valid (arvalid),
        .m_ready (arready),
        .m_data  ({araddr, arid, aruser})
    );

    skid_buffer #(.WIDTH(R_W)) u_skid_r (
        .clk     (clk),
        .rstn    (rstn),
        .s_valid (rvalid),
        .s_ready (rready),
        .s_data  ({rid, rdata}),
        .m_valid (skid_rvalid),
        .m_ready (skid_rready),
        .m_data  ({skid_rid, skid_rdata})
    );

    //==================================
    // SM
    //==================================

    typedef enum {
        SM_IDLE,
        SM_LOCK_TEST,
        SM_LOCK_TEST_ACK,
        SM_LOCK_TEST_AND_SET_AW_W,
        SM_LOCK_TEST_AND_SET_RB,
        SM_READ,
        SM_READ_ACK,
        SM_RELEASE,
        SM_RELEASE_ACK} STATE_t;

    STATE_t state, next_state;
    wire lock_test_r_match = skid_rvalid && skid_rready && skid_rid == AXI_ID_LOCK_TEST;
    wire read_r_match      = skid_rvalid && skid_rready && skid_rid == AXI_ID_READ;
    wire cas_r_match       = skid_rvalid && skid_rready && skid_rid == AXI_ID_CAS;
    wire cas_b_match       = skid_bvalid && skid_bready && skid_bid == AXI_ID_CAS;
    wire release_b_match   = skid_bvalid && skid_bready && skid_bid == AXI_ID_RELEASE;

    always_ff @(posedge clk) begin
        if(!rstn) state <= SM_IDLE;
        else state <= next_state;
    end

    always_comb begin
        next_state = state;
        case(state)
            SM_IDLE: begin
                if(reg_enable && p4_valid) next_state = SM_LOCK_TEST;
            end
            SM_LOCK_TEST: begin
                if(skid_arvalid && skid_arready) next_state = SM_LOCK_TEST_ACK;
            end
            SM_LOCK_TEST_ACK: begin
                if(lock_test_r_match) begin
                    if(skid_rdata[15:0] == reg_comp_value) next_state = SM_LOCK_TEST_AND_SET_AW_W;
                    else next_state = SM_LOCK_TEST;
                end
            end
            SM_LOCK_TEST_AND_SET_AW_W: begin
                // Both AW and W accepted.
                if(wr_done) next_state = SM_LOCK_TEST_AND_SET_RB;
            end
            SM_LOCK_TEST_AND_SET_RB: begin
                if(cas_done) begin
                    // TODO: check success logic
                    if(cas_success) next_state = SM_READ;
                    else next_state = SM_LOCK_TEST;
                end
            end
            SM_READ: begin
                if(rd_counter == 0 && skid_arready && skid_arvalid) next_state = SM_READ_ACK;
            end
            SM_READ_ACK: begin
                if(rd_ack == 0 && read_r_match) next_state = SM_RELEASE;
            end
            SM_RELEASE: begin
                if(wr_done) next_state = SM_RELEASE_ACK;
            end
            SM_RELEASE_ACK: begin
                if(release_b_match) next_state = SM_IDLE;
            end
        endcase
    end

    //==================================
    // CAS specifics
    //==================================

    logic cas_r_ack;
    logic cas_b_ack;
    always_ff @(posedge clk) begin
        if(!rstn) begin
            cas_r_ack <= 0;
            cas_b_ack <= 0;
        end else begin
            if(state == SM_LOCK_TEST_AND_SET_RB) begin
                if(cas_r_match) cas_r_ack <= 1;
                if(cas_b_match) cas_b_ack <= 1;
            end else begin
                cas_r_ack <= 0;
                cas_b_ack <= 0;
            end
        end
    end

    wire cas_r_done = cas_r_ack || cas_r_match;
    wire cas_b_done = cas_b_ack || cas_b_match;
    wire cas_done = cas_r_done && cas_b_done;

    logic [63:0] cas_rd_old;
    always_ff @(posedge clk) begin
        if(state == SM_LOCK_TEST_AND_SET_RB) if(cas_r_match) cas_rd_old <= skid_rdata[63:0];
    end

    wire cas_success = (cas_r_ack && cas_rd_old[15:0] == reg_comp_value) ||
                       (cas_r_match && skid_rdata[15:0] == reg_comp_value);

    //==================================
    // Read DATA specifics
    //==================================

    logic [15:0] rd_counter;
    logic [15:0] rd_ack;
    wire [15:0] rd_count_init = {12'd0, reg_slot_data_lines} - 16'd1;
    always_ff @(posedge clk) begin
        if(!rstn) begin
            rd_counter <= '0;
        end else if(state == SM_READ) begin
            if(skid_arvalid && skid_arready && rd_counter != 0) rd_counter <= rd_counter - 1;
        end else begin
            rd_counter <= rd_count_init;
        end
    end

    always_ff @(posedge clk) begin
        if(!rstn) begin
            rd_ack <= '0;
        end else if(state == SM_READ || state == SM_READ_ACK) begin
            if(read_r_match && rd_ack != 0) rd_ack <= rd_ack - 1;
        end else begin
            rd_ack <= rd_count_init;
        end
    end

    logic [63:0] rd_data_addr;
    always_ff @(posedge clk) begin
        if(state == SM_READ) begin
            if(skid_arvalid && skid_arready) rd_data_addr <= rd_data_addr + 64;
        end else rd_data_addr <= snap_data_addr;
    end


    //==================================
    // AW+W Async
    //==================================

    logic aw_ack, w_ack;
    wire aw_done = aw_ack || (skid_awvalid && skid_awready);
    wire w_done  = w_ack || (skid_wvalid && skid_wready);
    wire wr_done = aw_done && w_done;
    always_ff @(posedge clk) begin
        if(!rstn) begin
            aw_ack <= 0;
            w_ack  <= 0;
        end else begin
            if(state == SM_LOCK_TEST_AND_SET_AW_W || state == SM_RELEASE) begin
                if(wr_done) begin
                    aw_ack <= 0;
                    w_ack <= 0;
                end else begin
                    if(aw_done) aw_ack <= 1;
                    if(w_done) w_ack <= 1;
                end
            end else begin
                aw_ack <= 0;
                w_ack <= 0;
            end
        end
    end

    //==================================
    // OUTPUTS
    //==================================

    assign req_ready = drain_mode || !batch_full;
    assign skid_awvalid  = !aw_ack && (state == SM_LOCK_TEST_AND_SET_AW_W || state == SM_RELEASE);
    assign skid_awaddr   = snap_lock_addr;
    assign skid_awid     = (state == SM_LOCK_TEST_AND_SET_AW_W) ? AXI_ID_CAS : AXI_ID_RELEASE;
    assign skid_awuser   = reg_awuser[0];
    assign skid_awsize   = (state == SM_LOCK_TEST_AND_SET_AW_W) ? reg_awsize  : RELEASE_AWSIZE;
    assign skid_awburst  = (state == SM_LOCK_TEST_AND_SET_AW_W) ? reg_awburst : 2'b00;
    assign skid_awatop   = (state == SM_LOCK_TEST_AND_SET_AW_W) ? reg_awatop  : 6'b000000;
    assign skid_wvalid   = !w_ack && (state == SM_LOCK_TEST_AND_SET_AW_W || state == SM_RELEASE);
    // CAS packing: compare value in [63:0], swap value in [127:64]
    assign skid_wdata    = (state == SM_LOCK_TEST_AND_SET_AW_W) ? (reg_swap_value << 64) | (reg_comp_value) : {448'd0, reg_release_value};
    assign skid_wstrb    = (state == SM_LOCK_TEST_AND_SET_AW_W) ? reg_wstrb : RELEASE_WSTRB;
    assign skid_wlast    = 1'b1;
    assign skid_bready   = 1'b1;
    assign skid_arvalid  = (state == SM_LOCK_TEST) || (state == SM_READ);
    assign skid_araddr   = (state == SM_LOCK_TEST) ? snap_lock_addr : rd_data_addr;
    assign skid_arid     = (state == SM_LOCK_TEST) ? AXI_ID_LOCK_TEST : AXI_ID_READ;
    assign skid_aruser   = (state == SM_LOCK_TEST) ? reg_aruser[0] : reg_aruser[1];
    assign skid_rready   = 1'b1;

`ifdef GET_ASSERTIONS
    // Optional simulation-time assertions. Enable with -DGET_ASSERTIONS.
    always_ff @(posedge clk) begin
        if (rstn && reg_wr) begin
            assert (state == SM_IDLE && !addr_pipe_busy)
                else $fatal("get: config write while active");
            assert (reg_slot_data_lines >= 1)
                else $fatal("get: slot_data_lines must be >= 1");
            assert (reg_num_buckets_power <= 32)
                else $fatal("get: num_buckets_power must be <= 32");
            assert (reg_slots_per_bucket_pow <= 32)
                else $fatal("get: slots_per_bucket_pow must be <= 32");
        end
    end

    assert property (@(posedge clk) disable iff(!rstn)
        req_valid && !req_ready |=> req_valid &&
                                   $stable(req_key) &&
                                   $stable(req_timestamp));

    assert property (@(posedge clk) disable iff(!rstn)
        skid_awvalid && !skid_awready |=> skid_awvalid &&
                                           $stable({skid_awaddr, skid_awid, skid_awuser, skid_awsize, skid_awburst, skid_awatop}));

    assert property (@(posedge clk) disable iff(!rstn)
        skid_wvalid && !skid_wready |=> skid_wvalid &&
                                         $stable({skid_wdata, skid_wstrb, skid_wlast}));

    assert property (@(posedge clk) disable iff(!rstn)
        skid_arvalid && !skid_arready |=> skid_arvalid &&
                                           $stable({skid_araddr, skid_arid, skid_aruser}));

    always_ff @(posedge clk) begin
        if (rstn && skid_rvalid && skid_rready) begin
            case (state)
                SM_LOCK_TEST_ACK       : assert (skid_rid == AXI_ID_LOCK_TEST) else $fatal("get: wrong R id in lock test");
                SM_LOCK_TEST_AND_SET_RB: assert (skid_rid == AXI_ID_CAS)       else $fatal("get: wrong R id in CAS");
                SM_READ, SM_READ_ACK   : assert (skid_rid == AXI_ID_READ)      else $fatal("get: wrong R id in data read");
                default                : $fatal("get: unexpected R beat in state %0d", state);
            endcase
        end
    end

    always_ff @(posedge clk) begin
        if (rstn && skid_bvalid && skid_bready) begin
            case (state)
                SM_LOCK_TEST_AND_SET_RB: assert (skid_bid == AXI_ID_CAS)     else $fatal("get: wrong B id in CAS");
                SM_RELEASE_ACK         : assert (skid_bid == AXI_ID_RELEASE) else $fatal("get: wrong B id in release");
                default                : $fatal("get: unexpected B beat in state %0d", state);
            endcase
        end
    end

    always_ff @(posedge clk) begin
        if (rstn && state == SM_RELEASE && skid_awvalid) begin
            assert (skid_awid == AXI_ID_RELEASE)    else $fatal("get: release awid mismatch");
            assert (skid_awsize == RELEASE_AWSIZE)  else $fatal("get: release awsize mismatch");
            assert (skid_awburst == 2'b00)          else $fatal("get: release awburst mismatch");
            assert (skid_awatop == 6'b000000)       else $fatal("get: release awatop mismatch");
            assert (skid_wstrb == RELEASE_WSTRB)    else $fatal("get: release wstrb mismatch");
        end
    end
`endif

    logic        hist_sample_valid_p0;
    logic [63:0] hist_sample_timestamp_p0;
    logic [63:0] hist_sample_base_p0;
    logic        hist_sample_valid_p1;
    logic [63:0] hist_sample_latency_p1;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            hist_sample_valid_p0 <= 1'b0;
            hist_sample_valid_p1 <= 1'b0;
            hist_sample_timestamp_p0 <= '0;
            hist_sample_base_p0 <= '0;
            hist_sample_latency_p1 <= '0;
        end else begin
            hist_sample_valid_p0 <= release_b_match;
            if (release_b_match) begin
                hist_sample_timestamp_p0 <= timestamp;
                hist_sample_base_p0 <= snap_timestamp;
            end

            hist_sample_valid_p1 <= hist_sample_valid_p0;
            if (hist_sample_valid_p0)
                hist_sample_latency_p1 <= hist_sample_timestamp_p0 - hist_sample_base_p0;
        end
    end

    histogram #(
        .LATENCY_W(HIST_LATENCY_W),
        .NUM_EXACT_BINS(HIST_NUM_EXACT_BINS)
    ) latency_histogram (
        .clk(clk),
        .rstn(rstn),
        .clear(hist_clear),
        .init_done(hist_init_done),
        .bin_shift_cfg(reg_hist_bin_shift_cfg),
        .sample_valid(hist_sample_valid_p1),
        .sample_latency(hist_sample_latency_p1),
        .rd_addr(reg_hist_rd_addr),
        .rd_valid(hist_rd_trigger),
        .rd_data_valid(hist_rd_data_valid),
        .rd_data(hist_rd_data)
    );

    //================================
    // Latency Accumulator
    //================================
    // Stage 1: accumulate (decoupled from sample source)
    logic [63:0] acc_lat_sum;
    logic [63:0] acc_lat_count;

    always_ff @(posedge clk) begin
        if (!rstn || hist_clear) begin
            acc_lat_sum   <= '0;
            acc_lat_count <= '0;
        end else if (hist_sample_valid_p1) begin
            acc_lat_sum   <= acc_lat_sum + hist_sample_latency_p1;
            acc_lat_count <= acc_lat_count + 1;
        end
    end

    // Stage 2: snapshot (decoupled from register read mux)
    logic [63:0] reg_avg_lat_sum;
    logic [63:0] reg_avg_lat_count;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            reg_avg_lat_sum   <= '0;
            reg_avg_lat_count <= '0;
        end else begin
            reg_avg_lat_sum   <= acc_lat_sum;
            reg_avg_lat_count <= acc_lat_count;
        end
    end

    always_ff @(posedge clk) begin
        if (!rstn) begin
            reg_debug_status    <= '0;
            reg_debug_lock_addr <= '0;
            reg_debug_key_addr  <= '0;
            reg_debug_data_addr <= '0;
            reg_debug_req_meta  <= '0;
        end else begin
            reg_debug_status <= {
                state[3:0],
                reg_enable,
                addr_pipe_busy,
                p4_valid,
                aw_ack,
                w_ack,
                cas_r_ack,
                cas_b_ack,
                skid_awvalid,
                skid_awready,
                skid_wvalid,
                skid_wready,
                skid_arvalid,
                skid_arready,
                skid_rvalid,
                skid_rready,
                skid_bvalid,
                skid_bready,
                lock_test_r_match,
                read_r_match,
                cas_r_match,
                cas_b_match,
                release_b_match,
                wr_done,
                cas_done,
                rd_ack,
                rd_counter
            };
            reg_debug_lock_addr <= snap_lock_addr;
            reg_debug_key_addr  <= snap_key_addr;
            reg_debug_data_addr <= snap_data_addr;
            reg_debug_req_meta  <= {snap_timestamp[31:0], snap_key};
        end
    end

endmodule

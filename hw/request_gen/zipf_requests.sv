import reg_tree_pkg::*;

// Combined Zipf key + put/get request generator.
//
// Wraps a single big_zipf_alias instance and adds a configurable write-ratio
// LFSR to tag each key with is_put.  Software sets WR_RATIO [0,255]:
//   0   = all GETs
//   255 = all PUTs
//   128 ≈ 50/50
//
// Output is split into two parallel channels (put_*, get_*), each with its
// own 2-deep skid. The alias emits one bundle per fire; the WR_RATIO LFSR
// steers it to one of the two skids by is_put_bit. This removes the
// head-of-line blocking the previous single-skid design had: when PUT
// saturates, only put_skid fills, GET-side keeps flowing.

module zipf_requests #(
    parameter NUM_SEGS = 1024,
    parameter PROB_W   = 16
) (
    input  logic        clk,
    input  logic        rstn,

    input  logic [63:0] glob_timestamp,

    // Register tree — passed through to internal big_zipf_alias
    input  reg_tree_req_t  alias_tree_req,
    output reg_tree_resp_t alias_tree_resp,

    // Register tree — owned: WR_RATIO config
    input  reg_tree_req_t  tree_req,
    output reg_tree_resp_t tree_resp,

    // PUT channel
    output logic        put_valid,
    input  logic        put_ready,
    output logic [31:0] put_key,
    output logic [63:0] put_timestamp,

    // GET channel
    output logic        get_valid,
    input  logic        get_ready,
    output logic [31:0] get_key,
    output logic [63:0] get_timestamp
);

    // =========================================
    // 1. Zipf Alias — key source
    // =========================================
    logic        alias_valid;
    logic        alias_ready;
    logic [31:0] alias_key;
    logic [63:0] alias_timestamp;

    big_zipf_alias_single #(
        .NUM_SEGS(NUM_SEGS),
        .PROB_W  (PROB_W)
    ) u_alias (
        .clk           (clk),
        .rstn          (rstn),
        .glob_timestamp(glob_timestamp),
        .tree_req      (alias_tree_req),
        .tree_resp     (alias_tree_resp),
        .valid         (alias_valid),
        .ready         (alias_ready),
        .is_put        (),              // unused — we generate our own
        .key           (alias_key),
        .timestamp     (alias_timestamp)
    );

    // =========================================
    // 2. Register Interface — WR_RATIO + open-loop / drop counters
    // =========================================
    //
    // OFFSET  NAME              R/W  DESCRIPTION
    // 0       MAGIC             R    64'hD150_A7CA
    // 1       CTRL              RW   bit[0]=open_loop. When 1, alias_ready
    //                                is forced high so the inner big_zipf_alias
    //                                never stalls; bundles whose target
    //                                per-type skid (put_skid / get_skid)
    //                                is full are dropped, counted below.
    // 2       STAT_DROPPED_PUT  R    [63:0] alias-emitted PUT bundles
    //                                dropped because put_skid was full
    // 3       STAT_DROPPED_GET  R    [63:0] alias-emitted GET bundles
    //                                dropped because get_skid was full
    // 4       WR_RATIO          RW   [7:0] write proportion out of 256

    localparam [63:0] MAGIC = 64'hD150_A7CA;

    logic [7:0]  reg_wr_ratio;
    logic        reg_open_loop;
    logic [63:0] dropped_put_count;
    logic [63:0] dropped_get_count;

    wire reg_wr = tree_req.valid && tree_req.wr;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            reg_wr_ratio  <= '0;
            reg_open_loop <= 1'b0;
        end else if (reg_wr) begin
            case (tree_req.offset)
                1: reg_open_loop <= tree_req.wdata[0];
                4: reg_wr_ratio  <= tree_req.wdata[7:0];
                default: ;
            endcase
        end
    end

    logic [63:0] reg_rdata;

    always_comb begin
        reg_rdata = 64'hDEAD_BEEF;
        case (tree_req.offset)
            0: reg_rdata = MAGIC;
            1: reg_rdata = 64'(reg_open_loop);
            2: reg_rdata = dropped_put_count;
            3: reg_rdata = dropped_get_count;
            4: reg_rdata = 64'(reg_wr_ratio);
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

    // =========================================
    // 3. Write-Ratio LFSR
    // =========================================
    // 8-bit Fibonacci LFSR: x^8 + x^6 + x^5 + x^4 + 1
    // Advances each time big_zipf_alias delivers a key.

    logic [7:0] lfsr;

    wire alias_accepted = alias_valid && alias_ready;

    always_ff @(posedge clk) begin
        if (!rstn)
            lfsr <= 8'hA5;
        else if (alias_accepted)
            lfsr <= {lfsr[6:0], lfsr[7] ^ lfsr[5] ^ lfsr[4] ^ lfsr[3]};
    end

    // =========================================
    // 4. Output — Per-type Skid Buffers
    // =========================================
    // The alias emits one tagged bundle per fire; we route it to put_skid
    // or get_skid based on is_put_bit. Each skid drains independently to
    // its consumer, so PUT saturation no longer head-of-line-blocks GETs
    // (and vice versa).

    localparam SKID_W = 32 + 64;  // key + timestamp

    // (&reg_wr_ratio) forces is_put=1 when ratio==8'hFF, since the LFSR
    // never produces 0 so plain `lfsr < 255` would miss one slot per period.
    wire             is_put_bit  = (lfsr < reg_wr_ratio) || (&reg_wr_ratio);
    wire [SKID_W-1:0] skid_data  = {alias_key, alias_timestamp};

    wire put_skid_s_valid = alias_valid &&  is_put_bit;
    wire get_skid_s_valid = alias_valid && !is_put_bit;
    wire put_skid_s_ready;
    wire get_skid_s_ready;

    logic [SKID_W-1:0] put_skid_data;
    logic [SKID_W-1:0] get_skid_data;

    skid_buffer #(.WIDTH(SKID_W)) u_put_skid (
        .clk    (clk),
        .rstn   (rstn),
        .s_valid(put_skid_s_valid),
        .s_ready(put_skid_s_ready),
        .s_data (skid_data),
        .m_valid(put_valid),
        .m_ready(put_ready),
        .m_data (put_skid_data)
    );

    skid_buffer #(.WIDTH(SKID_W)) u_get_skid (
        .clk    (clk),
        .rstn   (rstn),
        .s_valid(get_skid_s_valid),
        .s_ready(get_skid_s_ready),
        .s_data (skid_data),
        .m_valid(get_valid),
        .m_ready(get_ready),
        .m_data (get_skid_data)
    );

    // Closed-loop: back-pressure the alias on whichever skid the current
    //              bundle targets. (Note: HoL at the alias output remains
    //              — a held PUT blocks subsequent GETs at the alias source.
    //              Splitting the alias would fix this; out of scope here.)
    // Open-loop:   never stall the alias; the bundle is presented to its
    //              target skid and dropped silently if that skid is full.
    wire target_ready = is_put_bit ? put_skid_s_ready : get_skid_s_ready;
    assign alias_ready = reg_open_loop ? 1'b1 : target_ready;

    // Per-type drop counters: a bundle is dropped when its target skid
    // is full at the moment the alias presents it. Only meaningful while
    // reg_open_loop=1 (in closed-loop, the gate above prevents the
    // s_valid && !s_ready condition that would constitute a drop).
    wire drop_put = reg_open_loop && put_skid_s_valid && !put_skid_s_ready;
    wire drop_get = reg_open_loop && get_skid_s_valid && !get_skid_s_ready;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            dropped_put_count <= '0;
            dropped_get_count <= '0;
        end else begin
            if (drop_put) dropped_put_count <= dropped_put_count + 1;
            if (drop_get) dropped_get_count <= dropped_get_count + 1;
        end
    end

    assign {put_key, put_timestamp} = put_skid_data;
    assign {get_key, get_timestamp} = get_skid_data;

endmodule

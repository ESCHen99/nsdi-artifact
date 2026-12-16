import reg_tree_pkg::*;

// Pipelined comparison-range CAM.
//
// Same shape as cam_range_pipelined, but the per-entry match function
// is the unsigned range test
//     match[i] = (addr - tbl_tag[i]) < tbl_len[i]
// instead of (addr & tbl_mask[i]) == tbl_tag[i]. tbl_tag[i] is the
// inclusive base of the range, tbl_len[i] is its length in bytes
// (exclusive end). Unsigned subtraction makes the addr<tag case wrap to
// a large value that fails the < tbl_len check, so a single comparison
// suffices.
//
// 4-stage pipeline + output skid:
//   S1: input register (addr, user_in, payload)
//   S2: subtract       (diff[i]  = addr - tbl_tag[i])
//   S3: compare        (match[i] = (diff[i] < tbl_len[i]) && tbl_valid[i])
//   S4: select         (OR-reduce of tbl_user[matched], 2:1 mux vs user_in)
//   skid_buffer        (absorbs up to 1 cycle of downstream stall)
//
// Software guarantees that at most one entry matches; the select stage
// uses an OR-reduce instead of a priority encoder. A simulation
// assertion catches multi-match violations.
//
// Configuration register map:
//   offset 0 : index select
//   offset 1 : len
//   offset 2 : tag
//   offset 3 : {valid, user}
//
// NOTE: tables are read directly from registers at each stage without
// snapshotting. Software must configure the tables during quiescent
// periods (no in-flight requests); otherwise mid-flight requests may
// observe inconsistent table state.

module cam_comp_pipelines
#(
    parameter NUM_ENTRIES = 4,
    parameter USER_WIDTH  = 12,
    parameter PAYLOAD_W   = 1
) (
    input  logic        clk,
    input  logic        rstn,

    // Configuration port
    input  reg_tree_req_t  tree_req,
    output reg_tree_resp_t tree_resp,

    // Lookup pipeline
    input  logic                  s_valid,
    output logic                  s_ready,
    input  logic [63:0]           s_addr,
    input  logic [USER_WIDTH-1:0] s_user_in,
    input  logic [PAYLOAD_W-1:0]  s_payload,

    output logic                  m_valid,
    input  logic                  m_ready,
    output logic [USER_WIDTH-1:0] m_user_out,
    output logic [PAYLOAD_W-1:0]  m_payload
);

    // -------------------------------------------------------
    // Table storage
    // -------------------------------------------------------
    logic [NUM_ENTRIES-1:0][63:0]           tbl_len;
    logic [NUM_ENTRIES-1:0][63:0]           tbl_tag;
    logic [NUM_ENTRIES-1:0][USER_WIDTH-1:0] tbl_user;
    logic [NUM_ENTRIES-1:0]                 tbl_valid;

    logic [$clog2(NUM_ENTRIES)-1:0] cfg_idx;

    wire reg_wr = tree_req.valid && tree_req.wr;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            cfg_idx <= '0;
            for (int i = 0; i < NUM_ENTRIES; i++) begin
                tbl_valid[i] <= 1'b0;
            end
        end else if (reg_wr) begin
            case (tree_req.offset)
                0: cfg_idx          <= tree_req.wdata[$clog2(NUM_ENTRIES)-1:0];
                1: tbl_len[cfg_idx] <= tree_req.wdata;
                2: tbl_tag[cfg_idx] <= tree_req.wdata;
                3: begin
                    tbl_user[cfg_idx]  <= tree_req.wdata[USER_WIDTH-1:0];
                    tbl_valid[cfg_idx] <= tree_req.wdata[USER_WIDTH];
                end
            endcase
        end
    end

    logic [63:0] reg_rdata;
    always_comb begin
        reg_rdata = 64'hDEAD_BEEF;
        case (tree_req.offset)
            0: reg_rdata = 64'(cfg_idx);
            1: reg_rdata = tbl_len[cfg_idx];
            2: reg_rdata = tbl_tag[cfg_idx];
            3: reg_rdata = 64'({tbl_valid[cfg_idx], tbl_user[cfg_idx]});
        endcase
    end

    always_ff @(posedge clk) begin
        if (!rstn) tree_resp <= '0;
        else begin
            tree_resp.ack   <= tree_req.valid;
            tree_resp.rdata <= reg_rdata;
        end
    end

    // -------------------------------------------------------
    // Pipeline stage registers
    // -------------------------------------------------------

    // S1 — input register
    logic                  s1_valid;
    logic [63:0]           s1_addr;
    logic [USER_WIDTH-1:0] s1_user_in;
    logic [PAYLOAD_W-1:0]  s1_payload;

    // S2 — subtract
    logic                          s2_valid;
    logic [USER_WIDTH-1:0]         s2_user_in;
    logic [PAYLOAD_W-1:0]          s2_payload;
    logic [NUM_ENTRIES-1:0][63:0]  s2_diff;

    // S3 — compare
    logic                       s3_valid;
    logic [USER_WIDTH-1:0]      s3_user_in;
    logic [PAYLOAD_W-1:0]       s3_payload;
    logic [NUM_ENTRIES-1:0]     s3_match;

    // S4 — select (output of pipeline; feeds skid)
    logic                  s4_valid;
    logic [USER_WIDTH-1:0] s4_user_out;
    logic [PAYLOAD_W-1:0]  s4_payload;

    // -------------------------------------------------------
    // Backpressure: each stage advances when its destination
    // can accept data this cycle.
    // -------------------------------------------------------
    logic skid_s_ready;

    wire s4_advance = !s4_valid || skid_s_ready;
    wire s3_advance = !s3_valid || s4_advance;
    wire s2_advance = !s2_valid || s3_advance;
    wire s1_advance = !s1_valid || s2_advance;
    assign s_ready  = s1_advance;

    // -------------------------------------------------------
    // S1: input register
    // -------------------------------------------------------
    always_ff @(posedge clk) begin
        if (!rstn) begin
            s1_valid <= 1'b0;
        end else if (s1_advance) begin
            s1_valid    <= s_valid;
            s1_addr     <= s_addr;
            s1_user_in  <= s_user_in;
            s1_payload  <= s_payload;
        end
    end

    // -------------------------------------------------------
    // S2: subtract (unsigned diff[i] = addr - tbl_tag[i])
    // -------------------------------------------------------
    always_ff @(posedge clk) begin
        if (!rstn) begin
            s2_valid <= 1'b0;
        end else if (s2_advance) begin
            s2_valid   <= s1_valid;
            s2_user_in <= s1_user_in;
            s2_payload <= s1_payload;
            for (int i = 0; i < NUM_ENTRIES; i++) begin
                s2_diff[i] <= s1_addr - tbl_tag[i];
            end
        end
    end

    // -------------------------------------------------------
    // S3: compare (diff < len, unsigned)
    // -------------------------------------------------------
    always_ff @(posedge clk) begin
        if (!rstn) begin
            s3_valid <= 1'b0;
        end else if (s3_advance) begin
            s3_valid   <= s2_valid;
            s3_user_in <= s2_user_in;
            s3_payload <= s2_payload;
            for (int i = 0; i < NUM_ENTRIES; i++) begin
                s3_match[i] <= tbl_valid[i] && (s2_diff[i] < tbl_len[i]);
            end
        end
    end

    // -------------------------------------------------------
    // S4: select (single-match guarantee → OR-reduce)
    // -------------------------------------------------------
    logic                  s3_any_match;
    logic [USER_WIDTH-1:0] s3_or_user;

    always_comb begin
        s3_any_match = |s3_match;
        s3_or_user   = '0;
        for (int i = 0; i < NUM_ENTRIES; i++) begin
            if (s3_match[i]) s3_or_user |= tbl_user[i];
        end
    end

    always_ff @(posedge clk) begin
        if (!rstn) begin
            s4_valid <= 1'b0;
        end else if (s4_advance) begin
            s4_valid    <= s3_valid;
            s4_user_out <= s3_any_match ? s3_or_user : s3_user_in;
            s4_payload  <= s3_payload;
        end
    end

    // -------------------------------------------------------
    // Output skid buffer
    // -------------------------------------------------------
    skid_buffer #(.WIDTH(USER_WIDTH + PAYLOAD_W)) u_out_skid (
        .clk    (clk),
        .rstn   (rstn),
        .s_valid(s4_valid),
        .s_ready(skid_s_ready),
        .s_data ({s4_user_out, s4_payload}),
        .m_valid(m_valid),
        .m_ready(m_ready),
        .m_data ({m_user_out, m_payload})
    );

    // -------------------------------------------------------
    // Single-match guarantee (simulation only)
    // -------------------------------------------------------
    // synopsys translate_off
    initial assert (NUM_ENTRIES >= 2) else $fatal(1, "NUM_ENTRIES must be >= 2");

    always_ff @(posedge clk) begin
        if (rstn && s3_valid) begin
            assert ($onehot0(s3_match))
                else $fatal(1, "cam_comp_pipelines: multiple matches violate single-match guarantee");
        end
    end
    // synopsys translate_on

endmodule

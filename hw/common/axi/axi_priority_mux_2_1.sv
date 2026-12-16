// Priority 2:1 AXI mux. Input 0 always has priority over input 1.
// Response routing (B, R) uses 1 ID bit at ROUTE_OFFSET.
//
// Register endpoint:
//   0x00 (R/W): mux_mode — 0: priority arbiter (default), 1: force input 0, 2: force input 1
//   0x01 (RO):  slv0_b_accept_counter — # of B handshakes delivered to slv 0
//   0x02 (RO):  slv1_b_accept_counter — # of B handshakes delivered to slv 1

import reg_tree_pkg::*;

module axi_priority_mux_2_1 #(
    parameter ID_WIDTH      = 12,
    parameter ROUTE_OFFSET  = 0,   // which ID bit selects the slave for B/R demux
    parameter [7:0] ENDPOINT_ID = 8'h00
) (
    input clk,
    input rstn,

    // ============ Slave side (2 ports) ============

    // AW
    input  logic [1:0]                 slv_awvalid,
    output logic [1:0]                 slv_awready,
    input  logic [1:0] [63:0]          slv_awaddr,
    input  logic [1:0] [ID_WIDTH-1:0]  slv_awid,
    input  logic [1:0] [ 6:0]          slv_awuser,
    input  logic [1:0] [ 2:0]          slv_awsize,
    input  logic [1:0] [ 1:0]          slv_awburst,
    input  logic [1:0] [ 5:0]          slv_awatop,

    // W
    input  logic [1:0]                 slv_wvalid,
    output logic [1:0]                 slv_wready,
    input  logic [1:0] [511:0]         slv_wdata,
    input  logic [1:0] [ 63:0]         slv_wstrb,

    // AR
    input  logic [1:0]                 slv_arvalid,
    output logic [1:0]                 slv_arready,
    input  logic [1:0] [63:0]          slv_araddr,
    input  logic [1:0] [ID_WIDTH-1:0]  slv_arid,
    input  logic [1:0] [ 6:0]          slv_aruser,
    input  logic [1:0] [ 2:0]          slv_arsize,
    input  logic [1:0] [ 1:0]          slv_arburst,

    // B
    output logic [1:0]                 slv_bvalid,
    input  logic [1:0]                 slv_bready,
    output logic [1:0] [ID_WIDTH-1:0]  slv_bid,
    output logic [1:0] [1:0]           slv_bresp,
    output logic [1:0] [6:0]           slv_buser,

    // R
    output logic [1:0]                 slv_rvalid,
    input  logic [1:0]                 slv_rready,
    output logic [1:0] [ID_WIDTH-1:0]  slv_rid,
    output logic [1:0] [511:0]         slv_rdata,
    output logic [1:0] [1:0]           slv_rresp,
    output logic [1:0] [6:0]           slv_ruser,

    // ============ Master side (1 port) ============

    // AW
    output logic                    mstr_awvalid,
    input  logic                    mstr_awready,
    output logic [63:0]             mstr_awaddr,
    output logic [ID_WIDTH-1:0]     mstr_awid,
    output logic [ 6:0]             mstr_awuser,
    output logic [ 2:0]             mstr_awsize,
    output logic [ 1:0]             mstr_awburst,
    output logic [ 5:0]             mstr_awatop,

    // W
    output logic                    mstr_wvalid,
    input  logic                    mstr_wready,
    output logic [511:0]            mstr_wdata,
    output logic [ 63:0]            mstr_wstrb,

    // AR
    output logic                    mstr_arvalid,
    input  logic                    mstr_arready,
    output logic [63:0]             mstr_araddr,
    output logic [ID_WIDTH-1:0]     mstr_arid,
    output logic [ 6:0]             mstr_aruser,
    output logic [ 2:0]             mstr_arsize,
    output logic [ 1:0]             mstr_arburst,

    // B
    input  logic                    mstr_bvalid,
    output logic                    mstr_bready,
    input  logic [ID_WIDTH-1:0]     mstr_bid,
    input  logic [1:0]              mstr_bresp,
    input  logic [6:0]              mstr_buser,

    // R
    input  logic                    mstr_rvalid,
    output logic                    mstr_rready,
    input  logic [ID_WIDTH-1:0]     mstr_rid,
    input  logic [511:0]            mstr_rdata,
    input  logic [1:0]              mstr_rresp,
    input  logic [6:0]              mstr_ruser,

    // ============ Register tree ============
    input  reg_tree_req_t           tree_req,
    output reg_tree_resp_t          tree_resp
);

    // =========================================================
    // Register endpoint — mux_mode control
    // =========================================================
    // 0x00: mux_mode (R/W) — 0=priority, 1=force input 0, 2=force input 1

    logic [1:0] mux_mode;

    logic ep_match;
    assign ep_match = tree_req.valid && (tree_req.endpoint == ENDPOINT_ID);

    // B-handshake debug counters (one per slave channel).
    // Cleared only on rstn.
    logic [63:0] slv_b_accept_counter [0:1];
    always_ff @(posedge clk) begin
        if (!rstn) begin
            slv_b_accept_counter[0] <= '0;
            slv_b_accept_counter[1] <= '0;
        end else begin
            for (int i = 0; i < 2; i++) begin
                if (slv_bvalid[i] && slv_bready[i])
                    slv_b_accept_counter[i] <= slv_b_accept_counter[i] + 1;
            end
        end
    end

    logic [63:0] ep_rdata;
    always_comb begin
        case (tree_req.offset)
            8'h00:   ep_rdata = {62'b0, mux_mode};
            8'h01:   ep_rdata = slv_b_accept_counter[0];
            8'h02:   ep_rdata = slv_b_accept_counter[1];
            default: ep_rdata = 64'hDEAD_BEEF_DEAD_BEEF;
        endcase
    end

    always_ff @(posedge clk) begin
        if (!rstn) begin
            mux_mode  <= 2'd0;
            tree_resp <= '0;
        end else begin
            tree_resp.ack   <= ep_match;
            tree_resp.rdata <= ep_rdata;
            if (ep_match && tree_req.wr) begin
                case (tree_req.offset)
                    8'h00: mux_mode <= tree_req.wdata[1:0];
                    default: ;
                endcase
            end
        end
    end

    // =========================================================
    // AW + W mux (priority: input 0 wins)
    // =========================================================

    localparam AW_WIDTH = 64 + ID_WIDTH + 7 + 3 + 2 + 6;
    localparam W_WIDTH  = 512 + 64;

    logic                int_awvalid, int_awready;
    logic [AW_WIDTH-1:0] int_awdata;
    logic                int_wvalid, int_wready;
    logic [W_WIDTH-1:0]  int_wdata;

    // --- AW+W arbiter (registered for AXI stability) ---

    logic aw_arb_idx;
    logic aw_sel;

    // Priority evaluation: prefer 0, park at 0 when idle
    always_comb begin
        case (mux_mode)
            2'd1:    aw_sel = 0;
            2'd2:    aw_sel = 1;
            default: begin
                if (slv_awvalid[0] && slv_wvalid[0])      aw_sel = 0;
                else if (slv_awvalid[1] && slv_wvalid[1])  aw_sel = 1;
                else                                        aw_sel = 0;
            end
        endcase
    end

    // Switch only when current input is idle or transaction completes.
    // Staying put when current input has valid guarantees AXI stability
    // (data/valid presented to skid won't change while s_ready=0).
    always_ff @(posedge clk) begin
        if (!rstn) begin
            aw_arb_idx <= 0;
        end else begin
            if (aw_txn_done) aw_arb_idx <= aw_sel;
            else if (!slv_awvalid[aw_arb_idx] && !slv_wvalid[aw_arb_idx])
                aw_arb_idx <= aw_sel;
        end
    end

    // --- AW+W transaction tracking ---

    wire aw_txn_done =
        ((int_awvalid && int_awready) || aw_ack) &&
        ((int_wvalid  && int_wready)  || w_ack);

    logic aw_ack, w_ack;
    always_ff @(posedge clk) begin
        if (!rstn) begin
            aw_ack <= 0;
            w_ack  <= 0;
        end else begin
            if (aw_txn_done) begin
                aw_ack <= 0;
                w_ack  <= 0;
            end else begin
                if (int_awvalid && int_awready) aw_ack <= 1;
                if (int_wvalid  && int_wready)  w_ack  <= 1;
            end
        end
    end

    // --- AW+W mux -> internal ---

    assign int_awvalid = slv_awvalid[aw_arb_idx] && !aw_ack;
    assign int_awdata  = {slv_awaddr[aw_arb_idx], slv_awid[aw_arb_idx],
                          slv_awuser[aw_arb_idx], slv_awsize[aw_arb_idx],
                          slv_awburst[aw_arb_idx], slv_awatop[aw_arb_idx]};

    assign int_wvalid = slv_wvalid[aw_arb_idx] && !w_ack;
    assign int_wdata  = {slv_wdata[aw_arb_idx], slv_wstrb[aw_arb_idx]};

    for (genvar i = 0; i < 2; i++) begin : gen_aw_w_ready
        assign slv_awready[i] = (i[0] == aw_arb_idx) ? (int_awready && !aw_ack) : 0;
        assign slv_wready[i]  = (i[0] == aw_arb_idx) ? (int_wready  && !w_ack)  : 0;
    end

    // --- AW+W skid buffers ---

    logic [AW_WIDTH-1:0] skid_aw_out;
    logic [W_WIDTH-1:0]  skid_w_out;

    skid_buffer #(.WIDTH(AW_WIDTH)) aw_skid (
        .clk, .rstn,
        .s_valid(int_awvalid), .s_ready(int_awready), .s_data(int_awdata),
        .m_valid(mstr_awvalid), .m_ready(mstr_awready), .m_data(skid_aw_out)
    );
    assign {mstr_awaddr, mstr_awid, mstr_awuser,
            mstr_awsize, mstr_awburst, mstr_awatop} = skid_aw_out;

    skid_buffer #(.WIDTH(W_WIDTH)) w_skid (
        .clk, .rstn,
        .s_valid(int_wvalid), .s_ready(int_wready), .s_data(int_wdata),
        .m_valid(mstr_wvalid), .m_ready(mstr_wready), .m_data(skid_w_out)
    );
    assign {mstr_wdata, mstr_wstrb} = skid_w_out;

    // =========================================================
    // AR mux (priority: input 0 wins)
    // =========================================================

    localparam AR_WIDTH = 64 + ID_WIDTH + 7 + 3 + 2;

    logic                int_arvalid, int_arready;
    logic [AR_WIDTH-1:0] int_ardata;

    // --- AR arbiter (registered for AXI stability) ---

    logic ar_arb_idx;
    logic ar_sel;

    always_comb begin
        case (mux_mode)
            2'd1:    ar_sel = 0;
            2'd2:    ar_sel = 1;
            default: begin
                if (slv_arvalid[0])      ar_sel = 0;
                else if (slv_arvalid[1]) ar_sel = 1;
                else                     ar_sel = 0;
            end
        endcase
    end

    wire ar_txn_done = int_arvalid && int_arready;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            ar_arb_idx <= 0;
        end else begin
            if (ar_txn_done || !slv_arvalid[ar_arb_idx])
                ar_arb_idx <= ar_sel;
        end
    end

    // --- AR mux -> internal ---

    assign int_arvalid = slv_arvalid[ar_arb_idx];
    assign int_ardata  = {slv_araddr[ar_arb_idx], slv_arid[ar_arb_idx],
                          slv_aruser[ar_arb_idx],
                          slv_arsize[ar_arb_idx], slv_arburst[ar_arb_idx]};

    for (genvar i = 0; i < 2; i++) begin : gen_ar_ready
        assign slv_arready[i] = (i[0] == ar_arb_idx) ? int_arready : 0;
    end

    // --- AR skid buffer ---

    logic [AR_WIDTH-1:0] skid_ar_out;

    skid_buffer #(.WIDTH(AR_WIDTH)) ar_skid (
        .clk, .rstn,
        .s_valid(int_arvalid), .s_ready(int_arready), .s_data(int_ardata),
        .m_valid(mstr_arvalid), .m_ready(mstr_arready), .m_data(skid_ar_out)
    );
    assign {mstr_araddr, mstr_arid, mstr_aruser,
            mstr_arsize, mstr_arburst} = skid_ar_out;

    // =========================================================
    // B demux (route on ID bit ROUTE_OFFSET)
    // =========================================================

    localparam B_WIDTH = ID_WIDTH + 2 + 7;

    wire b_dest = mstr_bid[ROUTE_OFFSET];

    logic [1:0] int_bvalid, int_bready;

    for (genvar i = 0; i < 2; i++) begin : gen_b_valid
        assign int_bvalid[i] = (i[0] == b_dest) ? mstr_bvalid : 0;
    end
    assign mstr_bready = int_bready[b_dest];

    for (genvar i = 0; i < 2; i++) begin : gen_b_skid
        logic [B_WIDTH-1:0] skid_out;

        skid_buffer #(.WIDTH(B_WIDTH)) b_skid (
            .clk, .rstn,
            .s_valid(int_bvalid[i]),
            .s_ready(int_bready[i]),
            .s_data({mstr_bid, mstr_bresp, mstr_buser}),
            .m_valid(slv_bvalid[i]),
            .m_ready(slv_bready[i]),
            .m_data(skid_out)
        );
        assign {slv_bid[i], slv_bresp[i], slv_buser[i]} = skid_out;
    end

    // =========================================================
    // R demux (route on ID bit ROUTE_OFFSET)
    // =========================================================

    localparam R_WIDTH = ID_WIDTH + 512 + 2 + 7;

    wire r_dest = mstr_rid[ROUTE_OFFSET];

    logic [1:0] int_rvalid, int_rready;

    for (genvar i = 0; i < 2; i++) begin : gen_r_valid
        assign int_rvalid[i] = (i[0] == r_dest) ? mstr_rvalid : 0;
    end
    assign mstr_rready = int_rready[r_dest];

    for (genvar i = 0; i < 2; i++) begin : gen_r_skid
        logic [R_WIDTH-1:0] skid_out;

        skid_buffer #(.WIDTH(R_WIDTH)) r_skid (
            .clk, .rstn,
            .s_valid(int_rvalid[i]),
            .s_ready(int_rready[i]),
            .s_data({mstr_rid, mstr_rdata, mstr_rresp, mstr_ruser}),
            .m_valid(slv_rvalid[i]),
            .m_ready(slv_rready[i]),
            .m_data(skid_out)
        );
        assign {slv_rid[i], slv_rdata[i], slv_rresp[i], slv_ruser[i]} = skid_out;
    end

endmodule
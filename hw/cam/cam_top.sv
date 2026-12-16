import reg_tree_pkg::*;

// AXI awuser/aruser rewriter built around two cam_comp_pipelines
// instances. The CAM owns its own pipeline and backpressure, so the
// AW/AR data flows through it as an opaque payload (no separate skid
// stages outside the CAM).
//
// W is buffered through a chain of skid_buffers to give it elasticity
// alongside the AW pipeline. AXI permits W to lead AW, so exact
// alignment is not required.

module cam_top
(
    input  logic        clk,
    input  logic        rstn,

    // Configuration ports (one per CAM instance)
    input  reg_tree_req_t  treq_aw_range,
    output reg_tree_resp_t tresp_aw_range,

    input  reg_tree_req_t  treq_ar_range,
    output reg_tree_resp_t tresp_ar_range,

    // AXI input (from upstream master)
    input  logic [11:0]    i_awid,
    input  logic [63:0]    i_awaddr,
    input  logic [2:0]     i_awsize,
    input  logic [1:0]     i_awburst,
    input  logic [6:0]     i_awuser,
    input  logic           i_awvalid,
    input  logic [5:0]     i_awatop,
    output logic           i_awready,

    input  logic [511:0]   i_wdata,
    input  logic [63:0]    i_wstrb,
    input  logic           i_wlast,
    input  logic           i_wuser,
    input  logic           i_wvalid,
    output logic           i_wready,

    input  logic [11:0]    i_arid,
    input  logic [63:0]    i_araddr,
    input  logic [5:0]     i_aruser,
    input  logic           i_arvalid,
    output logic           i_arready,

    // AXI output (to interconnect)
    output logic [11:0]    o_awid,
    output logic [63:0]    o_awaddr,
    output logic [2:0]     o_awsize,
    output logic [1:0]     o_awburst,
    output logic [6:0]     o_awuser,
    output logic           o_awvalid,
    output logic [5:0]     o_awatop,
    input  logic           o_awready,

    output logic [511:0]   o_wdata,
    output logic [63:0]    o_wstrb,
    output logic           o_wlast,
    output logic           o_wuser,
    output logic           o_wvalid,
    input  logic           o_wready,

    output logic [11:0]    o_arid,
    output logic [63:0]    o_araddr,
    output logic [5:0]     o_aruser,
    output logic           o_arvalid,
    input  logic           o_arready
);

    localparam RANGE_ENTRIES = 64;

    localparam W_W = 512 + 64 + 1 + 1; // wdata + wstrb + wlast + wuser

    // Number of W-channel skid stages — gives W elasticity that
    // approximates the cam_range_pipelined latency on AW.
    localparam W_SKID_STAGES = 4;

    // =======================================================
    //  W channel — chain of skid buffers for elasticity
    // =======================================================
    logic [W_SKID_STAGES:0]          w_valid;
    logic [W_SKID_STAGES:0]          w_ready;
    logic [W_SKID_STAGES:0][W_W-1:0] w_data;

    assign w_valid[0] = i_wvalid;
    assign i_wready   = w_ready[0];
    assign w_data[0]  = {i_wdata, i_wstrb, i_wlast, i_wuser};

    for (genvar i = 0; i < W_SKID_STAGES; i++) begin : gen_w_skid
        skid_buffer #(.WIDTH(W_W)) u_skid (
            .clk    (clk),
            .rstn   (rstn),
            .s_valid(w_valid[i]),
            .s_ready(w_ready[i]),
            .s_data (w_data[i]),
            .m_valid(w_valid[i+1]),
            .m_ready(w_ready[i+1]),
            .m_data (w_data[i+1])
        );
    end

    assign o_wvalid = w_valid[W_SKID_STAGES];
    assign w_ready[W_SKID_STAGES] = o_wready;
    assign {o_wdata, o_wstrb, o_wlast, o_wuser} = w_data[W_SKID_STAGES];

    // =======================================================
    //  AW pipelined CAM
    // =======================================================
    // Pass through {addr, atop, burst, size, id} as the opaque payload.
    localparam AW_PAYLOAD_W = 64 + 6 + 2 + 3 + 12;

    wire [AW_PAYLOAD_W-1:0] aw_payload_in  =
        {i_awaddr, i_awatop, i_awburst, i_awsize, i_awid};
    logic [AW_PAYLOAD_W-1:0] aw_payload_out;

    cam_comp_pipelines #(
        .NUM_ENTRIES(RANGE_ENTRIES),
        .USER_WIDTH (7),
        .PAYLOAD_W  (AW_PAYLOAD_W)
    ) u_cam_aw (
        .clk      (clk),
        .rstn     (rstn),
        .tree_req (treq_aw_range),
        .tree_resp(tresp_aw_range),

        .s_valid  (i_awvalid),
        .s_ready  (i_awready),
        .s_addr   (i_awaddr),
        .s_user_in(i_awuser),
        .s_payload(aw_payload_in),

        .m_valid   (o_awvalid),
        .m_ready   (o_awready),
        .m_user_out(o_awuser),
        .m_payload (aw_payload_out)
    );

    assign {o_awaddr, o_awatop, o_awburst, o_awsize, o_awid} = aw_payload_out;

    // =======================================================
    //  AR pipelined CAM
    // =======================================================
    // Pass through {addr, id} as the opaque payload.
    localparam AR_PAYLOAD_W = 64 + 12;

    wire [AR_PAYLOAD_W-1:0] ar_payload_in  = {i_araddr, i_arid};
    logic [AR_PAYLOAD_W-1:0] ar_payload_out;

    cam_comp_pipelines #(
        .NUM_ENTRIES(RANGE_ENTRIES),
        .USER_WIDTH (6),
        .PAYLOAD_W  (AR_PAYLOAD_W)
    ) u_cam_ar (
        .clk      (clk),
        .rstn     (rstn),
        .tree_req (treq_ar_range),
        .tree_resp(tresp_ar_range),

        .s_valid  (i_arvalid),
        .s_ready  (i_arready),
        .s_addr   (i_araddr),
        .s_user_in(i_aruser),
        .s_payload(ar_payload_in),

        .m_valid   (o_arvalid),
        .m_ready   (o_arready),
        .m_user_out(o_aruser),
        .m_payload (ar_payload_out)
    );

    assign {o_araddr, o_arid} = ar_payload_out;

endmodule

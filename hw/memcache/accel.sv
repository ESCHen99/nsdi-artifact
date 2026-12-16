import reg_tree_pkg::*;
import ddr_mc_top_common_pkg::*;

module accel (
  input logic  clk,
  input logic  rstn,

  // AXIL slave interface
  axil_bus_t.slave axil,

  /*
    AXI 1
  */

  output wire [11:0]               axi1_awid,
  output wire [63:0]               axi1_awaddr,
  output wire [9:0]                axi1_awlen,
  output wire [2:0]                axi1_awsize,
  output wire [1:0]                axi1_awburst,
  output wire [2:0]                axi1_awprot,
  output wire [3:0]                axi1_awqos,
  output logic [6:0]               axi1_awuser,
  output wire                      axi1_awvalid,
  output wire [3:0]                axi1_awcache,
  output wire [1:0]                axi1_awlock,
  output wire [3:0]                axi1_awregion,
  output wire [5:0]                axi1_awatop,
  input                            axi1_awready,

  output wire [511:0]              axi1_wdata,
  output wire [(512/8)-1:0]        axi1_wstrb,
  output wire                      axi1_wlast,
  output wire                      axi1_wuser,
  output wire                      axi1_wvalid,
  input                            axi1_wready,

  input wire [11:0]                axi1_bid,
  input wire [1:0]                 axi1_bresp,
  input wire [3:0]                 axi1_buser,
  input wire                       axi1_bvalid,
  output wire                      axi1_bready,

  output wire [11:0]               axi1_arid,
  output wire [63:0]               axi1_araddr,
  output wire [9:0]                axi1_arlen,
  output wire [2:0]                axi1_arsize,
  output wire [1:0]                axi1_arburst,
  output wire [2:0]                axi1_arprot,
  output wire [3:0]                axi1_arqos,
  output logic [5:0]               axi1_aruser,
  output wire                      axi1_arvalid,
  output wire [3:0]                axi1_arcache,
  output wire [1:0]                axi1_arlock,
  output wire [3:0]                axi1_arregion,
  input                            axi1_arready,

  // AXI4 master interface - Read Data Channel
  input wire [11:0]                axi1_rid,
  input wire [511:0]               axi1_rdata,
  input wire [1:0]                 axi1_rresp,
  input wire                       axi1_rlast,
  input wire                       axi1_ruser,
  input wire                       axi1_rvalid,
  output wire                      axi1_rready,


  /*
    AXI 0
  */

  output wire [11:0]               axi0_awid,
  output wire [63:0]               axi0_awaddr,
  output wire [9:0]                axi0_awlen,
  output wire [2:0]                axi0_awsize,
  output wire [1:0]                axi0_awburst,
  output wire [2:0]                axi0_awprot,
  output wire [3:0]                axi0_awqos,
  output logic [6:0]               axi0_awuser,
  output wire                      axi0_awvalid,
  output wire [3:0]                axi0_awcache,
  output wire [1:0]                axi0_awlock,
  output wire [3:0]                axi0_awregion,
  output wire [5:0]                axi0_awatop,
  input                            axi0_awready,

  output wire [511:0]              axi0_wdata,
  output wire [(512/8)-1:0]        axi0_wstrb,
  output wire                      axi0_wlast,
  output wire                      axi0_wuser,
  output wire                      axi0_wvalid,
  input                            axi0_wready,

  input wire [11:0]                axi0_bid,
  input wire [1:0]                 axi0_bresp,
  input wire [3:0]                 axi0_buser,
  input wire                       axi0_bvalid,
  output wire                      axi0_bready,

  output wire [11:0]               axi0_arid,
  output wire [63:0]               axi0_araddr,
  output wire [9:0]                axi0_arlen,
  output wire [2:0]                axi0_arsize,
  output wire [1:0]                axi0_arburst,
  output wire [2:0]                axi0_arprot,
  output wire [3:0]                axi0_arqos,
  output logic [5:0]               axi0_aruser,
  output wire                      axi0_arvalid,
  output wire [3:0]                axi0_arcache,
  output wire [1:0]                axi0_arlock,
  output wire [3:0]                axi0_arregion,
  input                            axi0_arready,

  input wire [11:0]                axi0_rid,
  input wire [511:0]               axi0_rdata,
  input wire [1:0]                 axi0_rresp,
  input wire                       axi0_rlast,
  input wire                       axi0_ruser,
  input wire                       axi0_rvalid,
  output wire                      axi0_rready,

  // AXI-ST H2D slice 0
  input  logic                     axisth0_tvalid,
  input  logic [71:0]              axisth0_tdata,
  output logic                     axisth0_tready,

  // AXI-ST H2D slice 1
  input  logic                     axisth1_tvalid,
  input  logic [71:0]              axisth1_tdata,
  output logic                     axisth1_tready,

  // --- afu_top pass-through ports ---

  // HDM controller status
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][4:0] mc2ip_sr_status,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][4:0] mc_status,

  // write address channels — CXL IP side
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][51:0] i_ip2hdm_aximm_awaddr,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][7:0]  i_ip2hdm_aximm_awid,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][9:0]  i_ip2hdm_aximm_awlen,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_awregion,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][2:0]  i_ip2hdm_aximm_awsize,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0]  i_ip2hdm_aximm_awburst,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][2:0]  i_ip2hdm_aximm_awprot,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_awqos,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_awcache,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0]  i_ip2hdm_aximm_awlock,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       i_ip2hdm_aximm_awuser,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       i_ip2hdm_aximm_awvalid,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       o_hdm2ip_aximm_awready,

  // write address channels — mc_top side
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][51:0] o_ip2hdm_aximm_awaddr,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][7:0]  o_ip2hdm_aximm_awid,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][9:0]  o_ip2hdm_aximm_awlen,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_awregion,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][2:0]  o_ip2hdm_aximm_awsize,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0]  o_ip2hdm_aximm_awburst,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][2:0]  o_ip2hdm_aximm_awprot,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_awqos,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_awcache,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0]  o_ip2hdm_aximm_awlock,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       o_ip2hdm_aximm_awuser,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       o_ip2hdm_aximm_awvalid,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       i_hdm2ip_aximm_awready,

  // write data channels — CXL IP side
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][511:0] i_ip2hdm_aximm_wdata,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][63:0]  i_ip2hdm_aximm_wstrb,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        i_ip2hdm_aximm_wuser,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        i_ip2hdm_aximm_wlast,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        i_ip2hdm_aximm_wvalid,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        o_hdm2ip_aximm_wready,

  // write data channels — mc_top side
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][511:0] o_ip2hdm_aximm_wdata,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][63:0]  o_ip2hdm_aximm_wstrb,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        o_ip2hdm_aximm_wuser,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        o_ip2hdm_aximm_wlast,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        o_ip2hdm_aximm_wvalid,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        i_hdm2ip_aximm_wready,

  // write response channels — CXL IP side
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][7:0] o_hdm2ip_aximm_bid,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0] o_hdm2ip_aximm_bresp,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]      o_hdm2ip_aximm_buser,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]      o_hdm2ip_aximm_bvalid,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]      i_ip2hdm_aximm_bready,

  // write response channels — mc_top side
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][7:0] i_hdm2ip_aximm_bid,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0] i_hdm2ip_aximm_bresp,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]      i_hdm2ip_aximm_buser,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]      i_hdm2ip_aximm_bvalid,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]      o_ip2hdm_aximm_bready,

  // read address channels — CXL IP side
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][51:0] i_ip2hdm_aximm_araddr,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][7:0]  i_ip2hdm_aximm_arid,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][9:0]  i_ip2hdm_aximm_arlen,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_arregion,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][2:0]  i_ip2hdm_aximm_arsize,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0]  i_ip2hdm_aximm_arburst,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][2:0]  i_ip2hdm_aximm_arprot,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_arqos,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_arcache,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0]  i_ip2hdm_aximm_arlock,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       i_ip2hdm_aximm_aruser,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       i_ip2hdm_aximm_arvalid,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       o_hdm2ip_aximm_arready,

  // read address channels — mc_top side
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][51:0] o_ip2hdm_aximm_araddr,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][7:0]  o_ip2hdm_aximm_arid,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][9:0]  o_ip2hdm_aximm_arlen,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_arregion,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][2:0]  o_ip2hdm_aximm_arsize,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0]  o_ip2hdm_aximm_arburst,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][2:0]  o_ip2hdm_aximm_arprot,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_arqos,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_arcache,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0]  o_ip2hdm_aximm_arlock,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       o_ip2hdm_aximm_aruser,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       o_ip2hdm_aximm_arvalid,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]       i_hdm2ip_aximm_arready,

  // read response channels — CXL IP side
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][511:0] o_hdm2ip_aximm_rdata,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][7:0]   o_hdm2ip_aximm_rid,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0]   o_hdm2ip_aximm_rresp,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        o_hdm2ip_aximm_ruser,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        o_hdm2ip_aximm_rlast,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        o_hdm2ip_aximm_rvalid,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        i_ip2hdm_aximm_rready,

  // read response channels — mc_top side
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][511:0] i_hdm2ip_aximm_rdata,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][7:0]   i_hdm2ip_aximm_rid,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0][1:0]   i_hdm2ip_aximm_rresp,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        i_hdm2ip_aximm_ruser,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        i_hdm2ip_aximm_rlast,
   input logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        i_hdm2ip_aximm_rvalid,
  output logic [ddr_mc_top_common_pkg::MCTOP_MC_CHANNEL-1:0]        o_ip2hdm_aximm_rready
);
  // axisth0/1 are sampled by cust_log below — leave tready to cust_log.

  // =========================================
  // Timestamp tree
  // =========================================
  logic [7:0][63:0] timestamp;

  timestamp_tree #(
    .ENDPOINTS_LOG(3)
  ) timestamp_tree_instance (
    .clk(clk),
    .rstn(rstn),
    .timestamp(timestamp)
  );

  // =========================================
  // Register Tree
  // =========================================
  localparam NUM_ENDPOINTS = 16;

  reg_tree_req_t  [NUM_ENDPOINTS-1:0] endpoint_req;
  reg_tree_resp_t [NUM_ENDPOINTS-1:0] endpoint_resp;

  reg_tree_top #(
    .NUM_ENDPOINTS(NUM_ENDPOINTS)
  ) u_reg_tree (
    .clk(clk),
    .rstn(rstn),
    .axil(axil),
    .endpoint_req(endpoint_req),
    .endpoint_resp(endpoint_resp)
  );

  // Tie off unused endpoints
  // Endpoints 6 (aw_range) and 7 (ar_range) are owned by the
  // get-channel cam_top below.
  // Endpoint 3 is owned by the axi0 cust_log (put path).
  // Endpoint 8 is owned by the axi0 priority mux.
  // Endpoint 9 is owned by the axi1 cust_log (get path).
  // Endpoint 10 is owned by the axi1 priority mux.
  for (genvar i = 11; i < NUM_ENDPOINTS; i++) begin : gen_unused_ep
    assign endpoint_resp[i] = '0;
  end


  // =========================================
  // Combined Zipf Request Generator
  // =========================================
  // zipf_requests now exposes two parallel channels (PUT, GET) demuxed
  // internally by the WR_RATIO LFSR. No external demux needed.
  logic        put_key_valid;
  logic        put_key_ready;
  logic [31:0] put_key_key;
  logic [63:0] put_key_timestamp;

  logic        get_key_valid;
  logic        get_key_ready;
  logic [31:0] get_key_key;
  logic [63:0] get_key_timestamp;

  zipf_requests zipf_requests_instance (
    .clk            (clk),
    .rstn           (rstn),
    .glob_timestamp (timestamp[0]),
    .alias_tree_req (endpoint_req[1]),
    .alias_tree_resp(endpoint_resp[1]),
    .tree_req       (endpoint_req[5]),
    .tree_resp      (endpoint_resp[5]),
    .put_valid      (put_key_valid),
    .put_ready      (put_key_ready),
    .put_key        (put_key_key),
    .put_timestamp  (put_key_timestamp),
    .get_valid      (get_key_valid),
    .get_ready      (get_key_ready),
    .get_key        (get_key_key),
    .get_timestamp  (get_key_timestamp)
  );


  // =========================================
  // PUT  (axi0 slv 0 — priority on the mux below)
  // =========================================
  logic        put_awvalid;
  logic        put_awready;
  logic [63:0] put_awaddr;
  logic [11:0] put_awid;
  logic [ 6:0] put_awuser;
  logic [ 2:0] put_awsize;
  logic [ 1:0] put_awburst;
  logic [ 5:0] put_awatop;

  logic         put_wvalid;
  logic         put_wready;
  logic [511:0] put_wdata;
  logic [ 63:0] put_wstrb;
  logic         put_wlast;

  logic        put_bvalid;
  logic        put_bready;
  logic [11:0] put_bid;

  logic        put_arvalid;
  logic        put_arready;
  logic [63:0] put_araddr;
  logic [11:0] put_arid;
  logic [ 5:0] put_aruser;

  logic         put_rvalid;
  logic         put_rready;
  logic [11:0]  put_rid;
  logic [511:0] put_rdata;

  new_put put_instance (
    .clk(clk),
    .rstn(rstn),
    .tree_req(endpoint_req[2]),
    .tree_resp(endpoint_resp[2]),
    .req_valid(put_key_valid),
    .req_ready(put_key_ready),
    .req_key(put_key_key),
    .req_timestamp(put_key_timestamp),
    .timestamp(timestamp[1]),
    .awvalid(put_awvalid),
    .awready(put_awready),
    .awaddr(put_awaddr),
    .awid(put_awid),
    .awuser(put_awuser),
    .awsize(put_awsize),
    .awburst(put_awburst),
    .awatop(put_awatop),
    .wvalid(put_wvalid),
    .wready(put_wready),
    .wdata(put_wdata),
    .wstrb(put_wstrb),
    .wlast(put_wlast),
    .bvalid(put_bvalid),
    .bready(put_bready),
    .bid(put_bid),
    .arvalid(put_arvalid),
    .arready(put_arready),
    .araddr(put_araddr),
    .arid(put_arid),
    .aruser(put_aruser),
    .rvalid(put_rvalid),
    .rready(put_rready),
    .rid(put_rid),
    .rdata(put_rdata)
  );

  // =========================================
  // CUST_LOG  (axi0 slv 1 on the mux below)
  // =========================================
  logic        clog_awvalid;
  logic        clog_awready;
  logic [63:0] clog_awaddr;
  logic [11:0] clog_awid;
  logic [ 5:0] clog_awuser;

  logic         clog_wvalid;
  logic         clog_wready;
  logic [511:0] clog_wdata;
  logic [ 63:0] clog_wstrb;
  logic         clog_wlast;

  logic        clog_bvalid;
  logic        clog_bready;
  logic [11:0] clog_bid;
  logic [ 1:0] clog_bresp;
  logic [ 3:0] clog_buser;

  // ---- multi-register pipeline of get's AXI handshakes for cust_log
  // Pure sampling — no backpressure on these signals.
  localparam int CLOG_OBS_STAGES = 3;
  logic                       clog_obs_rv  [CLOG_OBS_STAGES-1:0];
  logic [63:0]                clog_obs_ra  [CLOG_OBS_STAGES-1:0];
  logic                       clog_obs_wv  [CLOG_OBS_STAGES-1:0];
  logic [63:0]                clog_obs_wa  [CLOG_OBS_STAGES-1:0];

  always_ff @(posedge clk) begin
    if (!rstn) begin
      for (int s = 0; s < CLOG_OBS_STAGES; s++) begin
        clog_obs_rv[s] <= 1'b0;
        clog_obs_wv[s] <= 1'b0;
      end
    end else begin
      clog_obs_rv[0] <= get_arvalid && get_arready;
      clog_obs_ra[0] <= get_araddr;
      clog_obs_wv[0] <= get_awvalid && get_awready;
      clog_obs_wa[0] <= get_awaddr;
      for (int s = 1; s < CLOG_OBS_STAGES; s++) begin
        clog_obs_rv[s] <= clog_obs_rv[s-1];
        clog_obs_ra[s] <= clog_obs_ra[s-1];
        clog_obs_wv[s] <= clog_obs_wv[s-1];
        clog_obs_wa[s] <= clog_obs_wa[s-1];
      end
    end
  end

  cust_log u_cust_log (
    .clk(clk),
    .rstn(rstn),
    .tree_req(endpoint_req[3]),
    .tree_resp(endpoint_resp[3]),

    .awid(clog_awid),
    .awaddr(clog_awaddr),
    .awuser(clog_awuser),
    .awvalid(clog_awvalid),
    .awready(clog_awready),

    .wdata(clog_wdata),
    .wstrb(clog_wstrb),
    .wlast(clog_wlast),
    .wvalid(clog_wvalid),
    .wready(clog_wready),

    .bid(clog_bid),
    .bresp(clog_bresp),
    .buser(clog_buser),
    .bvalid(clog_bvalid),
    .bready(clog_bready),

    .ip2cafu_axisth0_tvalid(axisth0_tvalid),
    .ip2cafu_axisth0_tdata (axisth0_tdata),
    .cafu2ip_axisth0_tready(axisth0_tready),

    .ip2cafu_axisth1_tvalid(axisth1_tvalid),
    .ip2cafu_axisth1_tdata (axisth1_tdata),
    .cafu2ip_axisth1_tready(axisth1_tready),

    .read_valid (clog_obs_rv[CLOG_OBS_STAGES-1]),
    .read_addr  (clog_obs_ra[CLOG_OBS_STAGES-1]),
    .write_valid(clog_obs_wv[CLOG_OBS_STAGES-1]),
    .write_addr (clog_obs_wa[CLOG_OBS_STAGES-1])
  );

  // =========================================
  // axi0 priority mux:  put (slv 0, priority) + cust_log (slv 1) -> axi0
  // =========================================
  // Routing: ROUTE_OFFSET=11. We override id[11] at the mux input so that
  // bit 11 == slave index. The mux passes mstr_bid/mstr_rid through
  // unchanged, so the bit comes back the same and the demux routes the
  // response to the right slave.
  //   put       -> id[11] forced to 0 (slv 0)
  //   cust_log  -> id[11] forced to 1 (slv 1)
  // put internally tags id[11]=1 as a marker but only ever decodes
  // id[10:8] on the response side, so stripping bit 11 is safe.
  // cust_log naturally has id[11:8]=0 (uses 8-bit IDs).

  logic [1:0]                  axi0mux_slv_awvalid;
  logic [1:0]                  axi0mux_slv_awready;
  logic [1:0][63:0]            axi0mux_slv_awaddr;
  logic [1:0][11:0]            axi0mux_slv_awid;
  logic [1:0][ 6:0]            axi0mux_slv_awuser;
  logic [1:0][ 2:0]            axi0mux_slv_awsize;
  logic [1:0][ 1:0]            axi0mux_slv_awburst;
  logic [1:0][ 5:0]            axi0mux_slv_awatop;

  logic [1:0]                  axi0mux_slv_wvalid;
  logic [1:0]                  axi0mux_slv_wready;
  logic [1:0][511:0]           axi0mux_slv_wdata;
  logic [1:0][ 63:0]           axi0mux_slv_wstrb;

  logic [1:0]                  axi0mux_slv_arvalid;
  logic [1:0]                  axi0mux_slv_arready;
  logic [1:0][63:0]            axi0mux_slv_araddr;
  logic [1:0][11:0]            axi0mux_slv_arid;
  logic [1:0][ 6:0]            axi0mux_slv_aruser;
  logic [1:0][ 2:0]            axi0mux_slv_arsize;
  logic [1:0][ 1:0]            axi0mux_slv_arburst;

  logic [1:0]                  axi0mux_slv_bvalid;
  logic [1:0]                  axi0mux_slv_bready;
  logic [1:0][11:0]            axi0mux_slv_bid;
  logic [1:0][ 1:0]            axi0mux_slv_bresp;
  logic [1:0][ 6:0]            axi0mux_slv_buser;

  logic [1:0]                  axi0mux_slv_rvalid;
  logic [1:0]                  axi0mux_slv_rready;
  logic [1:0][11:0]            axi0mux_slv_rid;
  logic [1:0][511:0]           axi0mux_slv_rdata;
  logic [1:0][ 1:0]            axi0mux_slv_rresp;
  logic [1:0][ 6:0]            axi0mux_slv_ruser;

  // ---- put -> mux slv 0
  assign axi0mux_slv_awvalid[0] = put_awvalid;
  assign put_awready            = axi0mux_slv_awready[0];
  assign axi0mux_slv_awaddr[0]  = put_awaddr;
  assign axi0mux_slv_awid[0]    = {1'b0, put_awid[10:0]};
  assign axi0mux_slv_awuser[0]  = put_awuser;
  assign axi0mux_slv_awsize[0]  = put_awsize;
  assign axi0mux_slv_awburst[0] = put_awburst;
  assign axi0mux_slv_awatop[0]  = put_awatop;

  assign axi0mux_slv_wvalid[0]  = put_wvalid;
  assign put_wready             = axi0mux_slv_wready[0];
  assign axi0mux_slv_wdata[0]   = put_wdata;
  assign axi0mux_slv_wstrb[0]   = put_wstrb;

  assign axi0mux_slv_arvalid[0] = put_arvalid;
  assign put_arready            = axi0mux_slv_arready[0];
  assign axi0mux_slv_araddr[0]  = put_araddr;
  assign axi0mux_slv_arid[0]    = {1'b0, put_arid[10:0]};
  assign axi0mux_slv_aruser[0]  = {1'b0, put_aruser};
  assign axi0mux_slv_arsize[0]  = 3'b110;  // CACHE_LINE (matches put internal)
  assign axi0mux_slv_arburst[0] = 2'b00;

  assign put_bvalid             = axi0mux_slv_bvalid[0];
  assign axi0mux_slv_bready[0]  = put_bready;
  assign put_bid                = axi0mux_slv_bid[0];
  // put has no bresp/buser inputs — discard slv_bresp[0]/slv_buser[0]

  assign put_rvalid             = axi0mux_slv_rvalid[0];
  assign axi0mux_slv_rready[0]  = put_rready;
  assign put_rid                = axi0mux_slv_rid[0];
  assign put_rdata              = axi0mux_slv_rdata[0];
  // put has no rresp/ruser inputs — discard slv_rresp[0]/slv_ruser[0]

  // ---- cust_log -> mux slv 1
  assign axi0mux_slv_awvalid[1] = clog_awvalid;
  assign clog_awready           = axi0mux_slv_awready[1];
  assign axi0mux_slv_awaddr[1]  = clog_awaddr;
  assign axi0mux_slv_awid[1]    = {1'b1, clog_awid[10:0]};
  assign axi0mux_slv_awuser[1]  = {1'b0, clog_awuser};   // 6 -> 7 bit
  assign axi0mux_slv_awsize[1]  = 3'b110;                // CACHE_LINE
  assign axi0mux_slv_awburst[1] = 2'b00;
  assign axi0mux_slv_awatop[1]  = 6'b0;

  assign axi0mux_slv_wvalid[1]  = clog_wvalid;
  assign clog_wready            = axi0mux_slv_wready[1];
  assign axi0mux_slv_wdata[1]   = clog_wdata;
  assign axi0mux_slv_wstrb[1]   = clog_wstrb;

  // cust_log has no AR channel — tie off slv 1 AR
  assign axi0mux_slv_arvalid[1] = 1'b0;
  assign axi0mux_slv_araddr[1]  = '0;
  assign axi0mux_slv_arid[1]    = '0;
  assign axi0mux_slv_aruser[1]  = '0;
  assign axi0mux_slv_arsize[1]  = '0;
  assign axi0mux_slv_arburst[1] = '0;

  assign clog_bvalid            = axi0mux_slv_bvalid[1];
  assign axi0mux_slv_bready[1]  = clog_bready;
  assign clog_bid               = axi0mux_slv_bid[1];
  assign clog_bresp             = axi0mux_slv_bresp[1];
  assign clog_buser             = axi0mux_slv_buser[1][3:0];

  // cust_log has no R channel — sink slv 1 R
  assign axi0mux_slv_rready[1]  = 1'b1;

  // ---- mux master side <-> axi0 (with user-width adapters)
  logic [6:0] axi0mux_mstr_aruser;
  logic [6:0] axi0mux_mstr_buser;
  logic [6:0] axi0mux_mstr_ruser;

  assign axi0_aruser        = axi0mux_mstr_aruser[5:0];     // 7 -> 6
  assign axi0mux_mstr_buser = {3'b0, axi0_buser};           // 4 -> 7
  assign axi0mux_mstr_ruser = {6'b0, axi0_ruser};           // 1 -> 7

  axi_priority_mux_2_1 #(
    .ID_WIDTH    (12),
    .ROUTE_OFFSET(11),
    .ENDPOINT_ID (8'd8)
  ) u_axi0_mux (
    .clk (clk),
    .rstn(rstn),

    .slv_awvalid(axi0mux_slv_awvalid),
    .slv_awready(axi0mux_slv_awready),
    .slv_awaddr (axi0mux_slv_awaddr),
    .slv_awid   (axi0mux_slv_awid),
    .slv_awuser (axi0mux_slv_awuser),
    .slv_awsize (axi0mux_slv_awsize),
    .slv_awburst(axi0mux_slv_awburst),
    .slv_awatop (axi0mux_slv_awatop),

    .slv_wvalid (axi0mux_slv_wvalid),
    .slv_wready (axi0mux_slv_wready),
    .slv_wdata  (axi0mux_slv_wdata),
    .slv_wstrb  (axi0mux_slv_wstrb),

    .slv_arvalid(axi0mux_slv_arvalid),
    .slv_arready(axi0mux_slv_arready),
    .slv_araddr (axi0mux_slv_araddr),
    .slv_arid   (axi0mux_slv_arid),
    .slv_aruser (axi0mux_slv_aruser),
    .slv_arsize (axi0mux_slv_arsize),
    .slv_arburst(axi0mux_slv_arburst),

    .slv_bvalid (axi0mux_slv_bvalid),
    .slv_bready (axi0mux_slv_bready),
    .slv_bid    (axi0mux_slv_bid),
    .slv_bresp  (axi0mux_slv_bresp),
    .slv_buser  (axi0mux_slv_buser),

    .slv_rvalid (axi0mux_slv_rvalid),
    .slv_rready (axi0mux_slv_rready),
    .slv_rid    (axi0mux_slv_rid),
    .slv_rdata  (axi0mux_slv_rdata),
    .slv_rresp  (axi0mux_slv_rresp),
    .slv_ruser  (axi0mux_slv_ruser),

    .mstr_awvalid(axi0_awvalid),
    .mstr_awready(axi0_awready),
    .mstr_awaddr (axi0_awaddr),
    .mstr_awid   (axi0_awid),
    .mstr_awuser (axi0_awuser),
    .mstr_awsize (axi0_awsize),
    .mstr_awburst(axi0_awburst),
    .mstr_awatop (axi0_awatop),

    .mstr_wvalid (axi0_wvalid),
    .mstr_wready (axi0_wready),
    .mstr_wdata  (axi0_wdata),
    .mstr_wstrb  (axi0_wstrb),

    .mstr_arvalid(axi0_arvalid),
    .mstr_arready(axi0_arready),
    .mstr_araddr (axi0_araddr),
    .mstr_arid   (axi0_arid),
    .mstr_aruser (axi0mux_mstr_aruser),
    .mstr_arsize (axi0_arsize),
    .mstr_arburst(axi0_arburst),

    .mstr_bvalid (axi0_bvalid),
    .mstr_bready (axi0_bready),
    .mstr_bid    (axi0_bid),
    .mstr_bresp  (axi0_bresp),
    .mstr_buser  (axi0mux_mstr_buser),

    .mstr_rvalid (axi0_rvalid),
    .mstr_rready (axi0_rready),
    .mstr_rid    (axi0_rid),
    .mstr_rdata  (axi0_rdata),
    .mstr_rresp  (axi0_rresp),
    .mstr_ruser  (axi0mux_mstr_ruser),

    .tree_req (endpoint_req[8]),
    .tree_resp(endpoint_resp[8])
  );

  // axi0 unconnected outputs default to zero
  assign axi0_awlen    = '0;
  assign axi0_awprot   = '0;
  assign axi0_awqos    = '0;
  assign axi0_awcache  = '0;
  assign axi0_awlock   = '0;
  assign axi0_awregion = '0;
  assign axi0_wuser    = '0;
  assign axi0_wlast    = 1'b1;  // single-beat protocol; mux strips wlast
  assign axi0_arlen    = '0;
  assign axi0_arprot   = '0;
  assign axi0_arqos    = '0;
  assign axi0_arcache  = '0;
  assign axi0_arlock   = '0;
  assign axi0_arregion = '0;


  // =========================================
  // GET
  // =========================================
  // get_instance drives intermediate get_aw*/w*/ar* signals; cam_top
  // sits between those and axi1 to rewrite awuser/aruser. B/R remain
  // direct from axi1 to get_instance.
  logic        get_awvalid;
  logic        get_awready;
  logic [63:0] get_awaddr;
  logic [11:0] get_awid;
  logic [ 6:0] get_awuser;
  logic [ 2:0] get_awsize;
  logic [ 1:0] get_awburst;
  logic [ 5:0] get_awatop;

  logic         get_wvalid;
  logic         get_wready;
  logic [511:0] get_wdata;
  logic [ 63:0] get_wstrb;
  logic         get_wlast;

  logic        get_arvalid;
  logic        get_arready;
  logic [63:0] get_araddr;
  logic [11:0] get_arid;
  logic [ 5:0] get_aruser;

  // get B/R now go through the axi1 priority mux (slv 0)
  logic        get_bvalid;
  logic        get_bready;
  logic [11:0] get_bid;

  logic         get_rvalid;
  logic         get_rready;
  logic [11:0]  get_rid;
  logic [511:0] get_rdata;

  get #(
    .P0_STAGES(1)
  ) get_instance (
    .clk(clk),
    .rstn(rstn),
    .tree_req(endpoint_req[4]),
    .tree_resp(endpoint_resp[4]),
    .req_valid(get_key_valid),
    .req_ready(get_key_ready),
    .req_key(get_key_key),
    .req_timestamp(get_key_timestamp),
    .timestamp(timestamp[3]),
    .awvalid(get_awvalid),
    .awready(get_awready),
    .awaddr(get_awaddr),
    .awid(get_awid),
    .awuser(get_awuser),
    .awsize(get_awsize),
    .awburst(get_awburst),
    .awatop(get_awatop),
    .wvalid(get_wvalid),
    .wready(get_wready),
    .wdata(get_wdata),
    .wstrb(get_wstrb),
    .wlast(get_wlast),
    .bvalid(get_bvalid),
    .bready(get_bready),
    .bid(get_bid),
    .arvalid(get_arvalid),
    .arready(get_arready),
    .araddr(get_araddr),
    .arid(get_arid),
    .aruser(get_aruser),
    .rvalid(get_rvalid),
    .rready(get_rready),
    .rid(get_rid),
    .rdata(get_rdata)
  );

  // =========================================
  // CAM — get_instance -> cam_top -> gcam_* (axi1 priority mux slv 0)
  // Endpoints 6: aw_range, 7: ar_range
  // =========================================
  logic        gcam_awvalid;
  logic        gcam_awready;
  logic [63:0] gcam_awaddr;
  logic [11:0] gcam_awid;
  logic [ 6:0] gcam_awuser;
  logic [ 2:0] gcam_awsize;
  logic [ 1:0] gcam_awburst;
  logic [ 5:0] gcam_awatop;

  logic         gcam_wvalid;
  logic         gcam_wready;
  logic [511:0] gcam_wdata;
  logic [ 63:0] gcam_wstrb;
  logic         gcam_wlast;
  logic         gcam_wuser;

  logic        gcam_arvalid;
  logic        gcam_arready;
  logic [63:0] gcam_araddr;
  logic [11:0] gcam_arid;
  logic [ 5:0] gcam_aruser;

  cam_top u_get_cam (
    .clk(clk),
    .rstn(rstn),

    .treq_aw_range    (endpoint_req[6]),
    .tresp_aw_range   (endpoint_resp[6]),
    .treq_ar_range    (endpoint_req[7]),
    .tresp_ar_range   (endpoint_resp[7]),

    // AXI input (from get_instance)
    .i_awid    (get_awid),
    .i_awaddr  (get_awaddr),
    .i_awsize  (get_awsize),
    .i_awburst (get_awburst),
    .i_awuser  (get_awuser),
    .i_awvalid (get_awvalid),
    .i_awatop  (get_awatop),
    .i_awready (get_awready),

    .i_wdata   (get_wdata),
    .i_wstrb   (get_wstrb),
    .i_wlast   (get_wlast),
    .i_wuser   (1'b0),
    .i_wvalid  (get_wvalid),
    .i_wready  (get_wready),

    .i_arid    (get_arid),
    .i_araddr  (get_araddr),
    .i_aruser  (get_aruser),
    .i_arvalid (get_arvalid),
    .i_arready (get_arready),

    // AXI output (to axi1 priority mux slv 0)
    .o_awid    (gcam_awid),
    .o_awaddr  (gcam_awaddr),
    .o_awsize  (gcam_awsize),
    .o_awburst (gcam_awburst),
    .o_awuser  (gcam_awuser),
    .o_awvalid (gcam_awvalid),
    .o_awatop  (gcam_awatop),
    .o_awready (gcam_awready),

    .o_wdata   (gcam_wdata),
    .o_wstrb   (gcam_wstrb),
    .o_wlast   (gcam_wlast),
    .o_wuser   (gcam_wuser),
    .o_wvalid  (gcam_wvalid),
    .o_wready  (gcam_wready),

    .o_arid    (gcam_arid),
    .o_araddr  (gcam_araddr),
    .o_aruser  (gcam_aruser),
    .o_arvalid (gcam_arvalid),
    .o_arready (gcam_arready)
  );

  // =========================================
  // CUST_LOG (axi1 slv 1 on the get-path priority mux)
  // Observes the same get AXI handshakes as the axi0 cust_log (reuses
  // the existing clog_obs_* flop pipeline).
  // =========================================
  logic        gclog_awvalid;
  logic        gclog_awready;
  logic [63:0] gclog_awaddr;
  logic [11:0] gclog_awid;
  logic [ 5:0] gclog_awuser;

  logic         gclog_wvalid;
  logic         gclog_wready;
  logic [511:0] gclog_wdata;
  logic [ 63:0] gclog_wstrb;
  logic         gclog_wlast;

  logic        gclog_bvalid;
  logic        gclog_bready;
  logic [11:0] gclog_bid;
  logic [ 1:0] gclog_bresp;
  logic [ 3:0] gclog_buser;

  cust_log u_cust_log_g (
    .clk(clk),
    .rstn(rstn),
    .tree_req(endpoint_req[9]),
    .tree_resp(endpoint_resp[9]),

    .awid(gclog_awid),
    .awaddr(gclog_awaddr),
    .awuser(gclog_awuser),
    .awvalid(gclog_awvalid),
    .awready(gclog_awready),

    .wdata(gclog_wdata),
    .wstrb(gclog_wstrb),
    .wlast(gclog_wlast),
    .wvalid(gclog_wvalid),
    .wready(gclog_wready),

    .bid(gclog_bid),
    .bresp(gclog_bresp),
    .buser(gclog_buser),
    .bvalid(gclog_bvalid),
    .bready(gclog_bready),

    // Fan out the same axisth taps as the axi0 cust_log. The first
    // cust_log already drives axisth0/1_tready; ignore this instance's
    // tready outputs (both sides keep pace because tready is always 1).
    .ip2cafu_axisth0_tvalid(axisth0_tvalid),
    .ip2cafu_axisth0_tdata (axisth0_tdata),
    .cafu2ip_axisth0_tready(),

    .ip2cafu_axisth1_tvalid(axisth1_tvalid),
    .ip2cafu_axisth1_tdata (axisth1_tdata),
    .cafu2ip_axisth1_tready(),

    .read_valid (clog_obs_rv[CLOG_OBS_STAGES-1]),
    .read_addr  (clog_obs_ra[CLOG_OBS_STAGES-1]),
    .write_valid(clog_obs_wv[CLOG_OBS_STAGES-1]),
    .write_addr (clog_obs_wa[CLOG_OBS_STAGES-1])
  );

  // =========================================
  // axi1 priority mux:  gcam (slv 0, priority) + cust_log (slv 1) -> axi1
  // =========================================
  // Same routing strategy as the axi0 mux: ROUTE_OFFSET=11, override
  // id[11] at the mux input so it equals the slave index.
  //   get path     -> id[11] forced to 0 (slv 0)
  //   cust_log (g) -> id[11] forced to 1 (slv 1)
  // get uses small fixed IDs (AXI_ID_LOCK_TEST=1, AXI_ID_CAS=2,
  // AXI_ID_READ=3, AXI_ID_RELEASE=4) and does a full 12-bit compare on
  // the B/R response. Its IDs already have bit 11 = 0, so stripping it
  // is a no-op for get. cust_log uses 8-bit IDs (bits [11:8] = 0), so
  // flipping bit 11 to 1 is unused space and collision-free.

  logic [1:0]                  axi1mux_slv_awvalid;
  logic [1:0]                  axi1mux_slv_awready;
  logic [1:0][63:0]            axi1mux_slv_awaddr;
  logic [1:0][11:0]            axi1mux_slv_awid;
  logic [1:0][ 6:0]            axi1mux_slv_awuser;
  logic [1:0][ 2:0]            axi1mux_slv_awsize;
  logic [1:0][ 1:0]            axi1mux_slv_awburst;
  logic [1:0][ 5:0]            axi1mux_slv_awatop;

  logic [1:0]                  axi1mux_slv_wvalid;
  logic [1:0]                  axi1mux_slv_wready;
  logic [1:0][511:0]           axi1mux_slv_wdata;
  logic [1:0][ 63:0]           axi1mux_slv_wstrb;

  logic [1:0]                  axi1mux_slv_arvalid;
  logic [1:0]                  axi1mux_slv_arready;
  logic [1:0][63:0]            axi1mux_slv_araddr;
  logic [1:0][11:0]            axi1mux_slv_arid;
  logic [1:0][ 6:0]            axi1mux_slv_aruser;
  logic [1:0][ 2:0]            axi1mux_slv_arsize;
  logic [1:0][ 1:0]            axi1mux_slv_arburst;

  logic [1:0]                  axi1mux_slv_bvalid;
  logic [1:0]                  axi1mux_slv_bready;
  logic [1:0][11:0]            axi1mux_slv_bid;
  logic [1:0][ 1:0]            axi1mux_slv_bresp;
  logic [1:0][ 6:0]            axi1mux_slv_buser;

  logic [1:0]                  axi1mux_slv_rvalid;
  logic [1:0]                  axi1mux_slv_rready;
  logic [1:0][11:0]            axi1mux_slv_rid;
  logic [1:0][511:0]           axi1mux_slv_rdata;
  logic [1:0][ 1:0]            axi1mux_slv_rresp;
  logic [1:0][ 6:0]            axi1mux_slv_ruser;

  // ---- get (via cam_top) -> mux slv 0
  assign axi1mux_slv_awvalid[0] = gcam_awvalid;
  assign gcam_awready           = axi1mux_slv_awready[0];
  assign axi1mux_slv_awaddr[0]  = gcam_awaddr;
  assign axi1mux_slv_awid[0]    = {1'b0, gcam_awid[10:0]};
  assign axi1mux_slv_awuser[0]  = gcam_awuser;
  assign axi1mux_slv_awsize[0]  = gcam_awsize;
  assign axi1mux_slv_awburst[0] = gcam_awburst;
  assign axi1mux_slv_awatop[0]  = gcam_awatop;

  assign axi1mux_slv_wvalid[0]  = gcam_wvalid;
  assign gcam_wready            = axi1mux_slv_wready[0];
  assign axi1mux_slv_wdata[0]   = gcam_wdata;
  assign axi1mux_slv_wstrb[0]   = gcam_wstrb;
  // gcam_wlast / gcam_wuser are dropped here; see axi1_wlast/_wuser
  // tie-offs below.

  assign axi1mux_slv_arvalid[0] = gcam_arvalid;
  assign gcam_arready           = axi1mux_slv_arready[0];
  assign axi1mux_slv_araddr[0]  = gcam_araddr;
  assign axi1mux_slv_arid[0]    = {1'b0, gcam_arid[10:0]};
  assign axi1mux_slv_aruser[0]  = {1'b0, gcam_aruser};
  // cam_top doesn't expose arsize/arburst; preserve the original
  // axi1_ar{size,burst}='0 tie-offs by feeding zero here.
  assign axi1mux_slv_arsize[0]  = '0;
  assign axi1mux_slv_arburst[0] = '0;

  assign get_bvalid             = axi1mux_slv_bvalid[0];
  assign axi1mux_slv_bready[0]  = get_bready;
  assign get_bid                = axi1mux_slv_bid[0];
  // get has no bresp/buser inputs — discard

  assign get_rvalid             = axi1mux_slv_rvalid[0];
  assign axi1mux_slv_rready[0]  = get_rready;
  assign get_rid                = axi1mux_slv_rid[0];
  assign get_rdata              = axi1mux_slv_rdata[0];
  // get has no rresp/ruser inputs — discard

  // ---- get-path cust_log -> mux slv 1
  assign axi1mux_slv_awvalid[1] = gclog_awvalid;
  assign gclog_awready          = axi1mux_slv_awready[1];
  assign axi1mux_slv_awaddr[1]  = gclog_awaddr;
  assign axi1mux_slv_awid[1]    = {1'b1, gclog_awid[10:0]};
  assign axi1mux_slv_awuser[1]  = {1'b0, gclog_awuser};  // 6 -> 7 bit
  assign axi1mux_slv_awsize[1]  = 3'b110;                // CACHE_LINE
  assign axi1mux_slv_awburst[1] = 2'b00;
  assign axi1mux_slv_awatop[1]  = 6'b0;

  assign axi1mux_slv_wvalid[1]  = gclog_wvalid;
  assign gclog_wready           = axi1mux_slv_wready[1];
  assign axi1mux_slv_wdata[1]   = gclog_wdata;
  assign axi1mux_slv_wstrb[1]   = gclog_wstrb;

  // cust_log has no AR channel — tie off slv 1 AR
  assign axi1mux_slv_arvalid[1] = 1'b0;
  assign axi1mux_slv_araddr[1]  = '0;
  assign axi1mux_slv_arid[1]    = '0;
  assign axi1mux_slv_aruser[1]  = '0;
  assign axi1mux_slv_arsize[1]  = '0;
  assign axi1mux_slv_arburst[1] = '0;

  assign gclog_bvalid           = axi1mux_slv_bvalid[1];
  assign axi1mux_slv_bready[1]  = gclog_bready;
  assign gclog_bid              = axi1mux_slv_bid[1];
  assign gclog_bresp            = axi1mux_slv_bresp[1];
  assign gclog_buser            = axi1mux_slv_buser[1][3:0];

  // cust_log has no R channel — sink slv 1 R
  assign axi1mux_slv_rready[1]  = 1'b1;

  // ---- mux master side <-> axi1 (with user-width adapters)
  logic [6:0] axi1mux_mstr_aruser;
  logic [6:0] axi1mux_mstr_buser;
  logic [6:0] axi1mux_mstr_ruser;

  assign axi1_aruser        = axi1mux_mstr_aruser[5:0];     // 7 -> 6
  assign axi1mux_mstr_buser = {3'b0, axi1_buser};           // 4 -> 7
  assign axi1mux_mstr_ruser = {6'b0, axi1_ruser};           // 1 -> 7

  axi_priority_mux_2_1 #(
    .ID_WIDTH    (12),
    .ROUTE_OFFSET(11),
    .ENDPOINT_ID (8'd10)
  ) u_axi1_mux (
    .clk (clk),
    .rstn(rstn),

    .slv_awvalid(axi1mux_slv_awvalid),
    .slv_awready(axi1mux_slv_awready),
    .slv_awaddr (axi1mux_slv_awaddr),
    .slv_awid   (axi1mux_slv_awid),
    .slv_awuser (axi1mux_slv_awuser),
    .slv_awsize (axi1mux_slv_awsize),
    .slv_awburst(axi1mux_slv_awburst),
    .slv_awatop (axi1mux_slv_awatop),

    .slv_wvalid (axi1mux_slv_wvalid),
    .slv_wready (axi1mux_slv_wready),
    .slv_wdata  (axi1mux_slv_wdata),
    .slv_wstrb  (axi1mux_slv_wstrb),

    .slv_arvalid(axi1mux_slv_arvalid),
    .slv_arready(axi1mux_slv_arready),
    .slv_araddr (axi1mux_slv_araddr),
    .slv_arid   (axi1mux_slv_arid),
    .slv_aruser (axi1mux_slv_aruser),
    .slv_arsize (axi1mux_slv_arsize),
    .slv_arburst(axi1mux_slv_arburst),

    .slv_bvalid (axi1mux_slv_bvalid),
    .slv_bready (axi1mux_slv_bready),
    .slv_bid    (axi1mux_slv_bid),
    .slv_bresp  (axi1mux_slv_bresp),
    .slv_buser  (axi1mux_slv_buser),

    .slv_rvalid (axi1mux_slv_rvalid),
    .slv_rready (axi1mux_slv_rready),
    .slv_rid    (axi1mux_slv_rid),
    .slv_rdata  (axi1mux_slv_rdata),
    .slv_rresp  (axi1mux_slv_rresp),
    .slv_ruser  (axi1mux_slv_ruser),

    .mstr_awvalid(axi1_awvalid),
    .mstr_awready(axi1_awready),
    .mstr_awaddr (axi1_awaddr),
    .mstr_awid   (axi1_awid),
    .mstr_awuser (axi1_awuser),
    .mstr_awsize (axi1_awsize),
    .mstr_awburst(axi1_awburst),
    .mstr_awatop (axi1_awatop),

    .mstr_wvalid (axi1_wvalid),
    .mstr_wready (axi1_wready),
    .mstr_wdata  (axi1_wdata),
    .mstr_wstrb  (axi1_wstrb),

    .mstr_arvalid(axi1_arvalid),
    .mstr_arready(axi1_arready),
    .mstr_araddr (axi1_araddr),
    .mstr_arid   (axi1_arid),
    .mstr_aruser (axi1mux_mstr_aruser),
    .mstr_arsize (axi1_arsize),
    .mstr_arburst(axi1_arburst),

    .mstr_bvalid (axi1_bvalid),
    .mstr_bready (axi1_bready),
    .mstr_bid    (axi1_bid),
    .mstr_bresp  (axi1_bresp),
    .mstr_buser  (axi1mux_mstr_buser),

    .mstr_rvalid (axi1_rvalid),
    .mstr_rready (axi1_rready),
    .mstr_rid    (axi1_rid),
    .mstr_rdata  (axi1_rdata),
    .mstr_rresp  (axi1_rresp),
    .mstr_ruser  (axi1mux_mstr_ruser),

    .tree_req (endpoint_req[10]),
    .tree_resp(endpoint_resp[10])
  );

  // axi1 unconnected outputs default to zero
  assign axi1_awlen    = '0;
  assign axi1_awprot   = '0;
  assign axi1_awqos    = '0;
  assign axi1_awcache  = '0;
  assign axi1_awlock   = '0;
  assign axi1_awregion = '0;
  assign axi1_wuser    = '0;
  assign axi1_wlast    = 1'b1;  // single-beat protocol; mux strips wlast
  assign axi1_arlen    = '0;
  assign axi1_arprot   = '0;
  assign axi1_arqos    = '0;
  assign axi1_arcache  = '0;
  assign axi1_arlock   = '0;
  assign axi1_arregion = '0;

  // =========================================
  // afu_top — HDM AXI pass-through bridge
  // =========================================
  afu_top afu_top_inst (
     .clk                     (clk),
     .rstn                    (rstn),
     .tree_req                (endpoint_req[0]),
     .tree_resp               (endpoint_resp[0]),

     .mc2ip_sr_status         (mc2ip_sr_status),
     .mc_status               (mc_status),

     // write address channels
     .i_ip2hdm_aximm_awaddr   (i_ip2hdm_aximm_awaddr),
     .i_ip2hdm_aximm_awid     (i_ip2hdm_aximm_awid),
     .i_ip2hdm_aximm_awlen    (i_ip2hdm_aximm_awlen),
     .i_ip2hdm_aximm_awregion (i_ip2hdm_aximm_awregion),
     .i_ip2hdm_aximm_awsize   (i_ip2hdm_aximm_awsize),
     .i_ip2hdm_aximm_awburst  (i_ip2hdm_aximm_awburst),
     .i_ip2hdm_aximm_awprot   (i_ip2hdm_aximm_awprot),
     .i_ip2hdm_aximm_awqos    (i_ip2hdm_aximm_awqos),
     .i_ip2hdm_aximm_awcache  (i_ip2hdm_aximm_awcache),
     .i_ip2hdm_aximm_awlock   (i_ip2hdm_aximm_awlock),
     .i_ip2hdm_aximm_awuser   (i_ip2hdm_aximm_awuser),
     .i_ip2hdm_aximm_awvalid  (i_ip2hdm_aximm_awvalid),
     .o_hdm2ip_aximm_awready  (o_hdm2ip_aximm_awready),

     .o_ip2hdm_aximm_awaddr   (o_ip2hdm_aximm_awaddr),
     .o_ip2hdm_aximm_awid     (o_ip2hdm_aximm_awid),
     .o_ip2hdm_aximm_awlen    (o_ip2hdm_aximm_awlen),
     .o_ip2hdm_aximm_awregion (o_ip2hdm_aximm_awregion),
     .o_ip2hdm_aximm_awsize   (o_ip2hdm_aximm_awsize),
     .o_ip2hdm_aximm_awburst  (o_ip2hdm_aximm_awburst),
     .o_ip2hdm_aximm_awprot   (o_ip2hdm_aximm_awprot),
     .o_ip2hdm_aximm_awqos    (o_ip2hdm_aximm_awqos),
     .o_ip2hdm_aximm_awcache  (o_ip2hdm_aximm_awcache),
     .o_ip2hdm_aximm_awlock   (o_ip2hdm_aximm_awlock),
     .o_ip2hdm_aximm_awuser   (o_ip2hdm_aximm_awuser),
     .o_ip2hdm_aximm_awvalid  (o_ip2hdm_aximm_awvalid),
     .i_hdm2ip_aximm_awready  (i_hdm2ip_aximm_awready),

     // write data channels
     .i_ip2hdm_aximm_wdata    (i_ip2hdm_aximm_wdata),
     .i_ip2hdm_aximm_wstrb    (i_ip2hdm_aximm_wstrb),
     .i_ip2hdm_aximm_wuser    (i_ip2hdm_aximm_wuser),
     .i_ip2hdm_aximm_wlast    (i_ip2hdm_aximm_wlast),
     .i_ip2hdm_aximm_wvalid   (i_ip2hdm_aximm_wvalid),
     .o_hdm2ip_aximm_wready   (o_hdm2ip_aximm_wready),

     .o_ip2hdm_aximm_wdata    (o_ip2hdm_aximm_wdata),
     .o_ip2hdm_aximm_wstrb    (o_ip2hdm_aximm_wstrb),
     .o_ip2hdm_aximm_wuser    (o_ip2hdm_aximm_wuser),
     .o_ip2hdm_aximm_wlast    (o_ip2hdm_aximm_wlast),
     .o_ip2hdm_aximm_wvalid   (o_ip2hdm_aximm_wvalid),
     .i_hdm2ip_aximm_wready   (i_hdm2ip_aximm_wready),

     // write response channels
     .o_hdm2ip_aximm_bid      (o_hdm2ip_aximm_bid),
     .o_hdm2ip_aximm_bresp    (o_hdm2ip_aximm_bresp),
     .o_hdm2ip_aximm_buser    (o_hdm2ip_aximm_buser),
     .o_hdm2ip_aximm_bvalid   (o_hdm2ip_aximm_bvalid),
     .i_ip2hdm_aximm_bready   (i_ip2hdm_aximm_bready),

     .i_hdm2ip_aximm_bid      (i_hdm2ip_aximm_bid),
     .i_hdm2ip_aximm_bresp    (i_hdm2ip_aximm_bresp),
     .i_hdm2ip_aximm_buser    (i_hdm2ip_aximm_buser),
     .i_hdm2ip_aximm_bvalid   (i_hdm2ip_aximm_bvalid),
     .o_ip2hdm_aximm_bready   (o_ip2hdm_aximm_bready),

     // read address channels
     .i_ip2hdm_aximm_araddr   (i_ip2hdm_aximm_araddr),
     .i_ip2hdm_aximm_arid     (i_ip2hdm_aximm_arid),
     .i_ip2hdm_aximm_arlen    (i_ip2hdm_aximm_arlen),
     .i_ip2hdm_aximm_arregion (i_ip2hdm_aximm_arregion),
     .i_ip2hdm_aximm_arsize   (i_ip2hdm_aximm_arsize),
     .i_ip2hdm_aximm_arburst  (i_ip2hdm_aximm_arburst),
     .i_ip2hdm_aximm_arprot   (i_ip2hdm_aximm_arprot),
     .i_ip2hdm_aximm_arqos    (i_ip2hdm_aximm_arqos),
     .i_ip2hdm_aximm_arcache  (i_ip2hdm_aximm_arcache),
     .i_ip2hdm_aximm_arlock   (i_ip2hdm_aximm_arlock),
     .i_ip2hdm_aximm_aruser   (i_ip2hdm_aximm_aruser),
     .i_ip2hdm_aximm_arvalid  (i_ip2hdm_aximm_arvalid),
     .o_hdm2ip_aximm_arready  (o_hdm2ip_aximm_arready),

     .o_ip2hdm_aximm_araddr   (o_ip2hdm_aximm_araddr),
     .o_ip2hdm_aximm_arid     (o_ip2hdm_aximm_arid),
     .o_ip2hdm_aximm_arlen    (o_ip2hdm_aximm_arlen),
     .o_ip2hdm_aximm_arregion (o_ip2hdm_aximm_arregion),
     .o_ip2hdm_aximm_arsize   (o_ip2hdm_aximm_arsize),
     .o_ip2hdm_aximm_arburst  (o_ip2hdm_aximm_arburst),
     .o_ip2hdm_aximm_arprot   (o_ip2hdm_aximm_arprot),
     .o_ip2hdm_aximm_arqos    (o_ip2hdm_aximm_arqos),
     .o_ip2hdm_aximm_arcache  (o_ip2hdm_aximm_arcache),
     .o_ip2hdm_aximm_arlock   (o_ip2hdm_aximm_arlock),
     .o_ip2hdm_aximm_aruser   (o_ip2hdm_aximm_aruser),
     .o_ip2hdm_aximm_arvalid  (o_ip2hdm_aximm_arvalid),
     .i_hdm2ip_aximm_arready  (i_hdm2ip_aximm_arready),

     // read response channels
     .o_hdm2ip_aximm_rdata    (o_hdm2ip_aximm_rdata),
     .o_hdm2ip_aximm_rid      (o_hdm2ip_aximm_rid),
     .o_hdm2ip_aximm_rresp    (o_hdm2ip_aximm_rresp),
     .o_hdm2ip_aximm_ruser    (o_hdm2ip_aximm_ruser),
     .o_hdm2ip_aximm_rlast    (o_hdm2ip_aximm_rlast),
     .o_hdm2ip_aximm_rvalid   (o_hdm2ip_aximm_rvalid),
     .i_ip2hdm_aximm_rready   (i_ip2hdm_aximm_rready),

     .i_hdm2ip_aximm_rdata    (i_hdm2ip_aximm_rdata),
     .i_hdm2ip_aximm_rid      (i_hdm2ip_aximm_rid),
     .i_hdm2ip_aximm_rresp    (i_hdm2ip_aximm_rresp),
     .i_hdm2ip_aximm_ruser    (i_hdm2ip_aximm_ruser),
     .i_hdm2ip_aximm_rlast    (i_hdm2ip_aximm_rlast),
     .i_hdm2ip_aximm_rvalid   (i_hdm2ip_aximm_rvalid),
     .o_ip2hdm_aximm_rready   (o_ip2hdm_aximm_rready)
  );

endmodule

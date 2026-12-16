// Clean-room simulation mock of the Intel R-Tile CXL Type-2 ED afu_top bridge.
// Implements only the combinational HDM AXI pass-through expected by memcache/accel.sv.
import reg_tree_pkg::*;
import ddr_mc_top_common_pkg::*;

module afu_top (
  input  logic clk,
  input  logic rstn,

  input  reg_tree_req_t  tree_req,
  output reg_tree_resp_t tree_resp,

  output logic [MCTOP_MC_CHANNEL-1:0][4:0] mc2ip_sr_status,
  input  logic [MCTOP_MC_CHANNEL-1:0][4:0] mc_status,

  // Write address channels
  input  logic [MCTOP_MC_CHANNEL-1:0][51:0] i_ip2hdm_aximm_awaddr,
  input  logic [MCTOP_MC_CHANNEL-1:0][7:0]  i_ip2hdm_aximm_awid,
  input  logic [MCTOP_MC_CHANNEL-1:0][9:0]  i_ip2hdm_aximm_awlen,
  input  logic [MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_awregion,
  input  logic [MCTOP_MC_CHANNEL-1:0][2:0]  i_ip2hdm_aximm_awsize,
  input  logic [MCTOP_MC_CHANNEL-1:0][1:0]  i_ip2hdm_aximm_awburst,
  input  logic [MCTOP_MC_CHANNEL-1:0][2:0]  i_ip2hdm_aximm_awprot,
  input  logic [MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_awqos,
  input  logic [MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_awcache,
  input  logic [MCTOP_MC_CHANNEL-1:0][1:0]  i_ip2hdm_aximm_awlock,
  input  logic [MCTOP_MC_CHANNEL-1:0]       i_ip2hdm_aximm_awuser,
  input  logic [MCTOP_MC_CHANNEL-1:0]       i_ip2hdm_aximm_awvalid,
  output logic [MCTOP_MC_CHANNEL-1:0]       o_hdm2ip_aximm_awready,

  output logic [MCTOP_MC_CHANNEL-1:0][51:0] o_ip2hdm_aximm_awaddr,
  output logic [MCTOP_MC_CHANNEL-1:0][7:0]  o_ip2hdm_aximm_awid,
  output logic [MCTOP_MC_CHANNEL-1:0][9:0]  o_ip2hdm_aximm_awlen,
  output logic [MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_awregion,
  output logic [MCTOP_MC_CHANNEL-1:0][2:0]  o_ip2hdm_aximm_awsize,
  output logic [MCTOP_MC_CHANNEL-1:0][1:0]  o_ip2hdm_aximm_awburst,
  output logic [MCTOP_MC_CHANNEL-1:0][2:0]  o_ip2hdm_aximm_awprot,
  output logic [MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_awqos,
  output logic [MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_awcache,
  output logic [MCTOP_MC_CHANNEL-1:0][1:0]  o_ip2hdm_aximm_awlock,
  output logic [MCTOP_MC_CHANNEL-1:0]       o_ip2hdm_aximm_awuser,
  output logic [MCTOP_MC_CHANNEL-1:0]       o_ip2hdm_aximm_awvalid,
  input  logic [MCTOP_MC_CHANNEL-1:0]       i_hdm2ip_aximm_awready,

  // Write data channels
  input  logic [MCTOP_MC_CHANNEL-1:0][511:0] i_ip2hdm_aximm_wdata,
  input  logic [MCTOP_MC_CHANNEL-1:0][63:0]  i_ip2hdm_aximm_wstrb,
  input  logic [MCTOP_MC_CHANNEL-1:0]        i_ip2hdm_aximm_wuser,
  input  logic [MCTOP_MC_CHANNEL-1:0]        i_ip2hdm_aximm_wlast,
  input  logic [MCTOP_MC_CHANNEL-1:0]        i_ip2hdm_aximm_wvalid,
  output logic [MCTOP_MC_CHANNEL-1:0]        o_hdm2ip_aximm_wready,

  output logic [MCTOP_MC_CHANNEL-1:0][511:0] o_ip2hdm_aximm_wdata,
  output logic [MCTOP_MC_CHANNEL-1:0][63:0]  o_ip2hdm_aximm_wstrb,
  output logic [MCTOP_MC_CHANNEL-1:0]        o_ip2hdm_aximm_wuser,
  output logic [MCTOP_MC_CHANNEL-1:0]        o_ip2hdm_aximm_wlast,
  output logic [MCTOP_MC_CHANNEL-1:0]        o_ip2hdm_aximm_wvalid,
  input  logic [MCTOP_MC_CHANNEL-1:0]        i_hdm2ip_aximm_wready,

  // Write response channels
  output logic [MCTOP_MC_CHANNEL-1:0][7:0] o_hdm2ip_aximm_bid,
  output logic [MCTOP_MC_CHANNEL-1:0][1:0] o_hdm2ip_aximm_bresp,
  output logic [MCTOP_MC_CHANNEL-1:0]      o_hdm2ip_aximm_buser,
  output logic [MCTOP_MC_CHANNEL-1:0]      o_hdm2ip_aximm_bvalid,
  input  logic [MCTOP_MC_CHANNEL-1:0]      i_ip2hdm_aximm_bready,

  input  logic [MCTOP_MC_CHANNEL-1:0][7:0] i_hdm2ip_aximm_bid,
  input  logic [MCTOP_MC_CHANNEL-1:0][1:0] i_hdm2ip_aximm_bresp,
  input  logic [MCTOP_MC_CHANNEL-1:0]      i_hdm2ip_aximm_buser,
  input  logic [MCTOP_MC_CHANNEL-1:0]      i_hdm2ip_aximm_bvalid,
  output logic [MCTOP_MC_CHANNEL-1:0]      o_ip2hdm_aximm_bready,

  // Read address channels
  input  logic [MCTOP_MC_CHANNEL-1:0][51:0] i_ip2hdm_aximm_araddr,
  input  logic [MCTOP_MC_CHANNEL-1:0][7:0]  i_ip2hdm_aximm_arid,
  input  logic [MCTOP_MC_CHANNEL-1:0][9:0]  i_ip2hdm_aximm_arlen,
  input  logic [MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_arregion,
  input  logic [MCTOP_MC_CHANNEL-1:0][2:0]  i_ip2hdm_aximm_arsize,
  input  logic [MCTOP_MC_CHANNEL-1:0][1:0]  i_ip2hdm_aximm_arburst,
  input  logic [MCTOP_MC_CHANNEL-1:0][2:0]  i_ip2hdm_aximm_arprot,
  input  logic [MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_arqos,
  input  logic [MCTOP_MC_CHANNEL-1:0][3:0]  i_ip2hdm_aximm_arcache,
  input  logic [MCTOP_MC_CHANNEL-1:0][1:0]  i_ip2hdm_aximm_arlock,
  input  logic [MCTOP_MC_CHANNEL-1:0]       i_ip2hdm_aximm_aruser,
  input  logic [MCTOP_MC_CHANNEL-1:0]       i_ip2hdm_aximm_arvalid,
  output logic [MCTOP_MC_CHANNEL-1:0]       o_hdm2ip_aximm_arready,

  output logic [MCTOP_MC_CHANNEL-1:0][51:0] o_ip2hdm_aximm_araddr,
  output logic [MCTOP_MC_CHANNEL-1:0][7:0]  o_ip2hdm_aximm_arid,
  output logic [MCTOP_MC_CHANNEL-1:0][9:0]  o_ip2hdm_aximm_arlen,
  output logic [MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_arregion,
  output logic [MCTOP_MC_CHANNEL-1:0][2:0]  o_ip2hdm_aximm_arsize,
  output logic [MCTOP_MC_CHANNEL-1:0][1:0]  o_ip2hdm_aximm_arburst,
  output logic [MCTOP_MC_CHANNEL-1:0][2:0]  o_ip2hdm_aximm_arprot,
  output logic [MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_arqos,
  output logic [MCTOP_MC_CHANNEL-1:0][3:0]  o_ip2hdm_aximm_arcache,
  output logic [MCTOP_MC_CHANNEL-1:0][1:0]  o_ip2hdm_aximm_arlock,
  output logic [MCTOP_MC_CHANNEL-1:0]       o_ip2hdm_aximm_aruser,
  output logic [MCTOP_MC_CHANNEL-1:0]       o_ip2hdm_aximm_arvalid,
  input  logic [MCTOP_MC_CHANNEL-1:0]       i_hdm2ip_aximm_arready,

  // Read response channels
  output logic [MCTOP_MC_CHANNEL-1:0][511:0] o_hdm2ip_aximm_rdata,
  output logic [MCTOP_MC_CHANNEL-1:0][7:0]   o_hdm2ip_aximm_rid,
  output logic [MCTOP_MC_CHANNEL-1:0][1:0]   o_hdm2ip_aximm_rresp,
  output logic [MCTOP_MC_CHANNEL-1:0]        o_hdm2ip_aximm_ruser,
  output logic [MCTOP_MC_CHANNEL-1:0]        o_hdm2ip_aximm_rlast,
  output logic [MCTOP_MC_CHANNEL-1:0]        o_hdm2ip_aximm_rvalid,
  input  logic [MCTOP_MC_CHANNEL-1:0]        i_ip2hdm_aximm_rready,

  input  logic [MCTOP_MC_CHANNEL-1:0][511:0] i_hdm2ip_aximm_rdata,
  input  logic [MCTOP_MC_CHANNEL-1:0][7:0]   i_hdm2ip_aximm_rid,
  input  logic [MCTOP_MC_CHANNEL-1:0][1:0]   i_hdm2ip_aximm_rresp,
  input  logic [MCTOP_MC_CHANNEL-1:0]        i_hdm2ip_aximm_ruser,
  input  logic [MCTOP_MC_CHANNEL-1:0]        i_hdm2ip_aximm_rlast,
  input  logic [MCTOP_MC_CHANNEL-1:0]        i_hdm2ip_aximm_rvalid,
  output logic [MCTOP_MC_CHANNEL-1:0]        o_ip2hdm_aximm_rready
);

  // Endpoint 0 register interface is intentionally inactive (matches hardware).
  assign tree_resp = '0;

  assign mc2ip_sr_status = mc_status;

  assign o_ip2hdm_aximm_awaddr   = i_ip2hdm_aximm_awaddr;
  assign o_ip2hdm_aximm_awid     = i_ip2hdm_aximm_awid;
  assign o_ip2hdm_aximm_awlen    = i_ip2hdm_aximm_awlen;
  assign o_ip2hdm_aximm_awregion = i_ip2hdm_aximm_awregion;
  assign o_ip2hdm_aximm_awsize   = i_ip2hdm_aximm_awsize;
  assign o_ip2hdm_aximm_awburst  = i_ip2hdm_aximm_awburst;
  assign o_ip2hdm_aximm_awprot   = i_ip2hdm_aximm_awprot;
  assign o_ip2hdm_aximm_awqos    = i_ip2hdm_aximm_awqos;
  assign o_ip2hdm_aximm_awcache  = i_ip2hdm_aximm_awcache;
  assign o_ip2hdm_aximm_awlock   = i_ip2hdm_aximm_awlock;
  assign o_ip2hdm_aximm_awuser   = i_ip2hdm_aximm_awuser;
  assign o_ip2hdm_aximm_awvalid  = i_ip2hdm_aximm_awvalid;
  assign o_hdm2ip_aximm_awready  = i_hdm2ip_aximm_awready;

  assign o_ip2hdm_aximm_wdata    = i_ip2hdm_aximm_wdata;
  assign o_ip2hdm_aximm_wstrb    = i_ip2hdm_aximm_wstrb;
  assign o_ip2hdm_aximm_wuser    = i_ip2hdm_aximm_wuser;
  assign o_ip2hdm_aximm_wlast    = i_ip2hdm_aximm_wlast;
  assign o_ip2hdm_aximm_wvalid   = i_ip2hdm_aximm_wvalid;
  assign o_hdm2ip_aximm_wready   = i_hdm2ip_aximm_wready;

  assign o_hdm2ip_aximm_bid      = i_hdm2ip_aximm_bid;
  assign o_hdm2ip_aximm_bresp    = i_hdm2ip_aximm_bresp;
  assign o_hdm2ip_aximm_buser    = i_hdm2ip_aximm_buser;
  assign o_hdm2ip_aximm_bvalid   = i_hdm2ip_aximm_bvalid;
  assign o_ip2hdm_aximm_bready   = i_ip2hdm_aximm_bready;

  assign o_ip2hdm_aximm_araddr   = i_ip2hdm_aximm_araddr;
  assign o_ip2hdm_aximm_arid     = i_ip2hdm_aximm_arid;
  assign o_ip2hdm_aximm_arlen    = i_ip2hdm_aximm_arlen;
  assign o_ip2hdm_aximm_arregion = i_ip2hdm_aximm_arregion;
  assign o_ip2hdm_aximm_arsize   = i_ip2hdm_aximm_arsize;
  assign o_ip2hdm_aximm_arburst  = i_ip2hdm_aximm_arburst;
  assign o_ip2hdm_aximm_arprot   = i_ip2hdm_aximm_arprot;
  assign o_ip2hdm_aximm_arqos    = i_ip2hdm_aximm_arqos;
  assign o_ip2hdm_aximm_arcache  = i_ip2hdm_aximm_arcache;
  assign o_ip2hdm_aximm_arlock   = i_ip2hdm_aximm_arlock;
  assign o_ip2hdm_aximm_aruser   = i_ip2hdm_aximm_aruser;
  assign o_ip2hdm_aximm_arvalid  = i_ip2hdm_aximm_arvalid;
  assign o_hdm2ip_aximm_arready  = i_hdm2ip_aximm_arready;

  assign o_hdm2ip_aximm_rdata    = i_hdm2ip_aximm_rdata;
  assign o_hdm2ip_aximm_rid      = i_hdm2ip_aximm_rid;
  assign o_hdm2ip_aximm_rresp    = i_hdm2ip_aximm_rresp;
  assign o_hdm2ip_aximm_ruser    = i_hdm2ip_aximm_ruser;
  assign o_hdm2ip_aximm_rlast    = i_hdm2ip_aximm_rlast;
  assign o_hdm2ip_aximm_rvalid   = i_hdm2ip_aximm_rvalid;
  assign o_ip2hdm_aximm_rready   = i_ip2hdm_aximm_rready;

endmodule

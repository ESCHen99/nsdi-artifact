// Clean-room simulation mock for the Intel R-Tile CXL Type-2 ED package.
// Provides only the channel-count constant referenced by memcache/accel.sv.
package ddr_mc_top_common_pkg;
  localparam int MCTOP_MC_CHANNEL = 2;
endpackage

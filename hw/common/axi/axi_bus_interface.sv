`ifndef __AXI_BUS_INTERFACE__
`define __AXI_BUS_INTERFACE__

interface axil_bus_t #(
    parameter ADDR_WIDTH=32,
    parameter DATA_WIDTH=64,
    parameter STRB_WIDTH=(DATA_WIDTH/8)
);
    logic [ADDR_WIDTH-1:0]  awaddr;
    logic [2:0]             awprot;
    logic                   awvalid;
    logic                   awready;

    logic [DATA_WIDTH-1:0]  wdata;
    logic [STRB_WIDTH-1:0]  wstrb;
    logic                   wvalid;
    logic                   wready;

    logic [1:0]             bresp;
    logic                   bvalid;
    logic                   bready;

   
    logic [ADDR_WIDTH-1:0]  araddr;
    logic [2:0]             arprot;
    logic                   arvalid;
    logic                   arready;

    logic [DATA_WIDTH-1:0]  rdata;
    logic [1:0]             rresp;
    logic                   rvalid;
    logic                   rready;

    modport slave(
        input  awaddr,
        input  awprot,
        input  awvalid,
        output awready,
        input  wdata,
        input  wstrb,
        input  wvalid,
        output wready,
        output bresp,
        output bvalid,
        input  bready,
        input  araddr,
        input  arprot,
        input  arvalid,
        output arready,
        output rdata,
        output rresp,
        output rvalid,
        input  rready
    );

    modport master(
        output awaddr,
        output awprot,
        output awvalid,
        input  awready,
        output wdata,
        output wstrb,
        output wvalid,
        input  wready,
        input  bresp,
        input  bvalid,
        output bready,
        output araddr,
        output arprot,
        output arvalid,
        input  arready,
        input  rdata,
        input  rresp,
        input  rvalid,
        output rready
    );
endinterface

interface briey_aw_t;
    logic          aw_valid;
    logic          aw_ready;
    logic [14:0]   aw_addr;
    logic [11:0]   aw_id;
    logic [7:0]    aw_len;
    logic [2:0]    aw_size;
    logic [1:0]    aw_burst;
    modport slave (
        input   aw_valid,
        output  aw_ready,
        input   aw_addr,
        input   aw_id,
        input   aw_len,
        input   aw_size,
        input   aw_burst
    );
    modport master (
        output aw_valid,
        input  aw_ready,
        output aw_addr,
        output aw_id,
        output aw_len,
        output aw_size,
        output aw_burst
    );
endinterface

interface briey_w_t;
    logic          w_valid;
    logic          w_ready;
    logic [511:0]  w_data;
    logic [63:0]   w_strb;
    logic          w_last;
    modport slave (
        input   w_valid,
        output  w_ready,
        input   w_data,
        input   w_strb,
        input   w_last
    );
    modport master (
        output w_valid,
        input  w_ready,
        output w_data,
        output w_strb,
        output w_last
    );
endinterface

interface briey_b_t;

    logic          b_valid;
    logic          b_ready;
    logic [11:0]   b_id;
    logic [1:0]    b_resp;
    modport slave (
        output  b_valid,
        input   b_ready,
        output  b_id,
        output  b_resp
    );
    modport master (
        input  b_valid,
        output b_ready,
        input  b_id,
        input  b_resp
    );
endinterface


interface briey_ar_t;
    logic          ar_valid;
    logic          ar_ready;
    logic [14:0]   ar_addr;
    logic [11:0]   ar_id;
    logic [7:0]    ar_len;
    logic [2:0]    ar_size;
    logic [1:0]    ar_burst;

    modport slave (
        input   ar_valid,
        output  ar_ready,
        input   ar_addr,
        input   ar_id,
        input   ar_len,
        input   ar_size,
        input   ar_burst
    );
    modport master (
        output ar_valid,
        input  ar_ready,
        output ar_addr,
        output ar_id,
        output ar_len,
        output ar_size,
        output ar_burst
    );
endinterface


interface briey_r_t;
    logic          r_valid;
    logic          r_ready;
    logic [511:0]  r_data;
    logic [11:0]   r_id;
    logic [1:0]    r_resp;
    logic          r_last;

        modport slave (
        output  r_valid,
        input   r_ready,
        output  r_data,
        output  r_id,
        output  r_resp,
        output  r_last
    );
    modport master (
        input  r_valid,
        output r_ready,
        input  r_data,
        input  r_id,
        input  r_resp,
        input  r_last
    );
endinterface


`define AFU_AXIL_START 21'h000
`define AFU_AXIL_END 21'h080


`define CAFU_0_AXIL_START 21'h090
`define CAFU_0_AXIL_END 21'h0e0


`endif
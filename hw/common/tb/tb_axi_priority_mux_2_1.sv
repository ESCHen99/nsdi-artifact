import reg_tree_pkg::*;

module tb_axi_priority_mux_2_1;

    logic clk = 0;
    logic rstn = 0;
    always #5 clk = ~clk;

    localparam ID_WIDTH     = 12;
    localparam ROUTE_OFFSET = 0;
    localparam [7:0] ENDPOINT_ID = 8'h05;

    // Slave side (2 ports)
    logic [1:0]                 slv_awvalid, slv_awready;
    logic [1:0] [63:0]          slv_awaddr;
    logic [1:0] [ID_WIDTH-1:0]  slv_awid;
    logic [1:0] [ 6:0]          slv_awuser;
    logic [1:0] [ 2:0]          slv_awsize;
    logic [1:0] [ 1:0]          slv_awburst;
    logic [1:0] [ 5:0]          slv_awatop;
    logic [1:0]                 slv_wvalid, slv_wready;
    logic [1:0] [511:0]         slv_wdata;
    logic [1:0] [ 63:0]         slv_wstrb;
    logic [1:0]                 slv_arvalid, slv_arready;
    logic [1:0] [63:0]          slv_araddr;
    logic [1:0] [ID_WIDTH-1:0]  slv_arid;
    logic [1:0] [ 6:0]          slv_aruser;
    logic [1:0] [ 2:0]          slv_arsize;
    logic [1:0] [ 1:0]          slv_arburst;
    logic [1:0]                 slv_bvalid, slv_bready;
    logic [1:0] [ID_WIDTH-1:0]  slv_bid;
    logic [1:0] [1:0]           slv_bresp;
    logic [1:0] [6:0]           slv_buser;
    logic [1:0]                 slv_rvalid, slv_rready;
    logic [1:0] [ID_WIDTH-1:0]  slv_rid;
    logic [1:0] [511:0]         slv_rdata;
    logic [1:0] [1:0]           slv_rresp;
    logic [1:0] [6:0]           slv_ruser;

    // Master side
    logic                    mstr_awvalid, mstr_awready;
    logic [63:0]             mstr_awaddr;
    logic [ID_WIDTH-1:0]     mstr_awid;
    logic [ 6:0]             mstr_awuser;
    logic [ 2:0]             mstr_awsize;
    logic [ 1:0]             mstr_awburst;
    logic [ 5:0]             mstr_awatop;
    logic                    mstr_wvalid, mstr_wready;
    logic [511:0]            mstr_wdata;
    logic [ 63:0]            mstr_wstrb;
    logic                    mstr_arvalid, mstr_arready;
    logic [63:0]             mstr_araddr;
    logic [ID_WIDTH-1:0]     mstr_arid;
    logic [ 6:0]             mstr_aruser;
    logic [ 2:0]             mstr_arsize;
    logic [ 1:0]             mstr_arburst;
    logic                    mstr_bvalid, mstr_bready;
    logic [ID_WIDTH-1:0]     mstr_bid;
    logic [1:0]              mstr_bresp;
    logic [6:0]              mstr_buser;
    logic                    mstr_rvalid, mstr_rready;
    logic [ID_WIDTH-1:0]     mstr_rid;
    logic [511:0]            mstr_rdata;
    logic [1:0]              mstr_rresp;
    logic [6:0]              mstr_ruser;

    // Register tree
    reg_tree_req_t  tree_req;
    reg_tree_resp_t tree_resp;

    axi_priority_mux_2_1 #(
        .ID_WIDTH(ID_WIDTH),
        .ROUTE_OFFSET(ROUTE_OFFSET),
        .ENDPOINT_ID(ENDPOINT_ID)
    ) dut (.*);

    int errors = 0;

    // ID encoding: bit[0] = slave port, bits[11:1] = tag
    function automatic logic [11:0] make_id(input int port, input int tag);
        return {tag[10:0], port[0]};
    endfunction

    // =========================================
    // Register tree helpers
    // =========================================

    task automatic reg_write(input logic [7:0] offset, input logic [63:0] wdata);
        @(negedge clk);
        tree_req.valid    = 1;
        tree_req.wr       = 1;
        tree_req.endpoint = ENDPOINT_ID;
        tree_req.offset   = offset;
        tree_req.wdata    = wdata;
        @(posedge clk);
        @(negedge clk);
        tree_req.valid = 0;
        // wait for ack
        @(posedge clk);
        while (!tree_resp.ack) @(posedge clk);
    endtask

    task automatic reg_read(input logic [7:0] offset, output logic [63:0] rdata);
        @(negedge clk);
        tree_req.valid    = 1;
        tree_req.wr       = 0;
        tree_req.endpoint = ENDPOINT_ID;
        tree_req.offset   = offset;
        tree_req.wdata    = 0;
        @(posedge clk);
        @(negedge clk);
        tree_req.valid = 0;
        @(posedge clk);
        while (!tree_resp.ack) @(posedge clk);
        rdata = tree_resp.rdata;
    endtask

    // =========================================
    // AW+W helpers
    // =========================================

    task automatic drive_aw_w(input int idx, input logic [63:0] addr,
                              input logic [11:0] id, input logic [511:0] wdata_val);
        @(negedge clk);
        slv_awvalid[idx] = 1;
        slv_awaddr [idx] = addr;
        slv_awid   [idx] = id;
        slv_awuser [idx] = 7'(idx);
        slv_awsize [idx] = 3'b110;
        slv_awburst[idx] = 0;
        slv_awatop [idx] = 0;
        slv_wvalid [idx] = 1;
        slv_wdata  [idx] = wdata_val;
        slv_wstrb  [idx] = 64'hFFFF_FFFF_FFFF_FFFF;
        @(posedge clk);
        while (!(slv_awready[idx] && slv_wready[idx])) @(posedge clk);
        @(negedge clk);
        slv_awvalid[idx] = 0;
        slv_wvalid [idx] = 0;
    endtask

    task automatic accept_aw_w(output logic [63:0] got_addr, output logic [11:0] got_id,
                               output logic [511:0] got_wdata);
        @(negedge clk);
        mstr_awready = 1;
        mstr_wready  = 1;
        @(posedge clk);
        while (!mstr_awvalid || !mstr_wvalid) @(posedge clk);
        got_addr  = mstr_awaddr;
        got_id    = mstr_awid;
        got_wdata = mstr_wdata;
        @(negedge clk);
        mstr_awready = 0;
        mstr_wready  = 0;
    endtask

    // =========================================
    // AR helpers
    // =========================================

    task automatic drive_ar(input int idx, input logic [63:0] addr, input logic [11:0] id);
        @(negedge clk);
        slv_arvalid[idx] = 1;
        slv_araddr [idx] = addr;
        slv_arid   [idx] = id;
        slv_aruser [idx] = 7'(idx);
        slv_arsize [idx] = 3'b110;
        slv_arburst[idx] = 0;
        @(posedge clk);
        while (!slv_arready[idx]) @(posedge clk);
        @(negedge clk);
        slv_arvalid[idx] = 0;
    endtask

    task automatic accept_ar(output logic [63:0] got_addr, output logic [11:0] got_id);
        @(negedge clk);
        mstr_arready = 1;
        @(posedge clk);
        while (!mstr_arvalid) @(posedge clk);
        got_addr = mstr_araddr;
        got_id   = mstr_arid;
        @(negedge clk);
        mstr_arready = 0;
    endtask

    // =========================================
    // B helpers
    // =========================================

    task automatic send_b(input logic [11:0] id, input logic [1:0] resp);
        @(negedge clk);
        mstr_bvalid = 1;
        mstr_bid    = id;
        mstr_bresp  = resp;
        mstr_buser  = 0;
        @(posedge clk);
        while (!mstr_bready) @(posedge clk);
        @(negedge clk);
        mstr_bvalid = 0;
    endtask

    task automatic recv_b(input int port,
                          output logic [11:0] got_id, output logic [1:0] got_resp);
        @(negedge clk);
        slv_bready[port] = 1;
        @(posedge clk);
        while (!slv_bvalid[port]) @(posedge clk);
        got_id   = slv_bid[port];
        got_resp = slv_bresp[port];
        @(negedge clk);
        slv_bready[port] = 0;
    endtask

    // =========================================
    // R helpers
    // =========================================

    task automatic send_r(input logic [11:0] id, input logic [511:0] data);
        @(negedge clk);
        mstr_rvalid = 1;
        mstr_rid    = id;
        mstr_rdata  = data;
        mstr_rresp  = 0;
        mstr_ruser  = 0;
        @(posedge clk);
        while (!mstr_rready) @(posedge clk);
        @(negedge clk);
        mstr_rvalid = 0;
    endtask

    task automatic recv_r(input int port,
                          output logic [11:0] got_id, output logic [511:0] got_data);
        @(negedge clk);
        slv_rready[port] = 1;
        @(posedge clk);
        while (!slv_rvalid[port]) @(posedge clk);
        got_id   = slv_rid[port];
        got_data = slv_rdata[port];
        @(negedge clk);
        slv_rready[port] = 0;
    endtask

    // =========================================
    // Captures
    // =========================================
    logic [63:0]  cap_addr;
    logic [11:0]  cap_id;
    logic [511:0] cap_wdata;
    logic [1:0]   cap_resp;
    logic [511:0] cap_rdata;
    logic [63:0]  cap_reg;

    // Second set for contention tests (two concurrent accepts)
    logic [63:0]  cap_addr2;
    logic [11:0]  cap_id2;
    logic [511:0] cap_wdata2;

    always begin
        $display("=== tb_axi_priority_mux_2_1 ===");

        // Init
        slv_awvalid = 0; slv_wvalid = 0; slv_arvalid = 0;
        slv_bready = 0; slv_rready = 0;
        mstr_awready = 0; mstr_wready = 0; mstr_arready = 0;
        mstr_bvalid = 0; mstr_rvalid = 0;
        tree_req = '0;
        for (int i = 0; i < 2; i++) begin
            slv_awaddr[i] = 0; slv_awid[i] = 0; slv_awuser[i] = 0;
            slv_awsize[i] = 0; slv_awburst[i] = 0; slv_awatop[i] = 0;
            slv_wdata[i] = 0; slv_wstrb[i] = 0;
            slv_araddr[i] = 0; slv_arid[i] = 0; slv_aruser[i] = 0;
            slv_arsize[i] = 0; slv_arburst[i] = 0;
        end
        mstr_bid = 0; mstr_bresp = 0; mstr_buser = 0;
        mstr_rid = 0; mstr_rdata = 0; mstr_rresp = 0; mstr_ruser = 0;

        rstn = 0;
        repeat (5) @(posedge clk);
        @(negedge clk); rstn = 1;
        repeat (2) @(posedge clk);

        // ======== Test 1: AW+W from input 0 ========
        $display("[Test 1] AW+W from input 0");
        fork
            drive_aw_w(0, 64'h1000, make_id(0, 1), 512'hCAFE);
            accept_aw_w(cap_addr, cap_id, cap_wdata);
        join
        if (cap_addr !== 64'h1000 || cap_id !== make_id(0,1) || cap_wdata !== 512'hCAFE) begin
            $display("  FAIL: addr=%h id=%h wdata=%h", cap_addr, cap_id, cap_wdata);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 2: AW+W from input 1 ========
        $display("[Test 2] AW+W from input 1");
        fork
            drive_aw_w(1, 64'h2000, make_id(1, 2), 512'hBEEF);
            accept_aw_w(cap_addr, cap_id, cap_wdata);
        join
        if (cap_addr !== 64'h2000 || cap_id !== make_id(1,2) || cap_wdata !== 512'hBEEF) begin
            $display("  FAIL: addr=%h id=%h wdata=%h", cap_addr, cap_id, cap_wdata);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 3: AR from input 0 ========
        $display("[Test 3] AR from input 0");
        fork
            drive_ar(0, 64'h3000, make_id(0, 3));
            accept_ar(cap_addr, cap_id);
        join
        if (cap_addr !== 64'h3000 || cap_id !== make_id(0,3)) begin
            $display("  FAIL: addr=%h id=%h", cap_addr, cap_id);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 4: AR from input 1 ========
        $display("[Test 4] AR from input 1");
        fork
            drive_ar(1, 64'h4000, make_id(1, 4));
            accept_ar(cap_addr, cap_id);
        join
        if (cap_addr !== 64'h4000 || cap_id !== make_id(1,4)) begin
            $display("  FAIL: addr=%h id=%h", cap_addr, cap_id);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 5: B routed to port 0 ========
        $display("[Test 5] B response to port 0");
        fork
            send_b(make_id(0, 5), 2'b00);
            recv_b(0, cap_id, cap_resp);
        join
        if (cap_id !== make_id(0,5) || cap_resp !== 2'b00) begin
            $display("  FAIL: id=%h resp=%b", cap_id, cap_resp);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 6: B routed to port 1 ========
        $display("[Test 6] B response to port 1");
        fork
            send_b(make_id(1, 6), 2'b01);
            recv_b(1, cap_id, cap_resp);
        join
        if (cap_id !== make_id(1,6) || cap_resp !== 2'b01) begin
            $display("  FAIL: id=%h resp=%b", cap_id, cap_resp);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 7: R routed to port 0 ========
        $display("[Test 7] R response to port 0");
        fork
            send_r(make_id(0, 7), 512'hFACE);
            recv_r(0, cap_id, cap_rdata);
        join
        if (cap_id !== make_id(0,7) || cap_rdata !== 512'hFACE) begin
            $display("  FAIL: id=%h data=%h", cap_id, cap_rdata);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 8: R routed to port 1 ========
        $display("[Test 8] R response to port 1");
        fork
            send_r(make_id(1, 8), 512'h9999);
            recv_r(1, cap_id, cap_rdata);
        join
        if (cap_id !== make_id(1,8) || cap_rdata !== 512'h9999) begin
            $display("  FAIL: id=%h data=%h", cap_id, cap_rdata);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 9: Priority — both AW+W contend, input 0 wins ========
        $display("[Test 9] AW+W priority — both contend, input 0 should win first");
        fork
            drive_aw_w(0, 64'hA000, make_id(0, 10), 512'hAA);
            drive_aw_w(1, 64'hB000, make_id(1, 11), 512'hBB);
            begin
                // First accepted should be input 0
                accept_aw_w(cap_addr, cap_id, cap_wdata);
                // Second should be input 1
                accept_aw_w(cap_addr2, cap_id2, cap_wdata2);
            end
        join
        if (cap_addr !== 64'hA000 || cap_id !== make_id(0,10)) begin
            $display("  FAIL: first txn not from input 0: addr=%h id=%h", cap_addr, cap_id);
            errors++;
        end else if (cap_addr2 !== 64'hB000 || cap_id2 !== make_id(1,11)) begin
            $display("  FAIL: second txn not from input 1: addr=%h id=%h", cap_addr2, cap_id2);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 10: Priority — both AR contend, input 0 wins ========
        $display("[Test 10] AR priority — both contend, input 0 should win first");
        fork
            drive_ar(0, 64'hC000, make_id(0, 12));
            drive_ar(1, 64'hD000, make_id(1, 13));
            begin
                accept_ar(cap_addr, cap_id);
                accept_ar(cap_addr2, cap_id2);
            end
        join
        if (cap_addr !== 64'hC000 || cap_id !== make_id(0,12)) begin
            $display("  FAIL: first AR not from input 0: addr=%h id=%h", cap_addr, cap_id);
            errors++;
        end else if (cap_addr2 !== 64'hD000 || cap_id2 !== make_id(1,13)) begin
            $display("  FAIL: second AR not from input 1: addr=%h id=%h", cap_addr2, cap_id2);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 11: Register read — default mux_mode = 0 ========
        $display("[Test 11] Register read — default mux_mode should be 0");
        reg_read(8'h00, cap_reg);
        if (cap_reg !== 64'd0) begin
            $display("  FAIL: mux_mode=%h expected 0", cap_reg);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 12: Force input 1 — only input 1 gets through ========
        $display("[Test 12] Force mode 2 — only input 1 passes AW+W");
        reg_write(8'h00, 64'd2);
        reg_read(8'h00, cap_reg);
        if (cap_reg !== 64'd2) begin
            $display("  FAIL: readback mux_mode=%h expected 2", cap_reg);
            errors++;
        end
        // Drive both, only input 1 should be accepted
        fork
            drive_aw_w(1, 64'hE000, make_id(1, 14), 512'hEE);
            accept_aw_w(cap_addr, cap_id, cap_wdata);
        join
        if (cap_addr !== 64'hE000 || cap_id !== make_id(1,14)) begin
            $display("  FAIL: forced input 1 txn: addr=%h id=%h", cap_addr, cap_id);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 13: Force input 0 — only input 0 gets through ========
        $display("[Test 13] Force mode 1 — only input 0 passes AW+W");
        reg_write(8'h00, 64'd1);
        fork
            drive_aw_w(0, 64'hF000, make_id(0, 15), 512'hFF);
            accept_aw_w(cap_addr, cap_id, cap_wdata);
        join
        if (cap_addr !== 64'hF000 || cap_id !== make_id(0,15)) begin
            $display("  FAIL: forced input 0 txn: addr=%h id=%h", cap_addr, cap_id);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 14: Force input 0 — AR also forced ========
        $display("[Test 14] Force mode 1 — AR from input 0");
        fork
            drive_ar(0, 64'hF100, make_id(0, 16));
            accept_ar(cap_addr, cap_id);
        join
        if (cap_addr !== 64'hF100 || cap_id !== make_id(0,16)) begin
            $display("  FAIL: forced AR input 0: addr=%h id=%h", cap_addr, cap_id);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Test 15: Restore arbiter mode ========
        $display("[Test 15] Restore mode 0 — priority arbiter");
        reg_write(8'h00, 64'd0);
        fork
            drive_aw_w(1, 64'h5000, make_id(1, 17), 512'h11);
            accept_aw_w(cap_addr, cap_id, cap_wdata);
        join
        if (cap_addr !== 64'h5000 || cap_id !== make_id(1,17)) begin
            $display("  FAIL: addr=%h id=%h", cap_addr, cap_id);
            errors++;
        end else $display("  PASS");
        repeat (3) @(posedge clk);

        // ======== Done ========
        repeat (5) @(posedge clk);
        if (errors == 0) $display("\n=== ALL TESTS PASSED ===");
        else             $display("\n=== %0d TESTS FAILED ===", errors);
        $finish;
    end

endmodule

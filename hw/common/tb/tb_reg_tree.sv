// Testbench for reg_tree_top
// Tests the pipelined binary tree register access

`timescale 1ns/1ps

import reg_tree_pkg::*;

module tb_reg_tree;

    // =========================================
    // Parameters
    // =========================================
    localparam NUM_ENDPOINTS = 16;  // Test with 8 endpoints (3-level tree)
    localparam CLK_PERIOD = 10;

    // =========================================
    // Signals
    // =========================================
    logic clk;
    logic rstn;

    // AXI-Lite interface
    axil_bus_t axil();

    // Endpoint arrays
    reg_tree_req_t  [NUM_ENDPOINTS-1:0] ep_req;
    reg_tree_resp_t [NUM_ENDPOINTS-1:0] ep_resp;

    // =========================================
    // Clock Generation
    // =========================================
    initial begin
        clk = 0;
        forever #(CLK_PERIOD/2) clk = ~clk;
    end

    // =========================================
    // DUT: Register Tree
    // =========================================
    reg_tree_top #(
        .NUM_ENDPOINTS(NUM_ENDPOINTS)
    ) u_tree (
        .clk(clk),
        .rstn(rstn),
        .axil(axil),
        .endpoint_req(ep_req),
        .endpoint_resp(ep_resp)
    );

    // =========================================
    // Loopback Endpoints
    // =========================================
    generate
        for (genvar i = 0; i < NUM_ENDPOINTS; i++) begin : gen_endpoints
            reg_endpoint_loopback #(
                .ENDPOINT_ID(i[7:0]),
                .NUM_REGS(8),
                .NAME("LOOPBACK")
            ) u_ep (
                .clk(clk),
                .rstn(rstn),
                .tree_req(ep_req[i]),
                .tree_resp(ep_resp[i])
            );
        end
    endgenerate

    // =========================================
    // AXI-Lite Master Tasks
    // =========================================

    // Initialize AXI-Lite signals
    task axil_init();
        axil.awaddr  = 0;
        axil.awprot  = 0;
        axil.awvalid = 0;
        axil.wdata   = 0;
        axil.wstrb   = 8'hFF;
        axil.wvalid  = 0;
        axil.bready  = 1;
        axil.araddr  = 0;
        axil.arprot  = 0;
        axil.arvalid = 0;
        axil.rready  = 1;
    endtask

    task axil_write(input [31:0] addr, input [63:0] data);
        @(negedge clk);
        axil.awaddr  = addr;
        axil.awvalid = 1;
        axil.wdata   = data;
        axil.wvalid  = 1;


        while (1) begin
            @(posedge clk);
            if(axil.awready && axil.wready) break;
        end

        @(negedge clk);
        axil.awvalid = 0;
        axil.wvalid  = 0;

        while (1) begin
            @(posedge clk);
            if (axil.bvalid) break;
        end

        @(negedge clk);
        
    endtask

    task axil_read(input [31:0] addr, output [63:0] data);
        @(negedge clk);
        axil.araddr  = addr;
        axil.arvalid = 1;

        while(1) begin
            @(posedge clk);
            if(axil.arready) break;
        end

        @(negedge clk);
        axil.arvalid = 0;

        while(1) begin
            @(posedge clk);
            if(axil.rvalid) break;
        end

        @(negedge clk);
        data = axil.rdata;

        @(negedge clk);
    endtask

    // =========================================
    // Test Sequence
    // =========================================
    logic [63:0] read_data;
    int errors;

    initial begin
        $display("========================================");
        $display("Register Tree Testbench");
        $display("NUM_ENDPOINTS = %0d", NUM_ENDPOINTS);
        $display("========================================");

        errors = 0;
        rstn = 0;
        axil_init();

        // Reset
        repeat(10) @(negedge clk);
        rstn = 1;
        repeat(5) @(negedge clk);

        $display("\n--- Test 1: WRITE");
        for (int ep = 0; ep < NUM_ENDPOINTS; ep++) begin
            logic [63:0] rd_data;
            axil_write('h00, {16'h0, ep[7:0], 8'h00});
            axil_write('h10, 64'hCAFE_0000 + ep);
            axil_write('h20, 0);

            // axil_read('h00, rd_data);
            // $display("[%t] 'h00 rd_data %x", $time, rd_data);
            // axil_read('h10, rd_data);
            // $display("[%t] 'h10 rd_data %x", $time, rd_data);
            // axil_read('h20, rd_data);
            // $display("[%t] 'h20 rd_data %x", $time, rd_data);

            axil_write('h30, 1);

        end

        repeat(5) @(posedge clk);

        $display("\n--- Test 2: Read back from each endpoint ---");
        for (int ep = 0; ep < NUM_ENDPOINTS; ep++) begin
            axil_write('h00, {16'h0, ep[7:0], 8'h00});
            axil_write('h10, 64'hCAFE_0000 + ep);
            axil_write('h20, 1);
            axil_write('h30, 1);

            axil_read('h30, read_data);
            if (read_data !== (64'hCAFE_0000 + ep)) begin
                $display("ERROR: Endpoint %0d mismatch! Expected 0x%016h, got 0x%016h",
                         ep, 64'hCAFE_0000 + ep, read_data);
                errors++;
            end
        end

        repeat(5) @(posedge clk);

        $display("\n--- Test 3: Write multiple registers per endpoint ---");
        for (int reg_idx = 0; reg_idx < 4; reg_idx++) begin
            // Write to endpoint 3, different registers

            axil_write('h00, {16'h0, 8'h03, reg_idx[7:0] << 3});
            axil_write('h10, 64'hDEAD_0000 + reg_idx);
            axil_write('h20, 0);
            axil_write('h30, 1);


            // axil_write({16'h0, 8'h03, reg_idx[7:0] << 3}, 64'hDEAD_0000 + reg_idx);
        end

        repeat(5) @(posedge clk);

        $display("\n--- Test 4: Read back multiple registers ---");
        for (int reg_idx = 0; reg_idx < 4; reg_idx++) begin
            axil_write('h00, {16'h0, 8'h03, reg_idx[7:0] << 3});
            axil_write('h10, 64'hDEAD_0000 + reg_idx);
            axil_write('h20, 1);
            axil_write('h30, 1);

            axil_read('h30, read_data);
            if (read_data !== (64'hDEAD_0000 + reg_idx)) begin
                $display("ERROR: Endpoint 3 reg %0d mismatch! Expected 0x%016h, got 0x%016h",
                         reg_idx, 64'hDEAD_0000 + reg_idx, read_data);
                errors++;
            end
        end

        repeat(5) @(posedge clk);

        $display("\n--- Test 5: Stress test - rapid writes ---");
        for (int i = 0; i < 16; i++) begin
            axil_write('h00, {16'h0, i[11:8], i[7:0] << 3});
            axil_write('h10, 64'hBEEF_0000 + i);
            axil_write('h20, 0);
            axil_write('h30, 1);
            // axil_write({16'h0, i[11:8], i[7:0] << 3}, 64'hBEEF_0000 + i);
        end

        repeat(10) @(posedge clk);

        // Summary
        $display("\n========================================");
        if (errors == 0) begin
            $display("ALL TESTS PASSED!");
        end else begin
            $display("TESTS FAILED: %0d errors", errors);
        end
        $display("========================================");

        $finish;
    end

    // Timeout
    initial begin
        #1000000;
        $display("TIMEOUT! %d", u_tree.u_root.state);
        $finish;
    end

endmodule

// Loopback Endpoint for Testing
// Simple register file that stores writes and returns them on reads
// Displays all write transactions for easy debugging

import reg_tree_pkg::*;

module reg_endpoint_loopback #(
    parameter [7:0] ENDPOINT_ID = 8'h00,
    parameter NUM_REGS = 8,                    // Number of 64-bit registers
    parameter string NAME = "EP"               // Display name for debug
) (
    input  logic clk,
    input  logic rstn,

    // Tree interface
    input  reg_tree_req_t  tree_req,
    output reg_tree_resp_t tree_resp
);

    // Register file
    logic [63:0] regs [NUM_REGS-1:0];

    // Request handling
    logic addr_match;
    logic [63:0] read_data;
    logic [$clog2(NUM_REGS)-1:0] reg_idx;

    assign addr_match = tree_req.valid; // && (tree_req.endpoint == ENDPOINT_ID);
    assign reg_idx = tree_req.offset[$clog2(NUM_REGS)+2:3];  // 8-byte aligned

    // Read logic
    always_comb begin
        if (reg_idx < NUM_REGS) begin
            read_data = regs[reg_idx];
        end else begin
            read_data = 64'hDEAD_BEEF_DEAD_BEEF;
        end
    end

    // Write logic with display
    always_ff @(posedge clk) begin
        if (!rstn) begin
            for (int i = 0; i < NUM_REGS; i++) begin
                regs[i] <= 64'h0;
            end
        end else if (addr_match && tree_req.wr) begin
            if (reg_idx < NUM_REGS) begin
                regs[reg_idx] <= tree_req.wdata;
                $display("[%0t] %s[%0d]: WRITE reg[%0d] = 0x%016h",
                         $time, NAME, ENDPOINT_ID, reg_idx, tree_req.wdata);
            end
        end
    end

    // Response generation (1 cycle latency)
    always_ff @(posedge clk) begin
        if (!rstn) begin
            tree_resp <= '0;
        end else begin
            tree_resp.ack   <= addr_match;
            tree_resp.rdata <= read_data;

            // Display reads too
            if (addr_match && !tree_req.wr) begin
                $display("[%0t] %s[%0d]: READ  reg[%0d] = 0x%016h",
                         $time, NAME, ENDPOINT_ID, reg_idx, read_data);
            end
        end
    end

endmodule

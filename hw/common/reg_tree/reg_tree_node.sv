// Pipelined Binary Tree Node
// Routes requests based on endpoint address bits
// Each level adds 1 cycle latency in each direction

import reg_tree_pkg::*;

module reg_tree_node #(
    parameter LEVEL = 0,
    parameter ID = 0
) (
    input  logic clk,
    input  logic rstn,

    // Parent side (upstream)
    input  reg_tree_req_t  parent_req,
    output reg_tree_resp_t parent_resp,

    // Child 0 side (downstream, endpoint bit = 0)
    output reg_tree_req_t  child0_req,
    input  reg_tree_resp_t child0_resp,

    // Child 1 side (downstream, endpoint bit = 1)
    output reg_tree_req_t  child1_req,
    input  reg_tree_resp_t child1_resp
);

    // Which bit of endpoint address to check at this level
    // Level 0 checks MSB (bit 7), Level 7 checks LSB (bit 0)
    localparam ROUTE_BIT = LEVEL;

    // Pipeline registers for request (going down)
    reg_tree_req_t req_reg;
    logic route_sel_reg;  // Which child was selected

    // Pipeline registers for response (going up)
    reg_tree_resp_t resp_reg;

    // Request routing (downstream)
    always_ff @(posedge clk) begin
        if (!rstn) begin
            req_reg <= '0;
            route_sel_reg <= 0;
        end else begin
            req_reg <= parent_req;
            route_sel_reg <= parent_req.endpoint[ROUTE_BIT];
            // if (req_reg.valid) begin
            //     $display("[%0t] NODE[L%0d]: Req received endpoint %b route to=%b",
            //              $time, ID, req_reg.endpoint, req_reg.endpoint[ROUTE_BIT]);
            // end
        end
    end

    // Route request to appropriate child
    always_comb begin
        child0_req = '0;
        child1_req = '0;

        if (req_reg.valid) begin
            if (route_sel_reg == 0) begin
                child0_req = req_reg;
            end else begin
                child1_req = req_reg;
            end
        end
    end

    // Response collection (upstream)
    // Only one child should respond (OR them together)
    always_ff @(posedge clk) begin
        if (!rstn) begin
            resp_reg <= '0;
        end else begin
            resp_reg.ack   <= child0_resp.ack | child1_resp.ack;
            resp_reg.rdata <= child0_resp.ack ? child0_resp.rdata : child1_resp.rdata;

            // Debug: trace response propagation
            // if (child0_resp.ack || child1_resp.ack) begin
            //     $display("[%0t] NODE[L%0d]: Response received from child%0d, ack=%b",
            //              $time, ID, child1_resp.ack ? 1 : 0,
            //              child0_resp.ack | child1_resp.ack);
            // end
        end
    end

    assign parent_resp = resp_reg;

endmodule

import reg_tree_pkg::*;

module reg_tree_top #(
    parameter NUM_ENDPOINTS = 4
) (
    input  logic clk,
    input  logic rstn,

    // AXI-Lite slave interface
    axil_bus_t.slave axil,

    // Endpoint interface arrays
    output reg_tree_req_t  [NUM_ENDPOINTS-1:0] endpoint_req,
    input  reg_tree_resp_t [NUM_ENDPOINTS-1:0] endpoint_resp
);
    localparam NUM_NODES = NUM_ENDPOINTS - 1;

    reg_tree_req_t  root_to_tree_req;
    reg_tree_resp_t tree_to_root_resp;

    reg_tree_req_t  [NUM_NODES-1:0] node_child0_req;
    reg_tree_resp_t [NUM_NODES-1:0] node_child0_resp;
    reg_tree_req_t  [NUM_NODES-1:0] node_child1_req;
    reg_tree_resp_t [NUM_NODES-1:0] node_child1_resp;

    reg_tree_req_t  [NUM_NODES-1:0] node_parent_req;
    reg_tree_resp_t [NUM_NODES-1:0] node_parent_resp;

    reg_tree_root u_root (
        .clk(clk),
        .rstn(rstn),
        .axil(axil),
        .tree_req(root_to_tree_req),
        .tree_resp(tree_to_root_resp)
    );

    // Root connects to node 0
    assign node_parent_req[0] = root_to_tree_req;
    assign tree_to_root_resp = node_parent_resp[0];

    // =========================================
    // Generate Tree Nodes
    // =========================================
    generate
        for (genvar i = 0; i < NUM_NODES; i++) begin : gen_tree
            
            localparam int PARENT0_IDX = 2*i + 1;
            localparam int PARENT1_IDX = 2*i + 2;
            localparam int ENDPOINT0 = PARENT0_IDX - NUM_NODES;
            localparam int ENDPOINT1 = PARENT1_IDX - NUM_NODES;
            localparam int LEVEL =  (i < 2**1-1) ? 0 :
                                    (i < 2**2-1) ? 1 :
                                    (i < 2**3-1) ? 2 :
                                    (i < 2**4-1) ? 3 :
                                    (i < 2**5-1) ? 4 :
                                    (i < 2**6-1) ? 5 :
                                    (i < 2**7-1) ? 6 :
                                    (i < 2**8-1) ? 7 :
                                    (i < 2**9-1) ? 8 :
                                    (i < 2**10-1) ? 9 :
                                    (i < 2**11-1) ? 10 :
                                    (i < 2**12-1) ? 11 :
                                    (i < 2**13-1) ? 12 :
                                    (i < 2**14-1) ? 13 :
                                    (i < 2**15-1) ? 14 :
                                    (i < 2**16-1) ? 15 : 16;
            // initial begin
            //     for(int k = 0; k < LEVEL; k++) $write("\t");
            //     $display("i: %d", i);
            //     for(int k = 0; k < LEVEL; k++) $write("\t");
            //     $display("      PARENT0_IDX : %d)", PARENT0_IDX);
            //     for(int k = 0; k < LEVEL; k++) $write("\t");
            //     $display("      PARENT1_IDX : %d)", PARENT1_IDX);
            //     for(int k = 0; k < LEVEL; k++) $write("\t");
            //     $display("      ENDPOINT0   : %d)", ENDPOINT0);
            //     for(int k = 0; k < LEVEL; k++) $write("\t");
            //     $display("      ENDPOINT1   : %d)", ENDPOINT1);
            //     for(int k = 0; k < LEVEL; k++) $write("\t");
            //     $display("      LEVEL       : %d)", LEVEL);
            // end
            reg_tree_node #(
                .LEVEL($clog2(NUM_NODES) - LEVEL - 1),
                .ID(i)
            ) u_node (
                .clk(clk),
                .rstn(rstn),
                .parent_req(node_parent_req[i]),
                .parent_resp(node_parent_resp[i]),
                .child0_req(node_child0_req[i]),
                .child0_resp(node_child0_resp[i]),
                .child1_req(node_child1_req[i]),
                .child1_resp(node_child1_resp[i])
            );

            

            if(PARENT0_IDX >= NUM_NODES) begin
                assign endpoint_req[ENDPOINT0] = node_child0_req[i];
                assign node_child0_resp[i] = endpoint_resp[ENDPOINT0];
            end else begin
                assign node_parent_req[PARENT0_IDX] = node_child0_req[i];
                assign node_child0_resp[i] = node_parent_resp[PARENT0_IDX];
            end

            if(PARENT1_IDX >= NUM_NODES) begin
                assign endpoint_req[ENDPOINT1] = node_child1_req[i];
                assign node_child1_resp[i] = endpoint_resp[ENDPOINT1];
            end else begin
                assign node_parent_req[PARENT1_IDX] = node_child1_req[i];
                assign node_child1_resp[i] = node_parent_resp[PARENT1_IDX];
            end
            

        end
    endgenerate

    // always_ff @(posedge clk) begin
    //     if(tree_to_root_resp.ack) begin
    //         $display("[%0t] ROOT: Response received",
    //                      $time);
    //     end
    // end

endmodule

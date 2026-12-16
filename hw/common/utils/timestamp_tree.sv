module timestamp_tree #(
    parameter int ENDPOINTS_LOG = 1,
    parameter int ENDPOINTS     = (1 << ENDPOINTS_LOG)
)(
    input  logic clk,
    input  logic rstn,
    output logic [ENDPOINTS-1:0][63:0] timestamp
);

    logic [63:0] root_timestamp;
    always_ff @(posedge clk) begin
        if (!rstn) root_timestamp <= 64'd0;
        else       root_timestamp <= root_timestamp + 64'd1;
    end

    localparam int TREE_DEPTH = ENDPOINTS_LOG + 1;
    localparam int NODES      = (1 << TREE_DEPTH) - 1;

    logic [NODES-1:0][63:0] tree_timestamp;
    assign tree_timestamp[0] = root_timestamp;

    for (genvar level = 0; level < TREE_DEPTH; level++) begin : gen_level
        localparam int LEAD_IDX = (1 << level) - 1;

        if (level < TREE_DEPTH - 1) begin : gen_internal
            for (genvar i = 0; i < (1 << level); i++) begin : gen_node
                localparam int TOP_IDX   = LEAD_IDX + i;
                localparam int LEFT_IDX  = TOP_IDX * 2 + 1;
                localparam int RIGHT_IDX = TOP_IDX * 2 + 2;

                always_ff @(posedge clk) begin
                    tree_timestamp[LEFT_IDX]  <= tree_timestamp[TOP_IDX];
                    tree_timestamp[RIGHT_IDX] <= tree_timestamp[TOP_IDX];
                end
            end
        end else begin : gen_leaves
            for (genvar i = 0; i < (1 << level); i++) begin : gen_out
                localparam int TOP_IDX = LEAD_IDX + i;
                assign timestamp[i] = tree_timestamp[TOP_IDX];
            end
        end
    end

endmodule
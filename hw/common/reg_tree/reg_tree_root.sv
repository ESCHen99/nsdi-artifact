// Register Tree Root Module
// AXI-Lite slave interface that bridges to the pipelined register tree
// Stalls AXI-Lite while tree request is in-flight

import reg_tree_pkg::*;

module reg_tree_root (
    input  logic clk,
    input  logic rstn,

    // AXI-Lite slave interface
    axil_bus_t.slave axil,

    // Tree interface (directly to first tree node or endpoint)
    output reg_tree_req_t  tree_req,
    input  reg_tree_resp_t tree_resp
);

    typedef enum logic [2:0] {
        IDLE,
        SEND_REQ,
        WAIT_TREE_RESP,
        READ_RESP,
        WRITE_RESP
    } state_t;

    state_t state, next_state;

    // Captured request info
    logic        is_read_op;
    logic [31:0] addr_reg;
    logic [63:0] wdata_reg;
    logic [63:0] rdata_reg;

    //-------------------------
    // State Machine
    //-------------------------
    always_ff @(posedge clk) begin
        if (!rstn) begin
            state <= IDLE;
        end else begin
            state <= next_state;
        end
    end

    always_comb begin
        next_state = state;
        case (state)
            IDLE: begin
                if (axil.awvalid && axil.wvalid) begin
                    if(axil.awaddr != 'h30) next_state = WRITE_RESP;
                    else next_state = SEND_REQ;
                end

                if(axil.arvalid && axil.arready) next_state = READ_RESP;
            end
            
            SEND_REQ: begin
                next_state = WAIT_TREE_RESP;
            end

            WAIT_TREE_RESP: begin
                if (tree_resp.ack) begin
                    next_state = WRITE_RESP;
                end
            end

            READ_RESP: begin
                if (axil.rready) begin
                    next_state = IDLE;
                end
            end

            WRITE_RESP: begin
                if (axil.bready) begin
                    next_state = IDLE;
                end
            end

            default: next_state = IDLE;
        endcase
    end

    //-------------------------
    // Request Capture
    //-------------------------
    always_ff @(posedge clk) begin
        if (!rstn) begin
            is_read_op <= 0;
            addr_reg   <= 0;
            wdata_reg  <= 0;
        end else if (state == IDLE) begin
            if(axil.awready && axil.awvalid) begin
                case(axil.awaddr)
                    'h00: addr_reg <= axil.wdata[31:0];
                    'h10: wdata_reg <= axil.wdata;
                    'h20: is_read_op <= axil.wdata[0];
                endcase
            end
        end
    end

    //-------------------------
    // Tree Request Generation
    //-------------------------
    always_ff @(posedge clk) begin
        if (!rstn) begin
            tree_req <= '0;
        end else begin
            if (state == SEND_REQ) begin
                tree_req.valid    <= 1;
                tree_req.wr       <= ~is_read_op;
                tree_req.endpoint <= addr_reg[15:8];  // Upper byte = endpoint
                tree_req.offset   <= addr_reg[7:0];   // Lower byte = register offset
                tree_req.wdata    <= wdata_reg;
            end else begin
                tree_req.valid <= 0;
            end
        end
    end

    //-------------------------
    // Response Capture
    //-------------------------
    always_ff @(posedge clk) begin
        if (!rstn) begin
            rdata_reg <= 0;
        end else if (state == WAIT_TREE_RESP && tree_resp.ack) begin
            rdata_reg <= tree_resp.rdata;
        end else if(state == IDLE && next_state == READ_RESP) begin
            case(axil.araddr)
                'h00: rdata_reg <= addr_reg;
                'h10: rdata_reg <= wdata_reg;
                'h20: rdata_reg <= is_read_op;
            endcase
        end
    end

    //-------------------------
    // AXI-Lite Signals
    //-------------------------
    // Stall while busy
    assign axil.arready = (state == IDLE);
    assign axil.awready = (state == IDLE) && !axil.arvalid;  // Read has priority
    assign axil.wready  = (state == IDLE) && axil.awvalid && !axil.arvalid;

    // Read response
    assign axil.rvalid = (state == READ_RESP);
    assign axil.rdata  = rdata_reg;
    assign axil.rresp  = 2'b00;  // OKAY

    // Write response
    assign axil.bvalid = (state == WRITE_RESP);
    assign axil.bresp  = 2'b00;  // OKAY

endmodule

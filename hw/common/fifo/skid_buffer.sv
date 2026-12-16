module skid_buffer #(
    parameter WIDTH = 1
) (
    input  logic             clk,
    input  logic             rstn,

    input  logic             s_valid,
    output logic             s_ready,
    input  logic [WIDTH-1:0] s_data,

    output logic             m_valid,
    input  logic             m_ready,
    output logic [WIDTH-1:0] m_data
);

    // 2-entry FIFO: breaks both valid and ready combinational paths.
    // s_ready = f(count)  — registered, no dependency on m_ready
    // m_valid = f(count)  — registered, no dependency on s_valid
    // m_data  = mem[rd]   — registered

    logic [WIDTH-1:0] mem [0:1];
    logic              wr_ptr, rd_ptr;
    logic [1:0]        count;

    assign s_ready = !count[1];     // count < 2
    assign m_valid = |count;        // count > 0
    assign m_data  = mem[rd_ptr];

    wire do_push = s_valid && s_ready;
    wire do_pop  = m_valid && m_ready;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            wr_ptr <= 0;
            rd_ptr <= 0;
            count  <= 0;
        end else begin
            if (do_push) begin
                mem[wr_ptr] <= s_data;
                wr_ptr      <= !wr_ptr;
            end
            if (do_pop)
                rd_ptr <= !rd_ptr;
            count <= count + do_push - do_pop;
        end
    end

    `ifdef FORMAL
        logic done_first_clk = 0;
        always_ff @(posedge clk) done_first_clk <= 1;
        always_comb rstn = done_first_clk;

        // Input stability (AXI assumption on upstream)
        always_ff @(posedge clk) begin
            if(done_first_clk && $past(rstn)) begin
                if($past(!s_ready) && $past(s_valid)) begin
                    assume($stable(s_valid));
                    assume($stable(s_data));
                end
            end
        end

        // Output stability (AXI obligation on downstream)
        always_ff @(posedge clk) begin
            if(done_first_clk && $past(rstn)) begin
                if($past(!m_ready) && $past(m_valid)) begin
                    assert($stable(m_valid));
                    assert($stable(m_data));
                end
            end
        end

        // Count bounds: no overflow
        always_ff @(posedge clk)
            if(rstn) assert(count <= 2'd2);

        // Pointer-count consistency
        always_ff @(posedge clk)
            if(rstn) assert(count[0] == (wr_ptr ^ rd_ptr));

        // Data conservation: no fabricated or lost data.
        // Pick an arbitrary value; track how many copies are in the FIFO.
        // If the FIFO ever outputs a value that was never pushed,
        // witness_cnt underflows and exceeds count.
        (* anyconst *) logic [WIDTH-1:0] witness;
        logic [1:0] witness_cnt;
        always_ff @(posedge clk) begin
            if(!rstn)
                witness_cnt <= 0;
            else
                witness_cnt <= witness_cnt
                    + (do_push && s_data == witness)
                    - (do_pop  && m_data == witness);
        end
        always_ff @(posedge clk)
            if(rstn) assert(witness_cnt <= count);

        // Cover: reachability (guards against vacuous pass)
        always_ff @(posedge clk) begin
            cover(rstn && count == 2'd2);
            cover(rstn && count == 0 && $past(count) > 0);
            cover(rstn && do_push && do_pop);
            cover(rstn && do_push && $past(do_push));
        end
    `endif

endmodule

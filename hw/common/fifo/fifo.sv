module fifo #(
    parameter WIDTH = 64,
    parameter DEPTH = 16,  // must be power of 2
    parameter REG_OUT = 0  // 0: async read (MLAB), 1: registered read (M20K)
) (
    input  logic clk,
    input  logic rstn,

    input  logic             push,
    input  logic             pop,
    input  logic [WIDTH-1:0] data_wr,
    output logic [WIDTH-1:0] data_rd,
    output logic             empty,
    output logic             full
);

    localparam ADDR_W = $clog2(DEPTH);

    (* ramstyle = "auto" *) logic [WIDTH-1:0] mem [DEPTH];

    logic [ADDR_W:0] wr_ptr, rd_ptr;

    wire [ADDR_W-1:0] wr_addr = wr_ptr[ADDR_W-1:0];
    wire [ADDR_W-1:0] rd_addr = rd_ptr[ADDR_W-1:0];

    wire ptr_empty = (wr_ptr == rd_ptr);
    wire ptr_full  = (wr_ptr[ADDR_W] != rd_ptr[ADDR_W]) && (wr_addr == rd_addr);

    // Synchronous write
    always_ff @(posedge clk)
        if (push && !full) mem[wr_addr] <= data_wr;

    generate
    if (REG_OUT == 0) begin : gen_async
        // -------------------------------------------------------
        // Async read — MLAB inference. Original behavior.
        // -------------------------------------------------------
        always_ff @(posedge clk) begin
            if (!rstn) begin
                wr_ptr <= '0;
                rd_ptr <= '0;
            end else begin
                if (push && !full)  wr_ptr <= wr_ptr + 1;
                if (pop  && !empty) rd_ptr <= rd_ptr + 1;
            end
        end

        assign data_rd = mem[rd_addr];
        assign empty   = ptr_empty;
        assign full    = ptr_full;

    end else begin : gen_reg
        // -------------------------------------------------------
        // Registered read — M20K inference, full-throughput FWFT.
        //
        // Prefetches one entry into mem_q.  Data is valid when
        // either prefetched (stored) or rd_inflight (bypass —
        // data arriving from memory this cycle).  Back-to-back
        // pops supported with no bubbles.
        //
        // Edge latency: empty/full may lag 1-2 cycles after
        // transitions (e.g. first push into empty FIFO takes
        // 2 cycles before consumer sees !empty).
        //
        // Effective capacity is DEPTH + 1 (one extra entry lives
        // in the prefetch register).
        //
        // Invariant: at most one of {rd_inflight, prefetched} is
        // asserted on any given cycle.
        // -------------------------------------------------------
        logic prefetched;   // mem_q holds stored consumer data
        logic rd_inflight;  // read issued last cycle, result arriving now

        wire out_valid = prefetched || rd_inflight;

        // Issue a read when RAM has data and output needs refilling.
        wire do_rd = !ptr_empty && (!out_valid || pop);

        always_ff @(posedge clk) begin
            if (!rstn) begin
                wr_ptr      <= '0;
                rd_ptr      <= '0;
                prefetched  <= 0;
                rd_inflight <= 0;
            end else begin
                if (push && !full) wr_ptr <= wr_ptr + 1;
                if (do_rd)         rd_ptr <= rd_ptr + 1;

                rd_inflight <= do_rd;

                if (rd_inflight && !pop) prefetched <= 1;
                else if (pop)            prefetched <= 0;
            end
        end

        // Registered memory read (M20K output register pattern)
        logic [WIDTH-1:0] mem_q;
        always_ff @(posedge clk)
            if (do_rd) mem_q <= mem[rd_addr];

        assign data_rd = mem_q;
        assign empty   = !out_valid;
        assign full    = ptr_full;
    end
    endgenerate

    // synopsys translate_off
    initial assert ((DEPTH & (DEPTH - 1)) == 0)
        else $fatal(1, "fifo: DEPTH must be a power of 2");
    // synopsys translate_on

endmodule
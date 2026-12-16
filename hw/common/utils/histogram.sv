module histogram #(
    parameter int unsigned LATENCY_W = 64,
    parameter int unsigned COUNTER_W = 64,
    parameter int unsigned SHIFT_W = ((LATENCY_W <= 1) ? 1 : $clog2(LATENCY_W)),
    parameter int unsigned NUM_EXACT_BINS = 512
) (
    input  logic clk,
    input  logic rstn,
    input  logic clear,

    output logic init_done,

    input  logic [SHIFT_W-1:0] bin_shift_cfg,
    input  logic sample_valid,
    input  logic [LATENCY_W-1:0] sample_latency,

    input  logic [$clog2(NUM_EXACT_BINS + 2)-1:0] rd_addr,
    input  logic rd_valid,
    output logic rd_data_valid,
    output logic [COUNTER_W-1:0] rd_data
);

    localparam int unsigned NUM_READ_WORDS = NUM_EXACT_BINS + 2;
    localparam int unsigned ADDR_W         = $clog2(NUM_READ_WORDS);

    localparam logic [LATENCY_W-1:0] EXACT_BINS_LIMIT = NUM_EXACT_BINS;
    localparam logic [COUNTER_W-1:0] ONE              = {{COUNTER_W-1{1'b0}}, 1'b1};
    localparam logic [ADDR_W-1:0] ADDR_OVERFLOW       = NUM_EXACT_BINS;
    localparam logic [ADDR_W-1:0] ADDR_TOTAL          = NUM_EXACT_BINS + 1;

    // Address map:
    //   [0 .. NUM_EXACT_BINS-1] : exact histogram bins
    //   [NUM_EXACT_BINS]        : overflow_count
    //   [NUM_EXACT_BINS + 1]    : total_seen

    // Two mirrored RAMs keep the sample update path at one exact-bin update
    // per cycle while still allowing an independent readout port.
    (* ramstyle = "M20K" *) logic [COUNTER_W-1:0] hist_update [0:NUM_EXACT_BINS-1];
    (* ramstyle = "M20K" *) logic [COUNTER_W-1:0] hist_read   [0:NUM_EXACT_BINS-1];

    logic init_busy;
    logic [ADDR_W-1:0] init_addr;
    logic [SHIFT_W-1:0] bin_shift_active;

    logic sample_fire;
    logic sample_s0_valid;
    logic [LATENCY_W-1:0] sample_s0_latency;
    logic sample_s1_valid;
    logic sample_s1_is_exact;
    logic [ADDR_W-1:0] sample_s1_bin;
    logic [LATENCY_W-1:0] sample_latency_scaled;
    logic sample_class_is_exact;
    logic [ADDR_W-1:0] sample_class_bin;

    logic sample_s2_valid;
    logic [ADDR_W-1:0] sample_s2_addr;
    logic [COUNTER_W-1:0] sample_s2_base_q;
    logic [COUNTER_W-1:0] sample_base_data;

    logic last_commit_valid;
    logic [ADDR_W-1:0] last_commit_addr;
    logic [COUNTER_W-1:0] last_commit_data;

    logic commit_valid;
    logic [ADDR_W-1:0] commit_addr;
    logic [COUNTER_W-1:0] commit_data;
    logic write_valid;
    logic [ADDR_W-1:0] write_addr;
    logic [COUNTER_W-1:0] write_data;

    logic [COUNTER_W-1:0] overflow_count;
    logic [COUNTER_W-1:0] total_seen;

    logic rd_fire;
    logic rd_pipe_valid;
    logic rd_pipe_is_bin;
    logic rd_pipe_bypass_valid;
    logic [COUNTER_W-1:0] rd_pipe_direct_data;
    logic [COUNTER_W-1:0] rd_pipe_bypass_data;
    logic [COUNTER_W-1:0] rd_ram_q;

    function automatic [SHIFT_W-1:0] clamp_shift(input logic [SHIFT_W-1:0] value);
        begin
            if (value >= LATENCY_W)
                clamp_shift = LATENCY_W - 1;
            else
                clamp_shift = value;
        end
    endfunction

    always_comb begin
        init_done            = !init_busy;
        sample_fire          = init_done && sample_valid && !clear;
        rd_fire              = init_done && rd_valid && !clear;
        sample_latency_scaled = sample_s0_latency >> bin_shift_active;
        sample_class_is_exact = sample_latency_scaled < EXACT_BINS_LIMIT;
        sample_class_bin      = sample_latency_scaled[ADDR_W-1:0];

        commit_valid = sample_s2_valid;
        commit_addr  = sample_s2_addr;
        commit_data  = sample_s2_base_q + ONE;

        sample_base_data = hist_update[sample_s1_bin];
        if (commit_valid && (sample_s1_bin == commit_addr))
            sample_base_data = commit_data;
        else if (write_valid && (sample_s1_bin == write_addr))
            sample_base_data = write_data;
        else if (last_commit_valid && (sample_s1_bin == last_commit_addr))
            sample_base_data = last_commit_data;
    end

    // =========================================
    // Init / RAM writeback
    // =========================================

    always_ff @(posedge clk) begin
        if (!rstn) begin
            init_busy         <= 1;
            init_addr         <= '0;
            bin_shift_active  <= '0;
            write_valid       <= 0;
            write_addr        <= '0;
            write_data        <= '0;
            last_commit_valid <= 0;
            last_commit_addr  <= '0;
            last_commit_data  <= '0;
        end else if (clear) begin
            init_busy         <= 1;
            init_addr         <= '0;
            write_valid       <= 0;
            write_addr        <= '0;
            write_data        <= '0;
            last_commit_valid <= 0;
            last_commit_addr  <= '0;
            last_commit_data  <= '0;
        end else begin
            if (init_busy) begin
                // Scrub the exact-bin RAMs one address per cycle.
                hist_update[init_addr] <= '0;
                hist_read[init_addr]   <= '0;

                if (init_addr == NUM_EXACT_BINS - 1) begin
                    init_busy         <= 0;
                    init_addr         <= '0;
                    bin_shift_active  <= clamp_shift(bin_shift_cfg);
                end else begin
                    init_addr <= init_addr + 1'b1;
                end
            end else begin
                if (write_valid) begin
                    hist_update[write_addr] <= write_data;
                    hist_read[write_addr]   <= write_data;
                end

                last_commit_valid <= write_valid;
                if (write_valid) begin
                    last_commit_addr <= write_addr;
                    last_commit_data <= write_data;
                end

                write_valid <= commit_valid;
                if (commit_valid) begin
                    write_addr <= commit_addr;
                    write_data <= commit_data;
                end
            end
        end
    end

    // =========================================
    // Sample / update pipeline
    // =========================================

    always_ff @(posedge clk) begin
        if (!rstn) begin
            sample_s0_valid   <= 0;
            sample_s0_latency <= '0;
            sample_s1_valid   <= 0;
            sample_s1_is_exact <= 0;
            sample_s1_bin     <= '0;
            sample_s2_valid   <= 0;
            sample_s2_addr    <= '0;
            sample_s2_base_q  <= '0;
            overflow_count    <= '0;
            total_seen        <= '0;
        end else if (clear) begin
            sample_s0_valid    <= 0;
            sample_s0_latency  <= '0;
            sample_s1_valid    <= 0;
            sample_s1_is_exact <= 0;
            sample_s1_bin      <= '0;
            sample_s2_valid    <= 0;
            sample_s2_addr     <= '0;
            sample_s2_base_q   <= '0;
            overflow_count     <= '0;
            total_seen         <= '0;
        end else begin
            // Pipeline:
            //   sample_fire -> S0 capture -> S1 classify -> S2 RAM/base capture -> commit -> writeback
            sample_s0_valid <= sample_fire;
            if (sample_fire)
                sample_s0_latency <= sample_latency;

            sample_s1_valid <= sample_s0_valid;
            if (sample_s0_valid) begin
                sample_s1_is_exact <= sample_class_is_exact;
                sample_s1_bin      <= sample_class_bin;
            end

            if (sample_s1_valid)
                total_seen <= total_seen + ONE;

            if (sample_s1_valid && !sample_s1_is_exact)
                overflow_count <= overflow_count + ONE;

            sample_s2_valid <= sample_s1_valid && sample_s1_is_exact;
            if (sample_s1_valid && sample_s1_is_exact) begin
                sample_s2_addr   <= sample_s1_bin;
                sample_s2_base_q <= sample_base_data;
            end
        end
    end

    // =========================================
    // Readout path
    // =========================================

    always_ff @(posedge clk) begin
        if (!rstn) begin
            rd_pipe_valid        <= 0;
            rd_pipe_is_bin       <= 0;
            rd_pipe_bypass_valid <= 0;
            rd_pipe_direct_data  <= '0;
            rd_pipe_bypass_data  <= '0;
            rd_ram_q             <= '0;
            rd_data_valid        <= 0;
            rd_data              <= '0;
        end else if (clear) begin
            rd_pipe_valid        <= 0;
            rd_pipe_is_bin       <= 0;
            rd_pipe_bypass_valid <= 0;
            rd_pipe_direct_data  <= '0;
            rd_pipe_bypass_data  <= '0;
            rd_ram_q             <= '0;
            rd_data_valid        <= 0;
            rd_data              <= '0;
        end else begin
            // One-cycle request / response once the histogram is initialized.
            rd_data_valid <= rd_pipe_valid;
            if (rd_pipe_valid) begin
                if (rd_pipe_is_bin)
                    rd_data <= rd_pipe_bypass_valid ? rd_pipe_bypass_data : rd_ram_q;
                else
                    rd_data <= rd_pipe_direct_data;
            end

            rd_pipe_valid <= rd_fire;
            if (rd_fire) begin
                if (rd_addr < NUM_EXACT_BINS) begin
                    rd_pipe_is_bin <= 1;
                    rd_ram_q       <= hist_read[rd_addr];

                    if (commit_valid && (rd_addr == commit_addr)) begin
                        rd_pipe_bypass_valid <= 1;
                        rd_pipe_bypass_data  <= commit_data;
                    end else if (write_valid && (rd_addr == write_addr)) begin
                        rd_pipe_bypass_valid <= 1;
                        rd_pipe_bypass_data  <= write_data;
                    end else if (last_commit_valid && (rd_addr == last_commit_addr)) begin
                        rd_pipe_bypass_valid <= 1;
                        rd_pipe_bypass_data  <= last_commit_data;
                    end else begin
                        rd_pipe_bypass_valid <= 0;
                        rd_pipe_bypass_data  <= '0;
                    end
                end else begin
                    rd_pipe_is_bin       <= 0;
                    rd_ram_q             <= '0;
                    rd_pipe_bypass_valid <= 0;
                    rd_pipe_bypass_data  <= '0;

                    case (rd_addr)
                        ADDR_OVERFLOW: rd_pipe_direct_data <= overflow_count;
                        ADDR_TOTAL:    rd_pipe_direct_data <= total_seen;
                        default:       rd_pipe_direct_data <= '0;
                    endcase
                end
            end else begin
                rd_pipe_is_bin       <= 0;
                rd_pipe_bypass_valid <= 0;
                rd_pipe_bypass_data  <= '0;
                rd_pipe_direct_data  <= '0;
            end
        end
    end

endmodule

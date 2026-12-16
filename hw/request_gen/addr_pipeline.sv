// 5-stage address pipeline: hash a key to bucket lock/key/data addresses.
//
// S0: register inputs        capture key/timestamp for DSP-friendly hashing
// S1: hash multiplies        key * BUCKET_MULT, key * SLOT_MULT
// S2: barrel shifts           extract bucket_idx, slot_idx
// S3: offset multiplies       bucket_idx * bucket_lines, slot_idx * slot_lines
// S4: final addresses         table_base + offsets << 6

module addr_pipeline #(
    parameter P0_STAGES = 0
) (
    input clk,
    input rstn,

    // Request input (one-shot pulse when accepted)
    input  logic        req_valid,
    input  logic [31:0] req_key,
    input  logic [63:0] req_timestamp,

    // Config (stable while enabled)
    input  logic [63:0] table_base_addr,
    input  logic [ 5:0] num_buckets_power,
    input  logic [ 5:0] slots_per_bucket_pow,
    input  logic [ 3:0] slot_key_lines,
    input  logic [ 3:0] slot_data_lines,

    // Output
    output logic        out_valid,
    output logic [63:0] lock_addr,
    output logic [63:0] key_addr,
    output logic [63:0] data_addr,
    output logic [31:0] out_key,
    output logic [63:0] out_timestamp,
    output logic        pipe_busy
);

    // Knuth multiplicative hash (golden ratio * 2^32)
    localparam [31:0] BUCKET_MULT = 32'h9E3779B1;
    // MurmurHash3 finalizer constant
    localparam [31:0] SLOT_MULT   = 32'h85EBCA6B;

    // =========================================
    // Precomputed table geometry (cache-line units)
    // =========================================
    // Stable while enabled; converge 2 cycles after register writes.
    //   slot_lines   = slot_key_lines + slot_data_lines
    //   bucket_lines = 1 (lock) + slots_per_bucket * slot_lines

    logic [ 7:0] slot_lines;
    logic [31:0] bucket_lines;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            slot_lines   <= '0;
            bucket_lines <= '0;
        end else begin
            slot_lines   <= {4'd0, slot_key_lines} + {4'd0, slot_data_lines};
            bucket_lines <= 32'd1 + (32'(slot_lines) << slots_per_bucket_pow);
        end
    end

    // hash >> (32 - P) extracts the top P bits as the index
    wire [5:0] bucket_shift = 6'd32 - num_buckets_power;
    wire [5:0] slot_shift   = 6'd32 - slots_per_bucket_pow;

    // --- Stage 0: Register hash inputs ---
    logic        p0_valid;
    logic [31:0] p0_key;
    logic [63:0] p0_timestamp;

    always_ff @(posedge clk) begin
        if (!rstn)
            p0_valid <= 0;
        else begin
            p0_valid <= req_valid;
            if (req_valid) begin
                p0_key       <= req_key;
                p0_timestamp <= req_timestamp;
            end
        end
    end

    // --- Stage 0_N: Extra pipeline registers to break M20K-to-DSP path ---
    logic        p0_N_valid [0:P0_STAGES];
    logic [31:0] p0_N_key   [0:P0_STAGES];
    logic [63:0] p0_N_ts    [0:P0_STAGES];

    assign p0_N_valid[0] = p0_valid;
    assign p0_N_key[0]   = p0_key;
    assign p0_N_ts[0]    = p0_timestamp;

    genvar gi;
    generate
        for (gi = 0; gi < P0_STAGES; gi++) begin : gen_p0_pipe
            always_ff @(posedge clk) begin
                if (!rstn)
                    p0_N_valid[gi+1] <= 0;
                else begin
                    p0_N_valid[gi+1] <= p0_N_valid[gi];
                    if (p0_N_valid[gi]) begin
                        p0_N_key[gi+1] <= p0_N_key[gi];
                        p0_N_ts[gi+1]  <= p0_N_ts[gi];
                    end
                end
            end
        end
    endgenerate

    // --- Stage 1: Hash multiply ---
    logic        p1_valid;
    logic [31:0] p1_bucket_hash;
    logic [31:0] p1_slot_hash;
    logic [31:0] p1_key;
    logic [63:0] p1_timestamp;

    always_ff @(posedge clk) begin
        if (!rstn)
            p1_valid <= 0;
        else begin
            p1_valid <= p0_N_valid[P0_STAGES];
            if (p0_N_valid[P0_STAGES]) begin
                p1_bucket_hash <= p0_N_key[P0_STAGES] * BUCKET_MULT;
                p1_slot_hash   <= p0_N_key[P0_STAGES] * SLOT_MULT;
                p1_key         <= p0_N_key[P0_STAGES];
                p1_timestamp   <= p0_N_ts[P0_STAGES];
            end
        end
    end

    // --- Stage 2: Extract indices ---
    logic        p2_valid;
    logic [31:0] p2_bucket_idx;
    logic [31:0] p2_slot_idx;
    logic [31:0] p2_key;
    logic [63:0] p2_timestamp;

    always_ff @(posedge clk) begin
        if (!rstn)
            p2_valid <= 0;
        else begin
            p2_valid <= p1_valid;
            if (p1_valid) begin
                p2_bucket_idx <= p1_bucket_hash >> bucket_shift;
                p2_slot_idx   <= p1_slot_hash >> slot_shift;
                p2_key        <= p1_key;
                p2_timestamp  <= p1_timestamp;
            end
        end
    end

    // --- Stage 3: Offset multiplies + intra-bucket offsets ---
    logic        p3_valid;
    logic [31:0] p3_bucket_offset;
    logic [31:0] p3_key_intra;
    logic [31:0] p3_data_intra;
    logic [31:0] p3_key;
    logic [63:0] p3_timestamp;

    always_ff @(posedge clk) begin
        if (!rstn)
            p3_valid <= 0;
        else begin
            p3_valid <= p2_valid;
            if (p2_valid) begin
                p3_bucket_offset <= p2_bucket_idx * bucket_lines;
                p3_key_intra     <= 32'd1 + p2_slot_idx * 32'(slot_lines);
                p3_data_intra    <= 32'd1 + p2_slot_idx * 32'(slot_lines) + 32'(slot_key_lines);
                p3_key           <= p2_key;
                p3_timestamp     <= p2_timestamp;
            end
        end
    end

    // --- Stage 4: Final addresses ---
    always_ff @(posedge clk) begin
        if (!rstn)
            out_valid <= 0;
        else begin
            out_valid <= p3_valid;
            if (p3_valid) begin
                lock_addr     <= table_base_addr + ({32'd0, p3_bucket_offset} << 6);
                key_addr      <= table_base_addr + ({32'd0, p3_bucket_offset + p3_key_intra} << 6);
                data_addr     <= table_base_addr + ({32'd0, p3_bucket_offset + p3_data_intra} << 6);
                out_key       <= p3_key;
                out_timestamp <= p3_timestamp;
            end
        end
    end

    // pipe_busy: true if any stage has valid data in flight
    logic p0_N_any_valid;
    always_comb begin
        p0_N_any_valid = 0;
        for (int i = 1; i <= P0_STAGES; i++)
            p0_N_any_valid |= p0_N_valid[i];
    end

    assign pipe_busy = p0_valid || p0_N_any_valid || p1_valid || p2_valid || p3_valid || out_valid;

endmodule

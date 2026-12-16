import reg_tree_pkg::*;

// Zipf-distributed key generator for LARGE, runtime-programmable key spaces.
//
// Drop-in replacement for zipf_alias (identical port list) that decouples the
// key space from on-chip memory.  zipf_alias stores one alias entry per key,
// so a 2^20 key space costs 2^20 entries; this module stores one alias entry
// per *segment* of the key space, so any key space up to 2^KEY_W is covered by
// a fixed NUM_SEGS-entry table.
//
//   key space  |  zipf_alias entries  |  big_zipf_alias entries
//   -----------+----------------------+------------------------
//   64 Ki      |  65,536              |  <= NUM_SEGS (1024)
//   1 Mi       |  1,048,576           |  <= NUM_SEGS (1024)
//   256 Mi     |  infeasible          |  <= NUM_SEGS (1024)
//
// HOW IT WORKS
//
// Software partitions the key space into segments.  Each segment is a
// contiguous run of keys with a power-of-two width:
//
//     segment s  =  [ base[s] , base[s] + mask[s] + 1 )     mask = 2^n - 1
//
// Software computes the exact target mass of each segment and builds Vose
// alias tables over the segments (not over the keys).  At runtime:
//
//     1. LFSR A picks a segment index, LFSR B a threshold
//     2. one alias compare selects the final segment
//     3. LFSR C supplies uniform bits inside that segment
//     4. key = base[s] + (rand & mask[s])
//
// The width is held as a ready-made mask rather than a bit count: software can
// compute 2^n-1 just as easily as n, and it keeps a barrel shifter off the
// M20K output, which is where the timing budget is tightest.
//
// The emitted pmf is therefore a staircase: exact per-segment mass, uniform
// within each segment.  Choosing segments so that the target pmf is nearly
// flat across each one keeps the approximation tight.  For Zipf the natural
// choice is dyadic bands [2^j, 2^(j+1)) subdivided into S equal sub-bands,
// which bounds the within-segment density ratio at 2^(alpha/S) -- with S=32
// and alpha<=2 that is a <=4.4% per-key deviation, while every aggregate
// statistic over a segment boundary stays exact.  See tb_big_zipf_alias.sv,
// which measures both the model error and the sampled error against true Zipf.
//
// The key space is a pure software decision: nothing in this module knows or
// cares how many keys exist.  Reprogramming the segment table switches between
// a 64 Ki and a 1 Mi key space with no resynthesis.
//
// Throughput: 1 key/cycle sustained.
// Latency:    LAT_FIRE_TO_VALID cycles from fire to valid output.
//
// NUM_SEGS must be a power of 2.
// PROB_W must be <= 16 (shares the 64-bit write-data word with the alias index).

// SINGLE-BANK variant: no double-buffer, 1*NUM_SEGS M20K, no BANK atomic commit
// Drop-in port-compatible with big_zipf_alias; SW must disable before reprogramming
module big_zipf_alias_single #(
    parameter IS_PUT   = 0,
    parameter NUM_SEGS = 1024,
    parameter PROB_W   = 16,
    parameter KEY_W    = 32
) (
    input  logic        clk,
    input  logic        rstn,

    input  logic [63:0] glob_timestamp,
    input  reg_tree_req_t  tree_req,
    output reg_tree_resp_t tree_resp,

    output logic        valid,
    input  logic        ready,

    output logic        is_put,
    output logic [31:0] key,
    output logic [63:0] timestamp
);

    localparam SEG_W = $clog2(NUM_SEGS);

    // fire -> s1 -> s2 -> s3 -> s4 -> skid.  Checked by the testbench.
    //
    // Every M20K output feeds a register before it feeds any logic, and both
    // RAM address ports are driven by registers.  That costs two cycles over
    // the obvious 3-stage arrangement and buys back ~1.5 ns of setup slack --
    // a trade worth taking here, since nothing downstream of a load generator
    // cares about its latency and the throughput is 1 key/cycle either way.
    localparam LAT_FIRE_TO_VALID = 5;

    // Cross-section wires (defined in later sections)
    wire fire;
    wire out_ready_pre;

    // =========================================
    // 1. Register Interface
    // =========================================
    //
    // OFFSET  NAME          R/W  DESCRIPTION
    // 0       MAGIC/ENABLE  RW   W: bit[0]=enable, bit[1]=open_loop
    //                            R: MAGIC (64'hB16A_51A5) single-bank
    //                            open_loop: 0=closed-loop (default, gated by
    //                            downstream ready), 1=open-loop (pipeline
    //                            advances every cycle, beats the consumer
    //                            can't accept are dropped). Only mutate
    //                            while reg_enable=0.
    // 1       STATUS        R    keys generated count
    // 2       DELAY         RW   [31:0] cycles between keys (0 = max rate)
    // 3       TABLE_ADDR    RW   [SEG_W-1:0] table write pointer, shared by
    //                            ALIAS_DATA and SEG_DATA
    // 4       ALIAS_DATA    W    [PROB_W-1:0]=prob  [16 +: SEG_W]=alias seg
    //                            auto-increments TABLE_ADDR after each write
    // 5       SEED_A        RW   W: load LFSR A (segment index)
    // 6       SEED_B        RW   W: load LFSR B (alias threshold)
    // 7       TS_MODE       RW   bit[0]: 0=legacy (sample glob_timestamp at
    //                            fire), 1=accumulator (t0 + n*delay, t0
    //                            captured at first fire).
    //                            Only mutate while reg_enable=0.
    // 8       BANK          R    0 (single-bank, no double-buffer; writes ignored)
    // 9       STAT_DROPPED  R    [63:0] count of open-loop beats the
    //                            consumer rejected (only increments while
    //                            open_loop=1). Reset on rstn.
    // 10      SEG_DATA      W    [31:0] =segment base key
    //                            [63:32]=segment mask, must be 2^n - 1
    //                            auto-increments TABLE_ADDR after each write
    // 11      SEED_C        RW   W: load LFSR C (within-segment uniform)
    // 12      KEY_LIMIT     RW   [31:0] declared key-space bound. Purely
    //                            informational: keys are NOT clamped, but any
    //                            key >= KEY_LIMIT bumps STAT_OOR. Lets the
    //                            host catch a mis-built segment table.
    //                            Reset = all ones (check disabled).
    // 13      STAT_OOR      R    [63:0] count of emitted keys >= KEY_LIMIT
    // 14      CFG_NUM_SEGS  R    NUM_SEGS -- synthesized table capacity, so
    //                            the host can size its segmentation at runtime
    // 15      KEY_OFFSET    RW   [31:0] hot-set offset added to composed key
    //                            with modulo KEY_LIMIT wrap (single subtract,
    //                            requires offset < KEY_LIMIT; SW must % limit).
    //                            Reset 0. No effect when KEY_LIMIT=all-ones.
    //
    // TABLE LOAD SEQUENCE (single-bank, must disable before reprogramming):
    //     write TABLE_ADDR = 0;  for s in 0..NUM_SEGS-1: write ALIAS_DATA[s]
    //     write TABLE_ADDR = 0;  for s in 0..NUM_SEGS-1: write SEG_DATA[s]
    //     // no BANK toggle
    //
    // The pipeline indexes the table with SEG_W uniform bits, so ALL NUM_SEGS
    // entries are live -- there is no "segment count" register to short the
    // table.  A segmentation that needs fewer than NUM_SEGS segments must pad
    // the remainder with zero-mass entries; Vose assigns those prob=0, so they
    // always take their alias and never emit a key of their own.  Leaving them
    // unwritten emits garbage keys instead.

    localparam [63:0] MAGIC = 64'hB16A_51A5;
    wire reg_wr = tree_req.valid && tree_req.wr;

    logic               reg_enable;
    logic               reg_open_loop;
    logic [31:0]        reg_delay;
    logic               reg_ts_mode;
    wire                active_bank = 1'b0;
    logic [SEG_W-1:0]   table_addr;
    logic [KEY_W-1:0]   reg_key_limit;
    logic [KEY_W-1:0]   reg_key_offset;
    logic [63:0]        keys_generated;
    logic [63:0]        dropped_count;
    logic [63:0]        oor_count;
    always_ff @(posedge clk) begin
        if (!rstn) begin
            reg_enable    <= 0;
            reg_open_loop <= 0;
            reg_delay     <= '0;
            reg_ts_mode   <= 0;
            table_addr    <= '0;
            reg_key_limit <= {KEY_W{1'b1}};
            reg_key_offset <= '0;
        end else if (reg_wr) begin
            case (tree_req.offset)
                0: begin
                    reg_enable    <= tree_req.wdata[0];
                    reg_open_loop <= tree_req.wdata[1];
                end
                2:  reg_delay     <= tree_req.wdata[31:0];
                3:  table_addr    <= tree_req.wdata[SEG_W-1:0];
                4:  table_addr    <= table_addr + 1;
                7:  reg_ts_mode   <= tree_req.wdata[0];
                10: table_addr    <= table_addr + 1;
                12: reg_key_limit <= tree_req.wdata[KEY_W-1:0];
                15: reg_key_offset <= tree_req.wdata[KEY_W-1:0];
                default: ;
            endcase
        end
    end

    logic [63:0] reg_rdata;
    always_comb begin
        reg_rdata = 64'hDEAD_BEEF;
        case (tree_req.offset)
            0:  reg_rdata = MAGIC;
            1:  reg_rdata = keys_generated;
            2:  reg_rdata = 64'(reg_delay);
            3:  reg_rdata = 64'(table_addr);
            5:  reg_rdata = 64'(lfsr_a);
            6:  reg_rdata = 64'(lfsr_b);
            7:  reg_rdata = 64'(reg_ts_mode);
            8:  reg_rdata = 64'h0; // single-bank
            9:  reg_rdata = dropped_count;
            11: reg_rdata = 64'(lfsr_c);
            12: reg_rdata = 64'(reg_key_limit);
            13: reg_rdata = oor_count;
            14: reg_rdata = 64'(NUM_SEGS);
            15: reg_rdata = 64'(reg_key_offset);
            default: ;
        endcase
    end

    always_ff @(posedge clk) begin
        if (!rstn) tree_resp <= '0;
        else begin
            tree_resp.ack   <= tree_req.valid;
            tree_resp.rdata <= reg_rdata;
        end
    end

    // =========================================
    // 2. PRNG -- Three 32-bit Fibonacci LFSRs, advanced 32 steps per fire
    // =========================================
    //
    // LFSR A (segment index):    x^32 + x^22 + x^2  + x    + 1
    // LFSR B (alias threshold):  x^32 + x^30 + x^26 + x^25 + 1
    // LFSR C (intra-segment):    x^32 + x^31 + x^29 + x    + 1
    //
    // A single-step LFSR shifts by one bit per cycle, so the W-bit word taken
    // on cycle t shares W-1 of its bits with the word taken on cycle t+1 --
    // successive samples are then near-deterministically related, which shows
    // up in the generated access stream as structure that is not in the target
    // distribution.  Advancing 32 steps per fire makes consecutive words
    // non-overlapping.  The unrolled loop collapses to a fixed XOR matrix
    // (~2 LUT levels), so this is nearly free.
    //
    // Writing a seed of 0 is rejected (LFSR locks up at all-zero).

    localparam int         ADVANCE        = 32;
    localparam [31:0]      TAPS_A         = 32'h8020_0003;  // bits 31,21,1,0
    localparam [31:0]      TAPS_B         = 32'hA300_0000;  // bits 31,29,25,24
    localparam [31:0]      TAPS_C         = 32'hD000_0001;  // bits 31,30,28,0
    localparam [31:0]      DEFAULT_SEED_A = 32'hDEAD_BEEF;
    localparam [31:0]      DEFAULT_SEED_B = 32'hCAFE_BABE;
    localparam [31:0]      DEFAULT_SEED_C = 32'h1234_5678;

    function automatic logic [31:0] lfsr_adv(input logic [31:0] s,
                                             input logic [31:0] taps);
        logic [31:0] t;
        begin
            t = s;
            for (int i = 0; i < ADVANCE; i++)
                t = {t[30:0], ^(t & taps)};
            lfsr_adv = t;
        end
    endfunction

    logic [31:0] lfsr_a;
    logic [31:0] lfsr_b;
    logic [31:0] lfsr_c;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            lfsr_a <= DEFAULT_SEED_A;
            lfsr_b <= DEFAULT_SEED_B;
            lfsr_c <= DEFAULT_SEED_C;
        end else if (reg_wr && tree_req.offset == 5) begin
            lfsr_a <= (tree_req.wdata[31:0] == '0) ? DEFAULT_SEED_A : tree_req.wdata[31:0];
        end else if (reg_wr && tree_req.offset == 6) begin
            lfsr_b <= (tree_req.wdata[31:0] == '0) ? DEFAULT_SEED_B : tree_req.wdata[31:0];
        end else if (reg_wr && tree_req.offset == 11) begin
            lfsr_c <= (tree_req.wdata[31:0] == '0) ? DEFAULT_SEED_C : tree_req.wdata[31:0];
        end else if (fire) begin
            lfsr_a <= lfsr_adv(lfsr_a, TAPS_A);
            lfsr_b <= lfsr_adv(lfsr_b, TAPS_B);
            lfsr_c <= lfsr_adv(lfsr_c, TAPS_C);
        end
    end

    // =========================================
    // 3. Tables -- M20K Simple Dual-Port RAMs (double-buffered)
    // =========================================
    //
    // Two logical tables, both indexed by segment:
    //   alias table : {prob, alias}  -- Vose alias pair over segments
    //   seg table   : {base, mask}   -- geometry of each segment
    //
    // Port A (write): register interface, targets the back bank
    //                 (~active_bank) so SW can preload while the pipeline
    //                 keeps reading the front bank.
    // Port B (read):  pipeline, indexes the front bank (active_bank).

    (* ramstyle = "M20K" *) logic [PROB_W-1:0] prob_ram  [0:NUM_SEGS-1];
    (* ramstyle = "M20K" *) logic [SEG_W-1:0]  alias_ram [0:NUM_SEGS-1];
    (* ramstyle = "M20K" *) logic [KEY_W-1:0]  base_ram  [0:NUM_SEGS-1];
    (* ramstyle = "M20K" *) logic [KEY_W-1:0]  mask_ram  [0:NUM_SEGS-1];

    // Write ports
    always_ff @(posedge clk) begin
        if (reg_wr && tree_req.offset == 4) begin
            prob_ram [table_addr] <= tree_req.wdata[PROB_W-1:0];
            alias_ram[table_addr] <= tree_req.wdata[16 +: SEG_W];
        end
        if (reg_wr && tree_req.offset == 10) begin
            base_ram [table_addr] <= tree_req.wdata[KEY_W-1:0];
            mask_ram [table_addr] <= tree_req.wdata[32 +: KEY_W];
        end
    end

    // =========================================
    // 4. Delay Counter + Scheduled Timestamp
    // =========================================
    logic [31:0] delay_cnt;

    // Scheduled timestamp: t0 + n*reg_delay, advanced as an accumulator on
    // each fire. Decouples reported "request timestamp" from when fire
    // actually happens, so backpressure-induced wait shows up as latency.
    //
    // t0 is captured at the FIRST fire after enable_rise (not at the rising
    // edge itself) so that host AXIL/reg_tree write latency is excluded and
    // t0 is anchored to a downstream-synchronized event.
    //
    // SW contract: hold reg_delay constant while reg_enable=1.
    logic [63:0] next_sched_ts;
    logic        prev_enable;
    logic        t0_pending;
    wire         enable_rise = reg_enable && !prev_enable;
    // `enable_rise` included so that a same-cycle (enable_rise && fire) still
    // captures glob_timestamp (t0_pending hasn't been registered to 1 yet).
    wire [63:0]  ts_to_use   = (t0_pending || enable_rise) ? glob_timestamp : next_sched_ts;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            next_sched_ts <= '0;
            prev_enable   <= 1'b0;
            t0_pending    <= 1'b0;
        end else begin
            prev_enable <= reg_enable;
            if (enable_rise)
                t0_pending <= 1'b1;
            if (fire) begin
                t0_pending    <= 1'b0;
                next_sched_ts <= ts_to_use + 64'(reg_delay);
            end
        end
    end

    always_ff @(posedge clk) begin
        if (!rstn)
            delay_cnt <= '0;
        else if (fire)
            delay_cnt <= reg_delay;
        else if (delay_cnt != 0)
            delay_cnt <= delay_cnt - 1;
    end

    // =========================================
    // 5. Segmented Alias Pipeline
    // =========================================
    //
    //   fire:  LFSR A/B/C snapshot -> alias table read address
    //   s1:    alias data ready -> alias compare -> register the segment
    //   s2:    registered segment index -> seg table read address
    //   s3:    seg data ready -> base + (rand & mask) -> register the key
    //   s4:    registered key -> skid buffer, range check
    //
    // Two rules drive this layout, both learned from a failed timing run at
    // 400 MHz (M20K clock-to-out alone was 1.22 ns of the 2.50 ns budget):
    //
    //   * nothing combinational between an M20K output and the next register
    //   * both RAM address ports driven straight from a register
    //
    // The pipeline is rigid: every stage advances together on pipe_advance.
    // A per-stage ready chain would put four levels of logic between the skid
    // and fire; with a 2-deep output skid absorbing the elasticity, lockstep
    // costs nothing at 1 key/cycle and keeps that path one level deep.

    logic              s1_valid, s2_valid, s3_valid, s4_valid;

    logic [PROB_W-1:0] s1_threshold;
    logic [SEG_W-1:0]  s1_index;
    logic [KEY_W-1:0]  s1_rand;
    logic [63:0]       s1_timestamp;

    logic [SEG_W-1:0]  s2_seg;
    logic [KEY_W-1:0]  s2_rand;
    logic [63:0]       s2_timestamp;

    logic [KEY_W-1:0]  s3_rand;
    logic [63:0]       s3_timestamp;

    logic [KEY_W-1:0]  s4_base;
    logic [KEY_W-1:0]  s4_masked;
    logic [63:0]       s4_timestamp;

    // In open-loop mode the pipeline advances every cycle; downstream
    // backpressure is sampled only at the skid input to detect drops.
    wire pipe_advance = reg_open_loop ? 1'b1 : (!s4_valid || out_ready_pre);
    wire issue        = reg_enable && (delay_cnt == 0);
    assign fire       = issue && pipe_advance;

    always_ff @(posedge clk) begin
        if (!rstn) begin
            s1_valid <= 1'b0;
            s2_valid <= 1'b0;
            s3_valid <= 1'b0;
            s4_valid <= 1'b0;
        end else if (pipe_advance) begin
            s1_valid <= issue;
            s2_valid <= s1_valid;
            s3_valid <= s2_valid;
            s4_valid <= s3_valid;
        end
    end

    // --- fire: issue alias table read, latch the LFSR snapshot ---
    logic [PROB_W-1:0] prob_rd;
    logic [SEG_W-1:0]  alias_rd;

    always_ff @(posedge clk) begin
        if (fire) begin
            prob_rd  <= prob_ram [lfsr_a[SEG_W-1:0]];
            alias_rd <= alias_ram[lfsr_a[SEG_W-1:0]];

            s1_threshold <= lfsr_b[PROB_W-1:0];
            s1_index     <= lfsr_a[SEG_W-1:0];
            s1_rand      <= lfsr_c[KEY_W-1:0];
            s1_timestamp <= reg_ts_mode ? ts_to_use : glob_timestamp;
        end
    end

    // --- s1: alias compare, then register the result ---
    wire [SEG_W-1:0] selected_seg = (s1_threshold < prob_rd) ? s1_index : alias_rd;

    always_ff @(posedge clk) begin
        if (pipe_advance) begin
            s2_seg       <= selected_seg;
            s2_rand      <= s1_rand;
            s2_timestamp <= s1_timestamp;
        end
    end

    // --- s2: seg table read off the registered segment index ---
    logic [KEY_W-1:0] seg_base_rd;
    logic [KEY_W-1:0] seg_mask_rd;

    always_ff @(posedge clk) begin
        if (pipe_advance && s2_valid) begin
            seg_base_rd <= base_ram[s2_seg];
            seg_mask_rd <= mask_ram[s2_seg];
        end
    end

    always_ff @(posedge clk) begin
        if (pipe_advance) begin
            s3_rand      <= s2_rand;
            s3_timestamp <= s2_timestamp;
        end
    end

    // --- s3: mask the uniform draw, register it next to the base ---
    // Only the AND sits between the M20K output and a register.  The add is
    // deliberately NOT done here: base + masked is a 32-bit carry chain, and
    // stacking it behind the RAM's 1.22 ns clock-to-out is what blew the
    // budget before.  Splitting them gives each its own cycle for free.
    always_ff @(posedge clk) begin
        if (pipe_advance) begin
            s4_base      <= seg_base_rd;
            s4_masked    <= s3_rand & seg_mask_rd;
            s4_timestamp <= s3_timestamp;
        end
    end

    // --- s4: register-to-register add, straight into the skid ---
    // `+` rather than `|` so software is free to place a segment at any base,
    // not only at a naturally aligned one.  If this ever needs to be shorter,
    // requiring aligned bases turns the adder into an OR.
    wire [KEY_W-1:0] composed_key = s4_base + s4_masked;

    // Hot-set offset with modulo KEY_LIMIT wrap. Single subtract suffices
    // when composed_key < KEY_LIMIT and reg_key_offset < KEY_LIMIT (SW
    // guarantees offset % limit). When KEY_LIMIT==all-ones, check disabled
    // and wrap is bypassed (natural 2^KEY_W overflow).
    wire [KEY_W-1:0] key_plus = composed_key + reg_key_offset;
    wire [KEY_W-1:0] key_offset_wrapped = (reg_key_limit == {KEY_W{1'b1}}) ? key_plus :
                                          (key_plus >= reg_key_limit) ? key_plus - reg_key_limit : key_plus;

    always_ff @(posedge clk) begin
        if (!rstn) keys_generated <= '0;
        else if (s4_valid && pipe_advance) keys_generated <= keys_generated + 1;
    end

    // Range check: does the emitted key actually live in the declared key
    // space? Purely diagnostic -- the key is passed through untouched so the
    // distribution is never silently distorted.
    //
    // Deliberately trails the output by one cycle: the comparator and its
    // 64-bit counter are statistics, so nothing observes their alignment, and
    // taking them off the adder's output keeps a compare plus a 64-bit enable
    // out of the same cycle as the carry chain.  This was the exact path that
    // set Fmax at 269 MHz before.
    logic             oor_valid;
    logic [KEY_W-1:0] oor_key;

    always_ff @(posedge clk) begin
        if (!rstn) oor_valid <= 1'b0;
        else       oor_valid <= s4_valid && pipe_advance;
        oor_key <= composed_key;
    end

    always_ff @(posedge clk) begin
        if (!rstn) oor_count <= '0;
        else if (oor_valid && (oor_key >= reg_key_limit))
            oor_count <= oor_count + 1;
    end

    // Open-loop drop counter: a beat presented to the skid that the skid
    // can't accept is lost. Only meaningful while reg_open_loop=1 (in
    // closed-loop, !out_ready_pre stalls the pipeline rather than dropping).
    always_ff @(posedge clk) begin
        if (!rstn) dropped_count <= '0;
        else if (reg_open_loop && s4_valid && !out_ready_pre)
            dropped_count <= dropped_count + 1;
    end

    // =========================================
    // 6. Output -- Skid Buffer
    // =========================================
    localparam OUT_W = 32 + 64;

    wire             out_valid_pre = s4_valid;
    wire [OUT_W-1:0] out_data_pre  = {{(32-KEY_W){1'b0}}, key_offset_wrapped, s4_timestamp};
    logic [OUT_W-1:0] out_data_post;

    skid_buffer #(.WIDTH(OUT_W)) u_out_skid (
        .clk    (clk),
        .rstn   (rstn),
        .s_valid(out_valid_pre),
        .s_ready(out_ready_pre),
        .s_data (out_data_pre),
        .m_valid(valid),
        .m_ready(ready),
        .m_data (out_data_post)
    );

    assign {key, timestamp} = out_data_post;
    assign is_put = IS_PUT;

endmodule

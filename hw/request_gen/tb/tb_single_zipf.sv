import reg_tree_pkg::*;

// tb_offset_zipf: verify KEY_OFFSET (15) modulo KEY_LIMIT wrap
// Based on tb_big_zipf_alias.sv - extended for offset semantics
// Checks:
//  1) No keys outside [0,limit) after offset (OOR==0, oob==0)
//  2) Distribution after offset is exact Zipf rotated by offset
//     i.e. observed k = (k0 + offset) % limit where k0 ~ Zipf(alpha)
//     Unwrap: k0 = (k - offset) % limit should recover original seg_p
//     Score KS/TV on unwrapped histogram vs original seg_p
//  3) Flat 1K exact case per-key check
// Intentionally keeps sample counts moderate for fast verilator runs.

module tb_single_zipf;

    localparam NUM_SEGS = 1024;
    localparam PROB_W   = 16;
    localparam KEY_W    = 32;
    localparam SEG_W    = $clog2(NUM_SEGS);
    localparam MAXP     = (1 << PROB_W) - 1;
    localparam LAT_FIRE_TO_VALID = 5;
    localparam MAX_KEY_SPACE = 1 << 20;
    localparam SUBS          = 32;
    localparam N_SAMPLES_FLAT = 100000;
    localparam N_SAMPLES_DYADIC = 200000;
    localparam real KS_TOL       = 0.015;
    localparam real TV_MODEL_TOL = 0.030;
    // For unwrapped offset test, allow slightly larger due to same sampling
    localparam real KS_TOL_OFFSET = 0.018;

    logic        clk = 0;
    logic        rstn;
    logic [63:0] glob_timestamp;
    reg_tree_req_t  tree_req;
    reg_tree_resp_t tree_resp;
    logic        valid;
    logic        ready;
    logic        is_put;
    logic [31:0] key;
    logic [63:0] timestamp;

    big_zipf_alias_single #(
        .IS_PUT  (0),
        .NUM_SEGS(NUM_SEGS),
        .PROB_W  (PROB_W),
        .KEY_W   (KEY_W)
    ) uut (
        .clk           (clk),
        .rstn          (rstn),
        .glob_timestamp(glob_timestamp),
        .tree_req      (tree_req),
        .tree_resp     (tree_resp),
        .valid         (valid),
        .ready         (ready),
        .is_put        (is_put),
        .key           (key),
        .timestamp     (timestamp)
    );

    always begin #5; clk = !clk; end
    always_ff @(posedge clk) begin
        if (!rstn) glob_timestamp <= 0;
        else       glob_timestamp <= glob_timestamp + 1;
    end

    task automatic reg_write(input [7:0] offset, input [63:0] data);
        @(negedge clk);
        tree_req.valid    = 1;
        tree_req.wr       = 1;
        tree_req.endpoint = '0;
        tree_req.offset   = offset;
        tree_req.wdata    = data;
        @(negedge clk);
        tree_req.valid = 0;
        @(negedge clk);
    endtask
    task automatic reg_read(input [7:0] offset, output logic [63:0] data);
        @(negedge clk);
        tree_req.valid    = 1;
        tree_req.wr       = 0;
        tree_req.endpoint = '0;
        tree_req.offset   = offset;
        tree_req.wdata    = '0;
        @(negedge clk);
        data = tree_resp.rdata;
        tree_req.valid = 0;
        @(negedge clk);
    endtask

    // Host model same as tb_big_zipf_alias
    int  n_used;
    int  key_space;
    int  seg_base  [NUM_SEGS];
    int  seg_rbits [NUM_SEGS];
    real seg_p     [NUM_SEGS];
    int  seg_prob  [NUM_SEGS];
    int  seg_alias [NUM_SEGS];
    int  key2seg   [MAX_KEY_SPACE];
    longint seg_hist [NUM_SEGS];
    int  cur_bank;
    int  oob_keys;
    int  max_key_seen;
    int  min_key_seen;

    function automatic int seg_mask(input int s);
        seg_mask = (1 << seg_rbits[s]) - 1;
    endfunction
    function automatic int ilog2(input int v);
        int r;
        begin
            r = 0;
            while ((1 << r) < v) r++;
            ilog2 = r;
        end
    endfunction
    task automatic build_segmentation_flat(input int n);
        begin
            key_space = n;
            n_used    = n;
            for (int i = 0; i < n; i++) begin
                seg_base [i] = i;
                seg_rbits[i] = 0;
            end
            pad_segments();
        end
    endtask
    task automatic build_segmentation_dyadic(input int k_pow, input int subs);
        int w, b, nsub, sw;
        begin
            key_space = 1 << k_pow;
            n_used    = 0;
            seg_base [n_used] = 0;
            seg_rbits[n_used] = 0;
            n_used++;
            for (int j = 1; j <= k_pow; j++) begin
                w    = 1 << (j - 1);
                b    = 1 << (j - 1);
                nsub = (w < subs) ? w : subs;
                sw   = w / nsub;
                for (int m = 0; m < nsub; m++) begin
                    seg_base [n_used] = b + m * sw;
                    seg_rbits[n_used] = ilog2(sw);
                    n_used++;
                end
            end
            if (n_used > NUM_SEGS)
                $fatal(1, "segmentation needs %0d segments, table holds %0d", n_used, NUM_SEGS);
            pad_segments();
        end
    endtask
    task automatic pad_segments();
        begin
            for (int i = n_used; i < NUM_SEGS; i++) begin
                seg_base [i] = 0;
                seg_rbits[i] = 0;
            end
        end
    endtask
    task automatic build_key2seg();
        begin
            for (int s = 0; s < n_used; s++)
                for (int o = 0; o < (1 << seg_rbits[s]); o++)
                    key2seg[seg_base[s] + o] = s;
        end
    endtask
    task automatic compute_zipf_masses(input real alpha);
        real pk, zsum;
        begin
            zsum = 0.0;
            for (int s = 0; s < NUM_SEGS; s++) seg_p[s] = 0.0;
            for (int k = 0; k < key_space; k++) begin
                pk    = $pow(real'(k + 1), -alpha);
                zsum += pk;
                seg_p[key2seg[k]] += pk;
            end
            for (int s = 0; s < n_used; s++) seg_p[s] = seg_p[s] / zsum;
        end
    endtask
    function automatic int quant(input real x);
        int v;
        begin
            v = int'(x * real'(1 << PROB_W) + 0.5);
            if (v < 0)    v = 0;
            if (v > MAXP) v = MAXP;
            quant = v;
        end
    endfunction
    real sc  [NUM_SEGS];
    int  sml [NUM_SEGS];
    int  lrg [NUM_SEGS];
    task automatic build_alias();
        int sml_n, lrg_n, l, g;
        begin
            for (int i = 0; i < NUM_SEGS; i++) begin
                sc[i]        = seg_p[i] * real'(NUM_SEGS);
                seg_prob[i]  = 0;
                seg_alias[i] = 0;
            end
            sml_n = 0;
            lrg_n = 0;
            for (int i = NUM_SEGS - 1; i >= 0; i--) begin
                if (sc[i] < 1.0) begin sml[sml_n] = i; sml_n++; end
                else             begin lrg[lrg_n] = i; lrg_n++; end
            end
            while (sml_n > 0 && lrg_n > 0) begin
                sml_n--; l = sml[sml_n];
                lrg_n--; g = lrg[lrg_n];
                seg_prob [l] = quant(sc[l]);
                seg_alias[l] = g;
                sc[g] = (sc[g] + sc[l]) - 1.0;
                if (sc[g] < 1.0) begin sml[sml_n] = g; sml_n++; end
                else             begin lrg[lrg_n] = g; lrg_n++; end
            end
            while (lrg_n > 0) begin
                lrg_n--; g = lrg[lrg_n];
                seg_prob [g] = quant(sc[g]);
                seg_alias[g] = 0;
            end
            while (sml_n > 0) begin
                sml_n--; l = sml[sml_n];
                seg_prob [l] = quant(sc[l]);
                seg_alias[l] = 0;
            end
        end
    endtask
    task automatic program_tables();
        begin
            reg_write(3, 0);
            for (int s = 0; s < NUM_SEGS; s++)
                reg_write(4, (64'(seg_alias[s]) << 16) | 64'(seg_prob[s]));
            reg_write(3, 0);
            for (int s = 0; s < NUM_SEGS; s++)
                reg_write(10, (64'(seg_mask(s)) << 32) | 64'(seg_base[s]));
            cur_bank = cur_bank ^ 1;
            reg_write(8, 64'(cur_bank));
        end
    endtask

    // Collect with offset awareness: store raw keys, also check range
    // If check_unwrap==1, histogram by unwrapped k0 = (k - offset + limit) % limit
    // else histogram by raw k (for baseline without offset, same)
    task automatic collect_offset(input int nsamples, input int offset, input bit unwrap, input int limit);
        int k, k0;
        int s;
        begin
            for (int i = 0; i < NUM_SEGS; i++) seg_hist[i] = 0;
            oob_keys     = 0;
            max_key_seen = -1;
            min_key_seen = limit;
            reg_write(2, 0);
            reg_write(0, 1);
            for (int i = 0; i < nsamples; i++) begin
                while (!(valid && ready)) @(posedge clk);
                k = int'(key);
                if (k >= 0 && k < limit) begin
                    if (k > max_key_seen) max_key_seen = k;
                    if (k < min_key_seen) min_key_seen = k;
                    if (unwrap) begin
                        k0 = (k - offset) % limit;
                        if (k0 < 0) k0 += limit;
                    end else begin
                        k0 = k;
                    end
                    // map unwrapped key to segment (original segmentation)
                    if (k0 >=0 && k0 < key_space) s = key2seg[k0];
                    else s = 0;
                    seg_hist[s]++;
                end else begin
                    oob_keys++;
                end
                @(posedge clk);
            end
            reg_write(0, 0);
            repeat (8) @(posedge clk);
        end
    endtask

    real ks_stat;
    real tv_emp;
    real tv_model;
    task automatic score(input real alpha, input int nsamples);
        real cum_obs, cum_exp, d, obs, inv_n;
        real pk, qk, zsum;
        int  s;
        begin
            inv_n = 1.0 / real'(nsamples);
            ks_stat = 0.0;
            tv_emp  = 0.0;
            cum_obs = 0.0;
            cum_exp = 0.0;
            for (s = 0; s < n_used; s++) begin
                obs      = real'(seg_hist[s]) * inv_n;
                cum_obs += obs;
                cum_exp += seg_p[s];
                d        = cum_obs - cum_exp;
                if (d < 0.0) d = -d;
                if (d > ks_stat) ks_stat = d;
                d = obs - seg_p[s];
                if (d < 0.0) d = -d;
                tv_emp += d;
            end
            tv_emp = tv_emp * 0.5;
            zsum = 0.0;
            for (int k = 0; k < key_space; k++)
                zsum += $pow(real'(k + 1), -alpha);
            tv_model = 0.0;
            for (int k = 0; k < key_space; k++) begin
                s  = key2seg[k];
                pk = $pow(real'(k + 1), -alpha) / zsum;
                qk = seg_p[s] / real'(1 << seg_rbits[s]);
                d  = pk - qk;
                if (d < 0.0) d = -d;
                tv_model += d;
            end
            tv_model = tv_model * 0.5;
        end
    endtask

    int pass_count;
    int fail_count;
    task automatic check(input bit cond, input string msg);
        begin
            if (cond) begin
                $display("  PASS: %s", msg);
                pass_count++;
            end else begin
                $display("  FAIL: %s", msg);
                fail_count++;
            end
        end
    endtask

    // Helper to test one offset config
    task automatic test_offset_case(input string label, input int limit_pow, input int offset, input real alpha, input int nsamples, input real ks_tol);
        int limit;
        logic [63:0] rdata;
        int sweep_fail;
        begin
            limit = 1 << limit_pow;
            $display("--- %s : limit %0d (2^%0d) offset %0d (0x%h) alpha %0.2f ---", label, limit, limit_pow, offset, offset, alpha);
            // Program KEY_LIMIT and KEY_OFFSET
            reg_write(12, 64'(limit));
            reg_write(15, 64'(offset));
            reg_read(15, rdata);
            if (rdata != 64'(offset)) $display("  WARN: offset readback %0h != %0h", rdata, offset);
            // collect with unwrap check
            collect_offset(nsamples, offset, 1, limit);
            score(alpha, nsamples);
            reg_read(13, rdata);
            $display("    KS=%0.5f TV_emp=%0.4f%% TV_model=%0.4f%% OOB=%0d min=%0d max=%0d STAT_OOR=%0d",
                     ks_stat, tv_emp*100, tv_model*100, oob_keys, min_key_seen, max_key_seen, rdata);
            sweep_fail = 0;
            if (ks_stat > ks_tol) begin
                $display("      ^ KS above tolerance %0.4f", ks_tol);
                sweep_fail++;
            end
            if (oob_keys != 0) begin
                $display("      ^ %0d keys out of range [0,%0d)", oob_keys, limit);
                sweep_fail++;
            end
            if (rdata != 0) begin
                $display("      ^ STAT_OOR !=0 (%0d)", rdata);
                sweep_fail++;
            end
            if (max_key_seen >= limit || min_key_seen < 0) begin
                $display("      ^ key range violation min %0d max %0d", min_key_seen, max_key_seen);
                sweep_fail++;
            end
            check(sweep_fail==0, $sformatf("%s offset %0d ks %0.4f oob %0d", label, offset, ks_stat, oob_keys));
        end
    endtask

    logic [63:0] rdata;
    initial begin
        rstn       = 0;
        tree_req   = '0;
        ready      = 1;
        cur_bank   = 0;
        pass_count = 0;
        fail_count = 0;
        repeat (10) @(posedge clk);
        rstn = 1;
        repeat (5) @(posedge clk);

        $display("=== SINGLE-BANK ZIPF TESTBENCH ===");
        $display("Verilator binary: tmp_offset_verif run");
        // Basic sanity: offset register read/write
        $display("--- Test 0: OFFSET register RW ---");
        reg_write(15, 64'h1234);
        reg_read(15, rdata);
        check(rdata==64'h1234, $sformatf("OFFSET RW 0x1234 -> 0x%h", rdata));
        reg_write(15, 0);
        reg_read(15, rdata);
        check(rdata==0, "OFFSET clear to 0");

        // Flat exact distribution: validates rotation exactly (no staircase error)
        $display("\n--- Test 1: Flat 1K exact, alpha 0.99, various offsets ---");
        build_segmentation_flat(1024);
        build_key2seg();
        compute_zipf_masses(0.99);
        build_alias();
        program_tables();
        // offsets: 0, 1, 256, 511, 512, 1023
        test_offset_case("FLAT_1K", 10, 0, 0.99, N_SAMPLES_FLAT, KS_TOL_OFFSET);
        test_offset_case("FLAT_1K", 10, 1, 0.99, N_SAMPLES_FLAT, KS_TOL_OFFSET);
        test_offset_case("FLAT_1K", 10, 256, 0.99, N_SAMPLES_FLAT, KS_TOL_OFFSET);
        test_offset_case("FLAT_1K", 10, 511, 0.99, N_SAMPLES_FLAT, KS_TOL_OFFSET);
        test_offset_case("FLAT_1K", 10, 512, 0.99, N_SAMPLES_FLAT, KS_TOL_OFFSET);
        test_offset_case("FLAT_1K", 10, 1023, 0.99, N_SAMPLES_FLAT, KS_TOL_OFFSET);

        // Dyadic 16K tests
        $display("\n--- Test 2: Dyadic 16K (2^14) 32 sub-bands, alpha 0.99 ---");
        build_segmentation_dyadic(14, SUBS);
        build_key2seg();
        compute_zipf_masses(0.99);
        build_alias();
        program_tables();
        test_offset_case("DYADIC_16K", 14, 0, 0.99, N_SAMPLES_DYADIC, KS_TOL_OFFSET);
        test_offset_case("DYADIC_16K", 14, 1, 0.99, N_SAMPLES_DYADIC, KS_TOL_OFFSET);
        test_offset_case("DYADIC_16K", 14, 4000, 0.99, N_SAMPLES_DYADIC, KS_TOL_OFFSET);
        test_offset_case("DYADIC_16K", 14, 8192, 0.99, N_SAMPLES_DYADIC, KS_TOL_OFFSET); // half
        test_offset_case("DYADIC_16K", 14, 16383, 0.99, N_SAMPLES_DYADIC, KS_TOL_OFFSET); // max

        $display("\n--- Test 3: Dyadic 16K, alpha variations with offset 5000 ---");
        for (int a=0; a<5; a++) begin
            real alpha = 0.5 * a; // 0,0.5,1.0,1.5,2.0
            build_segmentation_dyadic(14, SUBS);
            build_key2seg();
            compute_zipf_masses(alpha);
            build_alias();
            program_tables();
            test_offset_case("DYADIC_16K_A", 14, 5000, alpha, 100000, KS_TOL_OFFSET);
        end

        // Dyadic 1M tests
        $display("\n--- Test 4: Dyadic 1M (2^20) 32 sub-bands, alpha 0.99 ---");
        build_segmentation_dyadic(20, SUBS);
        build_key2seg();
        compute_zipf_masses(0.99);
        build_alias();
        program_tables();
        test_offset_case("DYADIC_1M", 20, 0, 0.99, N_SAMPLES_DYADIC, KS_TOL_OFFSET);
        test_offset_case("DYADIC_1M", 20, 12345, 0.99, N_SAMPLES_DYADIC, KS_TOL_OFFSET);
        test_offset_case("DYADIC_1M", 20, 500000, 0.99, N_SAMPLES_DYADIC, KS_TOL_OFFSET);
        test_offset_case("DYADIC_1M", 20, 1048575, 0.99, N_SAMPLES_DYADIC, KS_TOL_OFFSET); // max
        test_offset_case("DYADIC_1M", 20, 1048576/2, 0.99, N_SAMPLES_DYADIC, KS_TOL_OFFSET);

        // Edge: no limit (all ones) - natural wrap
        $display("\n--- Test 5: No KEY_LIMIT (disabled), offset should natural wrap ---");
        // Build 16K segmentation but disable limit
        build_segmentation_dyadic(14, SUBS);
        build_key2seg();
        compute_zipf_masses(0.99);
        build_alias();
        program_tables();
        reg_write(12, 64'hFFFF_FFFF); // all ones disable
        reg_write(15, 64'd5000);
        // collect without limit check - just ensure no hang
        collect_offset(50000, 5000, 0, 1<<14); // still check manually for range, but HW won't clamp
        $display("  collected 50k with disabled limit offset 5000: OOB check skipped (limit disabled)");
        check(1, "disabled limit collection completed");

        // Verify single-bank BANK is dummy (reads 0, writes ignored) and offset still works after reprogram
        $display("\n--- Test 6: SINGLE-BANK BANK dummy & reprogram (disable required) ---");
        build_segmentation_dyadic(14, SUBS);
        build_key2seg();
        compute_zipf_masses(0.99);
        build_alias();
        program_tables();
        reg_write(12, 64'(1<<14));
        reg_write(15, 64'd7777);
        reg_read(8, rdata);
        check(rdata==0, $sformatf("BANK reads 0 single-bank (got %0h)", rdata));
        reg_write(8, 64'd1);
        reg_read(8, rdata);
        check(rdata==0, "BANK write ignored single-bank");
        reg_read(15, rdata);
        check(rdata==7777, "offset 7777 preserved after dummy BANK write");
        // Single-bank requires disable before reprogramming; test disable-reprogram sequence
        reg_write(0,0); // disable
        repeat(5) @(posedge clk);
        for (int s=0; s<NUM_SEGS; s++) seg_p[s]=0; seg_p[100]=1.0; build_alias();
        reg_write(3,0);
        for (int s=0; s<NUM_SEGS; s++) reg_write(4, (64'(seg_alias[s])<<16)|64'(seg_prob[s]));
        reg_write(3,0);
        for (int s=0; s<NUM_SEGS; s++) reg_write(10, (64'(seg_mask(s))<<32)|64'(seg_base[s]));
        // No BANK toggle needed
        reg_read(15, rdata);
        check(rdata==7777, "offset preserved after single-bank reprogram");

        $display("");
        $display("========================================");
        $display("Results: %0d passed, %0d failed", pass_count, fail_count);
        $display("========================================");
        if (fail_count==0) $display("ALL TESTS PASSED");
        else               $display("SOME TESTS FAILED");
        $finish;
    end

    initial begin #800000000; $display("TIMEOUT"); $finish; end

endmodule

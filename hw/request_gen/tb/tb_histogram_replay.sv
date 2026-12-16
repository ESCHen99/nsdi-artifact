module tb_histogram_replay;
    localparam int unsigned LATENCY_W      = 64;
    localparam int unsigned COUNTER_W      = 64;
    localparam int unsigned SHIFT_W        = $clog2(LATENCY_W);
    localparam int unsigned NUM_EXACT_BINS = 64;
    localparam int unsigned NUM_READ_WORDS = NUM_EXACT_BINS + 2;
    localparam int unsigned RD_ADDR_W      = $clog2(NUM_READ_WORDS);

    logic clk;
    logic rstn;
    logic clear;

    logic init_done;

    logic [SHIFT_W-1:0] bin_shift_cfg;
    logic sample_valid;
    logic [LATENCY_W-1:0] sample_latency;

    logic [RD_ADDR_W-1:0] rd_addr;
    logic rd_valid;
    logic rd_data_valid;
    logic [COUNTER_W-1:0] rd_data;

    histogram #(
        .LATENCY_W(LATENCY_W),
        .COUNTER_W(COUNTER_W),
        .SHIFT_W(SHIFT_W),
        .NUM_EXACT_BINS(NUM_EXACT_BINS)
    ) dut (
        .clk,
        .rstn,
        .clear,
        .init_done,
        .bin_shift_cfg,
        .sample_valid,
        .sample_latency,
        .rd_addr,
        .rd_valid,
        .rd_data_valid,
        .rd_data
    );

    initial begin
        clk = 0;
        forever #5 clk = !clk;
    end

    task automatic wait_for_init_done;
        begin
            while (!init_done)
                @(posedge clk);
        end
    endtask

    task automatic push_sample(input logic [LATENCY_W-1:0] latency_value);
        begin
            @(negedge clk);
            sample_latency = latency_value;
            sample_valid   = 1;
            @(posedge clk);
            @(negedge clk);
            sample_valid = 0;
        end
    endtask

    task automatic read_word(input logic [RD_ADDR_W-1:0] addr);
        begin
            @(negedge clk);
            rd_addr  = addr;
            rd_valid = 1;
            @(posedge clk);
            @(negedge clk);
            rd_valid = 0;

            while (!rd_data_valid)
                @(posedge clk);
        end
    endtask

    string trace_file;
    int trace_fd;
    int scan_rc;
    int bin_shift_int;
    logic [LATENCY_W-1:0] trace_latency;

    initial begin
        clear          = 0;
        bin_shift_cfg  = '0;
        sample_valid   = 0;
        sample_latency = '0;
        rd_addr        = '0;
        rd_valid       = 0;
        rstn           = 0;

        if (!$value$plusargs("TRACE_FILE=%s", trace_file)) begin
            $display("FAIL: missing +TRACE_FILE=<path>");
            $fatal;
        end

        if (!$value$plusargs("BIN_SHIFT=%d", bin_shift_int))
            bin_shift_int = 0;

        bin_shift_cfg = bin_shift_int[SHIFT_W-1:0];

        repeat (4) @(posedge clk);
        rstn = 1;

        wait_for_init_done();

        trace_fd = $fopen(trace_file, "r");
        if (trace_fd == 0) begin
            $display("FAIL: could not open trace file %s", trace_file);
            $fatal;
        end

        while (!$feof(trace_fd)) begin
            scan_rc = $fscanf(trace_fd, "%h\n", trace_latency);
            if (scan_rc == 1)
                push_sample(trace_latency);
        end

        $fclose(trace_fd);

        repeat (4) @(posedge clk);

        $display("HIST_SHIFT %0d", dut.bin_shift_active);
        for (int i = 0; i < NUM_EXACT_BINS; i++) begin
            read_word(i[RD_ADDR_W-1:0]);
            $display("HIST_BIN %0d %0d", i, rd_data);
        end

        read_word(NUM_EXACT_BINS);
        $display("HIST_OVERFLOW %0d", rd_data);

        read_word(NUM_EXACT_BINS + 1);
        $display("HIST_TOTAL %0d", rd_data);

        $finish;
    end
endmodule

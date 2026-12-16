module tb_histogram;
    localparam int unsigned LATENCY_W      = 64;
    localparam int unsigned COUNTER_W      = 32;
    localparam int unsigned SHIFT_W        = $clog2(LATENCY_W);
    localparam int unsigned NUM_EXACT_BINS = 8;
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

    task automatic read_word(
        input logic [RD_ADDR_W-1:0] addr,
        input logic [COUNTER_W-1:0] expected
    );
        begin
            @(negedge clk);
            rd_addr  = addr;
            rd_valid = 1;
            @(posedge clk);
            @(negedge clk);
            rd_valid = 0;

            while (!rd_data_valid)
                @(posedge clk);

            if (rd_data !== expected) begin
                $display("FAIL: addr[%0d] got=%0d exp=%0d", addr, rd_data, expected);
                $fatal;
            end
        end
    endtask

    initial begin
        clear          = 0;
        bin_shift_cfg  = 0;
        sample_valid   = 0;
        sample_latency = '0;
        rd_addr        = '0;
        rd_valid       = 0;
        rstn           = 0;

        repeat (4) @(posedge clk);
        rstn = 1;

        wait_for_init_done();

        for (int i = 0; i < NUM_READ_WORDS; i++)
            read_word(i[RD_ADDR_W-1:0], '0);

        // Read-during-write bypass on an exact bin. With the deeper pipeline,
        // issue the read on the commit cycle of the first sample.
        @(negedge clk);
        sample_latency = 2;
        sample_valid   = 1;
        @(posedge clk); // sample #1 captured into S0

        @(negedge clk);
        sample_latency = 2;
        sample_valid   = 1;
        @(posedge clk); // sample #2 captured into S0, sample #1 in S1

        @(negedge clk);
        sample_valid = 0;
        @(posedge clk); // sample #1 RAM read, sample #2 in S1

        @(negedge clk);
        rd_addr  = 2;
        rd_valid = 1;
        @(posedge clk); // sample #1 commit, sample #2 RAM read, bypass read accepted

        @(negedge clk);
        rd_valid = 0;

        while (!rd_data_valid)
            @(posedge clk);

        if (rd_data !== 1) begin
            $display("FAIL: bypass read got=%0d exp=1", rd_data);
            $fatal;
        end

        // Change the config mid-run; it must not affect the active shift
        // until the next ST_INIT -> ST_READY transition.
        @(posedge clk);
        bin_shift_cfg = 3;
        push_sample(2);
        push_sample(3);
        push_sample(7);
        push_sample(8);
        push_sample(31);
        push_sample(64);
        repeat (2) @(posedge clk);

        read_word(0, 0);
        read_word(1, 0);
        read_word(2, 3);
        read_word(3, 1);
        read_word(4, 0);
        read_word(5, 0);
        read_word(6, 0);
        read_word(7, 1);
        read_word(NUM_EXACT_BINS + 0, 3); // overflow_count
        read_word(NUM_EXACT_BINS + 1, 8); // total_seen

        @(negedge clk);
        clear = 1;
        @(posedge clk);
        @(negedge clk);
        clear = 0;

        wait_for_init_done();

        // New run with shift=3: exact bins are 8 cycles wide.
        push_sample(41);  // exact bin 5
        push_sample(100); // overflow
        push_sample(400); // overflow
        repeat (2) @(posedge clk);

        for (int i = 0; i < NUM_READ_WORDS; i++)
            case (i)
                5:                  read_word(i[RD_ADDR_W-1:0], 1);
                NUM_EXACT_BINS + 0: read_word(i[RD_ADDR_W-1:0], 2);
                NUM_EXACT_BINS + 1: read_word(i[RD_ADDR_W-1:0], 3);
                default:            read_word(i[RD_ADDR_W-1:0], '0);
            endcase

        $display("PASS");
        $finish;
    end
endmodule

COMMON   = ../../common
FIFO     = $(COMMON)/fifo
REG_TREE = $(COMMON)/reg_tree
UTILS    = $(COMMON)/utils

VFLAGS = --binary --timing -j 16 \
	-Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDPARAM \
	-Wno-TIMESCALEMOD -Wno-UNUSEDSIGNAL -Wno-CASEINCOMPLETE \
	-Wno-IMPLICITSTATIC -Wno-MULTIDRIVEN

LINT_FLAGS = --lint-only -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDPARAM \
	-Wno-TIMESCALEMOD -Wno-UNUSEDSIGNAL -Wno-CASEINCOMPLETE

.PHONY: run_all run_histogram run_histogram_replay run_single_zipf \
        lint_all lint_new_put lint_get lint_zipf_requests clean

run_all: run_histogram run_single_zipf

lint_all: lint_zipf_requests lint_get lint_new_put

HIST_SRCS = \
	$(UTILS)/histogram.sv \
	tb_histogram.sv

run_histogram: obj_dir/Vtb_histogram
	./obj_dir/Vtb_histogram

obj_dir/Vtb_histogram: $(HIST_SRCS)
	verilator $(VFLAGS) -o Vtb_histogram $(HIST_SRCS)

HIST_REPLAY_SRCS = \
	$(UTILS)/histogram.sv \
	tb_histogram_replay.sv

run_histogram_replay: obj_dir/Vtb_histogram_replay
	./obj_dir/Vtb_histogram_replay

obj_dir/Vtb_histogram_replay: $(HIST_REPLAY_SRCS)
	verilator $(VFLAGS) -o Vtb_histogram_replay $(HIST_REPLAY_SRCS)

SINGLE_ZIPF_SRCS = \
	$(REG_TREE)/reg_tree_pkg.sv \
	$(FIFO)/skid_buffer.sv \
	../big_zipf_alias_single.sv \
	tb_single_zipf.sv

run_single_zipf: obj_dir/Vtb_single_zipf
	./obj_dir/Vtb_single_zipf

obj_dir/Vtb_single_zipf: $(SINGLE_ZIPF_SRCS)
	verilator $(VFLAGS) -o Vtb_single_zipf $(SINGLE_ZIPF_SRCS)

ZIPF_REQ_SRCS = \
	$(REG_TREE)/reg_tree_pkg.sv \
	$(FIFO)/skid_buffer.sv \
	../big_zipf_alias_single.sv \
	../zipf_requests.sv

lint_zipf_requests:
	verilator $(LINT_FLAGS) --top-module zipf_requests $(ZIPF_REQ_SRCS)

GET_SRCS = \
	$(REG_TREE)/reg_tree_pkg.sv \
	$(FIFO)/skid_buffer.sv \
	$(FIFO)/fifo.sv \
	$(UTILS)/histogram.sv \
	../addr_pipeline.sv \
	../get.sv

lint_get:
	verilator $(LINT_FLAGS) --top-module get $(GET_SRCS)

NEW_PUT_SRCS = \
	$(REG_TREE)/reg_tree_pkg.sv \
	$(FIFO)/skid_buffer.sv \
	$(FIFO)/fifo.sv \
	$(UTILS)/histogram.sv \
	../new_put/req_ring.sv \
	../new_put/resp_ring.sv \
	../new_put/put_mux.sv \
	../new_put/new_put.sv

lint_new_put:
	verilator $(LINT_FLAGS) --top-module new_put $(NEW_PUT_SRCS)

clean:
	rm -rf obj_dir

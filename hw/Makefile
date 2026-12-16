LINT_FLAGS = --lint-only -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDPARAM \
	-Wno-TIMESCALEMOD -Wno-UNUSEDSIGNAL -Wno-CASEINCOMPLETE

ACCEL_SRCS = \
	common/axi/axi_bus_interface.sv \
	common/reg_tree/reg_tree_pkg.sv \
	mock/ddr_mc_top_common_pkg.sv \
	common/fifo/fifo.sv \
	common/fifo/skid_buffer.sv \
	common/reg_tree/reg_tree_node.sv \
	common/reg_tree/reg_tree_root.sv \
	common/reg_tree/reg_tree_top.sv \
	common/axi/axi_priority_mux_2_1.sv \
	common/utils/histogram.sv \
	common/utils/timestamp_tree.sv \
	cam/cam_comp_pipelines.sv \
	cam/cam_top.sv \
	cam/cust_log.sv \
	request_gen/big_zipf_alias_single.sv \
	request_gen/zipf_requests.sv \
	request_gen/addr_pipeline.sv \
	request_gen/get.sv \
	request_gen/new_put/req_ring.sv \
	request_gen/new_put/resp_ring.sv \
	request_gen/new_put/put_mux.sv \
	request_gen/new_put/new_put.sv \
	mock/afu_top.sv \
	memcache/accel.sv

.PHONY: test test_common test_request_gen lint lint_accel lint_cam lint_timestamp clean

test: test_common test_request_gen

test_common:
	$(MAKE) -C common/tb run_all

test_request_gen:
	$(MAKE) -C request_gen/tb run_all

lint: lint_accel lint_cam lint_timestamp
	$(MAKE) -C request_gen/tb lint_all

lint_accel:
	verilator $(LINT_FLAGS) -Wno-PINCONNECTEMPTY --top-module accel $(ACCEL_SRCS)

lint_cam:
	verilator $(LINT_FLAGS) --top-module cam_top \
		common/reg_tree/reg_tree_pkg.sv common/fifo/skid_buffer.sv \
		cam/cam_comp_pipelines.sv cam/cam_top.sv
	verilator $(LINT_FLAGS) --top-module cust_log \
		common/reg_tree/reg_tree_pkg.sv common/fifo/fifo.sv common/fifo/skid_buffer.sv \
		cam/cust_log.sv

lint_timestamp:
	verilator $(LINT_FLAGS) --top-module timestamp_tree common/utils/timestamp_tree.sv

clean:
	$(MAKE) -C common/tb clean
	$(MAKE) -C request_gen/tb clean

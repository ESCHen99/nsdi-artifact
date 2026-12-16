COMMON   = ..
AXI      = $(COMMON)/axi
FIFO     = $(COMMON)/fifo
REG_TREE = $(COMMON)/reg_tree

VFLAGS = --binary --timing -j 16 \
	-Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDPARAM \
	-Wno-TIMESCALEMOD -Wno-UNUSEDSIGNAL -Wno-CASEINCOMPLETE \
	-Wno-IMPLICITSTATIC -Wno-MULTIDRIVEN

.PHONY: run_all run_reg_tree run_axi_prio_mux clean

run_all: run_reg_tree run_axi_prio_mux

REG_TREE_SRCS = \
	$(AXI)/axi_bus_interface.sv \
	$(REG_TREE)/reg_tree_pkg.sv \
	$(REG_TREE)/reg_tree_node.sv \
	$(REG_TREE)/reg_tree_root.sv \
	$(REG_TREE)/reg_tree_top.sv \
	$(REG_TREE)/reg_endpoint_loopback.sv \
	tb_reg_tree.sv

run_reg_tree: obj_dir/Vtb_reg_tree
	./obj_dir/Vtb_reg_tree

obj_dir/Vtb_reg_tree: $(REG_TREE_SRCS)
	verilator $(VFLAGS) -o Vtb_reg_tree $(REG_TREE_SRCS)

AXI_PRIO_MUX_SRCS = \
	$(REG_TREE)/reg_tree_pkg.sv \
	$(FIFO)/skid_buffer.sv \
	$(AXI)/axi_priority_mux_2_1.sv \
	tb_axi_priority_mux_2_1.sv

run_axi_prio_mux: obj_dir/Vtb_axi_priority_mux_2_1
	./obj_dir/Vtb_axi_priority_mux_2_1

obj_dir/Vtb_axi_priority_mux_2_1: $(AXI_PRIO_MUX_SRCS)
	verilator $(VFLAGS) -o Vtb_axi_priority_mux_2_1 $(AXI_PRIO_MUX_SRCS)

clean:
	rm -rf obj_dir

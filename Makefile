# Simulation with Icarus Verilog (Linux / WSL / macOS):  sudo apt install iverilog
#   make sim        core only (52 cycles per prediction, checks hidden layer and output)
#   make sim_axil   core behind the AXI4-Lite wrapper, driven like the ARM would
#   make all        both
# The testbenches read the .hex files from the current directory, hence the cd.
IVERILOG ?= iverilog
VVP      ?= vvp

all: sim sim_axil

build:
	mkdir -p build

sim: build
	cd sim/vectors && $(IVERILOG) -g2012 -o ../../build/sim_core ../tb_mlp_serial.v ../../rtl/mlp_serial.v && $(VVP) ../../build/sim_core

sim_axil: build
	cd sim/vectors && $(IVERILOG) -g2012 -o ../../build/sim_axil ../tb_mlp_axil.v ../../rtl/mlp_axil.v ../../rtl/mlp_serial.v && $(VVP) ../../build/sim_axil

clean:
	rm -rf build

.PHONY: all sim sim_axil clean

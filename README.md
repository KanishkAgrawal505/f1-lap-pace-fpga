# F1 lap-pace prediction on an FPGA (PYNQ-ZU)

A small int8 neural network that predicts how an F1 car's lap pace is about to change, implemented as a
hand-written Verilog accelerator, wrapped in AXI4-Lite, and built for the Zynq UltraScale+ ZU5EG on the
TUL PYNQ-ZU board. Telemetry comes from the public OpenF1 API.

```
OpenF1 laps + stints ──► Python: features, training, int8 quantization, golden model
                                    │   (weights, test vectors as .hex)
                                    ▼
  ARM (PYNQ, Python) ──AXI4-Lite──► mlp_axil ──► mlp_serial (6 → 4 → 1, one shared MAC)
```

## What it predicts

For a lap `t` in a stint, the target is

```
delta = mean(lap time of laps t+1 … t+5) − mean(lap time of laps t-2 … t)
```

i.e. "will the car be slower or faster over the next five laps than it has been over the last three".
Predicting a single next lap did not beat a trivial baseline: lap-to-lap noise (traffic, small mistakes,
yellow flags) is several times larger than tyre wear. Averaging over five laps makes the signal usable.

**Inputs (in this order):** `TyreLife`, `race_progress`, `past_slope`, `SOFT`, `MEDIUM`, `HARD`
(standardized, then quantized to int8).

## Model results (honest numbers)

Data: first ten 2024 race sessions from OpenF1, pit laps / lap 1 / slow laps removed, 5,629 training examples.
5-fold cross-validation with whole races held out:

| Predictor | MAE (s) | RMSE (s) |
|---|---|---|
| No change (baseline) | 0.411 | 0.587 |
| Linear | 0.401 | 0.571 |
| **MLP 6-4-1 (used)** | **0.382** | **0.541** |
| MLP 6-8-1 | 0.389 | 0.550 |
| MLP 6-8-8-1 | 0.396 | 0.557 |

The improvement over the baseline is about 7 %. It is real but modest, and it is a small model on ten races;
treat the model as a realistic workload for the accelerator, not as a strong race-strategy predictor.
Larger networks overfit.

**Quantization.** int8 weights and activations, int32 accumulators, one integer multiply-and-shift between the layers.
On the training data the float and int8 models give the same MAE (0.3659 s vs 0.3658 s); the largest
single-prediction difference is 0.0235 s. Inputs are clipped to ±4 standard deviations in both models
(this removed a 0.97 s outlier mismatch that was caused by float inputs beyond the int8 range).

## Hardware

`rtl/mlp_serial.v`: 6→4→1 MLP with ReLU, one multiply-accumulate unit reused for all 28 MACs.
Pipelined as: operand fetch → multiply → accumulate, and the rescale as bias+ReLU → multiply → round/shift/clip.
**52 clock cycles per prediction** (0.52 µs at 100 MHz). Bit-exact with the Python integer golden model.

`rtl/mlp_axil.v`: AXI4-Lite slave around the core.

| Offset | Register | Access | Description |
|---|---|---|---|
| 0x00 | CTRL | W | bit 0 = 1 starts a prediction (ignored while busy) |
| 0x04 | STATUS | R | bit 0 = done (sticky until next start), bit 1 = busy |
| 0x08 | X_LO | R/W | `{x3, x2, x1, x0}`, x0 in bits [7:0] |
| 0x0C | X_HI | R/W | `{16'b0, x5, x4}` |
| 0x10 | Y | R | signed int32 result; divide by `output_to_seconds_divisor` (from `config.json`) for seconds |

Usage: write X_LO and X_HI, write CTRL = 1, poll STATUS bit 0, read Y.

### Implementation results

Final design: Zynq UltraScale+ PS (TUL PYNQ-ZU board preset) + AXI SmartConnect + `mlp_axil`, `pl_clk0` = 100 MHz,
AXI slave at `0xA000_0000`. Vivado 2026.1, part `xczu5eg-sfvc784-1-e`.

| | Core only (synthesis) | Whole block design (post-route) |
|---|---|---|
| CLB LUTs | 260 | 842 |
| Registers | 202 | 958 |
| DSPs | 1 | 1 |
| Setup slack at 10 ns | +7.755 ns (pre-route estimate) | **+6.778 ns**, 0 failing endpoints |
| Hold slack | −0.077 ns (pre-route estimate) | **+0.028 ns**, 0 failing endpoints |

Most of the 842 LUTs are the processor interconnect, not the accelerator.

### Design history

The first iterations were timed on a Zynq-7020 target (synthesis estimates at a 10 ns clock) before the board
turned out to be a ZU5EG. They are kept because each step was driven by reading the failing path:

| Version | Change | WNS (10 ns) | Cycles | LUTs | FFs | DSPs |
|---|---|---|---|---|---|---|
| v1 `history/mlp_serial_v1.v` | everything in one cycle | −4.782 ns | 34 | 546 | 153 | 0 |
| v2 `history/mlp_serial_v2.v` | rescale split over 3 cycles, narrower multiplier | −1.513 ns | 42 | 264 | 168 | 1 |
| v3 `mlp_serial.v` | MAC pipelined (fetch / multiply / accumulate) | +4.204 ns | 52 | 259 | 202 | 1 |

## Verification

- `make sim`: 200 test vectors through the core; compares the hidden layer and the output with the golden model. 0 mismatches.
- `make sim_axil`: the same 200 vectors through the AXI4-Lite wrapper, driven like the ARM would. 0 errors.
- Both were also run in Vivado's simulator. The testbenches fail when the RTL is deliberately broken (wrong rescale constant, missing rounding, missing bias, wrong register mapping).
- The committed vectors use the real quantized weights with **synthetic** int8 inputs (corner cases, one-hot tyre inputs, realistic spread); see `sim/gen_vectors.py`. They are not real race laps.

## Status

- Done: model and quantization, RTL, AXI wrapper, simulation, bitstream with timing met.
- On-board results (`pynq_selftest.py`, latency from Python) and an ARM-software comparison: **not yet added**.
- Not done: parallel version (4 neurons at once), more seasons of data.

## Repository layout

```
rtl/            mlp_serial.v (core), mlp_axil.v (AXI4-Lite wrapper), history/ (v1, v2)
sim/            testbenches, gen_vectors.py, vectors/*.hex (weights, inputs, expected outputs)
sw/pynq/        pynq_selftest.py (all vectors on the board), pynq_run.py (single predictions + timing)
Makefile        make sim | make sim_axil
```

`config.json` (scaler mean/std and scale factors, written by the export step of the notebook) is needed by
`pynq_run.py`.

## Reproduce

**Simulation** (Icarus Verilog on Linux / WSL / macOS): `make all`.
In Vivado: add `rtl/*.v` as design sources, a testbench from `sim/` as simulation source, the four weight files
as design sources and all seven `.hex` files as simulation sources, then `run all`.

**Hardware** (Vivado 2026.1):
1. Install the TUL PYNQ-ZU board files from
   [XilinxBoardStore / boards / TUL / pynqzu](https://github.com/Xilinx/XilinxBoardStore/tree/master/boards/TUL/pynqzu)
   (copy to `<Vivado>/data/boards/board_files/`).
2. New project for the PYNQ-ZU board, add `rtl/mlp_serial.v`, `rtl/mlp_axil.v` and the four weight `.hex` files as design sources.
3. Block design: Zynq UltraScale+ MPSoC with block automation (board preset), keep only `M_AXI_HPM0_FPD`,
   add `mlp_axil` as an RTL module, run connection automation (SmartConnect, processor system reset), assign the address, validate.
4. Create HDL wrapper, generate bitstream. Take `<wrapper>.bit` and `<design>.hwh`, rename both to `mlp.bit` / `mlp.hwh`.

**On the board** (PYNQ image for the PYNQ-ZU): upload `mlp.bit`, `mlp.hwh`, `config.json`,
`sim/vectors/x_test.hex`, `sim/vectors/y_expected.hex` and the two scripts from `sw/pynq/`, then
`sudo python3 pynq_selftest.py` (expects `200 vectors, 0 mismatches`) and `sudo python3 pynq_run.py`.
The scripts have been checked against a software mock of the register interface; they have not been run on hardware yet.

## Data

Lap and stint data from the [OpenF1](https://openf1.org) API (2024 season, first ten race sessions).
Check the API's terms before redistributing raw data; this repository contains none.

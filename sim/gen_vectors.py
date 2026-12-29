#!/usr/bin/env python3
"""Generate hex files for the testbenches (weights + test vectors + expected outputs).

The expected outputs come from the Python integer golden model, which is the same
arithmetic the hardware must reproduce bit for bit.

  python3 gen_vectors.py              # the committed set: real quantized weights, seed 1
  python3 gen_vectors.py 7 random     # random weights, seed 7 (extra coverage)

Weights in 'real' mode are the int8 weights exported from the trained model.
The 200 test INPUTS are synthetic (extreme corners, one-hot tyre inputs and a
realistic spread), not real race laps.
"""
import sys
import numpy as np

seed = int(sys.argv[1]) if len(sys.argv) > 1 else 1
mode = sys.argv[2] if len(sys.argv) > 2 else "real"
out = sys.argv[3] if len(sys.argv) > 3 else "vectors"

M, SH = 6998, 20          # rescale constants (config.json: M_int, SHIFT)
NV = 200
rng = np.random.default_rng(seed)

if mode == "real":
    W1 = np.array([[12, 2, 27, 1, 1, -1],
                   [5, -6, -118, 9, 71, 72],
                   [17, 15, 127, -25, 19, 15],
                   [-22, 24, 36, -26, 49, 41]])
    W2 = np.array([-23, -115, -127, 64])
    b1 = np.array([-2537, 3189, -1438, 3134])
    b2 = 1666
else:
    W1 = np.clip(rng.normal(0, 45, (4, 6)).round(), -128, 127).astype(int)
    W2 = np.clip(rng.normal(0, 60, 4).round(), -128, 127).astype(int)
    b1 = rng.integers(-6000, 6000, 4)
    b2 = int(rng.integers(-5000, 5000))

x = rng.integers(-127, 128, (NV, 6))
x[:10] = rng.choice([-127, 127], (10, 6))                              # extreme corners
x[10:20, 3:] = 0
x[10:20, 3] = 127                                                      # tyre-like inputs
x[20:60, :] = np.clip(rng.normal(0, 40, (40, 6)).round(), -127, 127)   # realistic spread

acc1 = np.maximum(x @ W1.T + b1, 0)
h = np.clip((acc1 * M + (1 << (SH - 1))) >> SH, 0, 127)
acc2 = h @ W2 + b2

def hx(v, bits):
    return format(int(v) & ((1 << bits) - 1), f"0{bits // 4}x")

def write(name, vals, bits):
    with open(f"{out}/{name}", "w") as f:
        f.write("".join(hx(v, bits) + "\n" for v in vals))

write("w1.hex", W1.flatten(), 8)           # neuron-major: neuron 0's 6 weights first
write("w2.hex", W2, 8)
write("b1.hex", b1, 32)
write("b2.hex", [b2], 32)
write("x_test.hex", x.flatten(), 8)        # 6 lines per vector
write("h_expected.hex", h.flatten(), 8)    # 4 lines per vector
write("y_expected.hex", acc2, 32)          # 1 line per vector
print(f"wrote {NV} vectors to {out}/ (mode={mode}, seed={seed}); "
      f"max |acc1| = {int(acc1.max())}")

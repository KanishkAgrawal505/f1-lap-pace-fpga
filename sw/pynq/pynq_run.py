# Run on the PYNQ-ZU (in a Jupyter notebook or as a script).
# Put mlp.bit, mlp.hwh and config.json in the same folder first.
import json, time
import numpy as np
from pynq import Overlay, MMIO

ol = Overlay("mlp.bit")
print(list(ol.ip_dict.keys()))                      # find the name of your IP here
name = next(k for k in ol.ip_dict if "mlp" in k.lower())
mmio = MMIO(ol.ip_dict[name]["phys_addr"], 0x1000)  # normally 0xA0000000

cfg = json.load(open("config.json"))
mean  = np.array(cfg["scaler_mean"])
scale = np.array(cfg["scaler_scale"])
s_x   = cfg["s_x"]
div   = cfg["output_to_seconds_divisor"]

CTRL, STATUS, X_LO, X_HI, Y = 0x00, 0x04, 0x08, 0x0C, 0x10

def predict(features):
    """features in config['features'] order:
       TyreLife, race_progress, past_slope, SOFT, MEDIUM, HARD
       returns the predicted change in lap time (seconds): future 5-lap mean minus past 3-lap mean"""
    xs = (np.asarray(features, dtype=float) - mean) / scale
    xq = np.clip(np.round(xs * s_x), -127, 127).astype(np.int8).view(np.uint8)
    lo = int(xq[0]) | int(xq[1]) << 8 | int(xq[2]) << 16 | int(xq[3]) << 24
    hi = int(xq[4]) | int(xq[5]) << 8
    mmio.write(X_LO, lo)
    mmio.write(X_HI, hi)
    mmio.write(CTRL, 1)
    while not (mmio.read(STATUS) & 1):
        pass
    y = mmio.read(Y)
    if y & 0x80000000:
        y -= 1 << 32
    return y / div

# example: 10-lap-old MEDIUM tyres, 40% through the race, slightly slowing laps
print(predict([10, 0.4, 0.05, 0, 1, 0]), "s")

# timing of the whole call from Python (includes AXI and Python overhead)
t0 = time.perf_counter()
for _ in range(1000):
    predict([10, 0.4, 0.05, 0, 1, 0])
print((time.perf_counter() - t0) / 1000 * 1e6, "us per prediction")

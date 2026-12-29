# Run on the PYNQ-ZU. Sends every test vector from x_test.hex to the FPGA and
# compares each result with y_expected.hex (the Python golden model's output).
# Upload mlp.bit, mlp.hwh, x_test.hex and y_expected.hex to the same folder first.
import time
from pynq import Overlay, MMIO

ol = Overlay("mlp.bit")
print("IPs in the overlay:", list(ol.ip_dict.keys()))
name = next(k for k in ol.ip_dict if "mlp" in k.lower())
base = ol.ip_dict[name]["phys_addr"]
print("Using", name, "at", hex(base))
mmio = MMIO(base, 0x1000)

CTRL, STATUS, X_LO, X_HI, Y = 0x00, 0x04, 0x08, 0x0C, 0x10

def read_hex(fn):
    return [int(w, 16) for w in open(fn).read().split()]

def s32(v):
    return v - (1 << 32) if v & 0x80000000 else v

x = read_hex("x_test.hex")
y_exp = [s32(v) for v in read_hex("y_expected.hex")]
n = len(y_exp)

errors = 0
t0 = time.perf_counter()
for v in range(n):
    b = x[6 * v: 6 * v + 6]                      # six int8 values as bytes 0..255
    mmio.write(X_LO, b[0] | b[1] << 8 | b[2] << 16 | b[3] << 24)
    mmio.write(X_HI, b[4] | b[5] << 8)
    mmio.write(CTRL, 1)
    polls = 0
    while not (mmio.read(STATUS) & 1):
        polls += 1
        if polls > 100000:
            raise TimeoutError("done flag never set on vector %d" % v)
    y = s32(mmio.read(Y))
    if y != y_exp[v]:
        errors += 1
        if errors <= 5:
            print("MISMATCH vector", v, "got", y, "expected", y_exp[v])
dt = time.perf_counter() - t0

print("%d vectors, %d mismatches, %.1f us per vector (incl. Python/AXI overhead)"
      % (n, errors, dt / n * 1e6))
print("PASS" if errors == 0 else "FAIL")

# ChronoWire — Physical Implementation & Sign-Off Report

Detailed analysis of the final **LibreLane** harden run for **`tt_um_harshithparitala_chronowire`** on **IHP SG13CMOS5L (`8×4` tiles, `50 MHz` / `20 ns` clock period)**.

All values below are taken directly from `runs/wokwi/final/metrics.json` and the Tiny Tapeout precheck summary.

---

## 1. Executive Summary

- **Clean RTL & Synthesis:** `0` lint errors, `0` lint warnings, `0` inferred latches, `0` unmapped instances, `0` synthesis check errors.
- **Timing Closure:** Passes **`50 MHz` (`20 ns`)** across all three PVT corners with **`0` setup violations**, **`0` hold violations**, and **`0.00 ns` TNS/WNS**. Worst-case slow silicon (`1.08 V, 125 °C`) closes at **`59.59 MHz`**.
- **Physical Sign-Off:** **`0` Magic DRC errors**, **`0` detailed-route DRC errors**, **`0` LVS errors**, **`0` antenna violations**, and **10 / 10 Tiny Tapeout precheck checks passed**.
- **Power Integrity:** **`28.46 mW`** estimated total power at `1.20 V, 25 °C` with **`0.277 mV`** worst-case `VPWR` IR drop (`0.023%` of rail).

---

## 2. Area, Density & Cell Breakdown

| Metric | Value | Notes |
|---|---:|---|
| Die bounding box | `1724.16 × 710.64 µm` | `8×4` Tiny Tapeout tile macro |
| Die area | `1,225,260 µm²` (`1.225 mm²`) | Full macro footprint |
| Core area | `1,208,170 µm²` | `186` standard-cell rows, `665,880` core sites |
| Standard-cell area | `804,806 µm²` | Active logic + CTS + timing repair |
| Fill-cell area | `403,367 µm²` | `55,168` fill/decap cells |
| Total instances | `99,842` | `44,674` stdcells + `55,168` fill cells |
| Standard-cell utilization | `66.61%` | Post-CTS/hold-repair (`57.479%` in TT pre-buffer report) |
| Total nets / IOs | `44,500` / `45` | `0` macros, `0` padcells |

### Cell Area by Function
| Cell Class | Count | Area (µm²) | Share of Stdcell Area |
|---|---:|---:|---:|
| Sequential (`dfrbpq` flip-flops) | `6,398` | `313,430` | `38.9%` |
| Multi-input combinational | `19,256` | `259,610` | `32.3%` |
| Timing-repair buffers (`6,679` hold, `0` setup) | `8,398` | `121,670` | `15.1%` |
| General buffers | `9,343` | `81,310.5` | `10.1%` |
| Clock tree (`1,045` buffers, `1` inverter) | `1,046` | `27,464.6` | `3.4%` |
| Inverters | `135` | `787.45` | `0.1%` |
| Antenna diodes / protection cells | `98` | `533.43` | `0.07%` |

**Takeaway:** Flip-flops dominate silicon area because both `128×16` instruction banks (`4,096` bits), the `64×24` RLE capture buffer (`1,536` bits), dual lane FIFOs, the 2-stage trigger engine, and the 32-bit timestamp counter are implemented purely in standard-cell registers—leaving zero macro dependencies and clean multi-corner portability.

---

## 3. Placement & Routing Convergence

| Metric | Value | Notes |
|---|---:|---|
| Global-placement congestion | `0.924` | `1.30%` routability area inflation |
| Detailed-placement displacement | `1.44 µm` max | Legalized in `0.314 s` (`6` negotiation iterations) |
| Global-route wire length | `2,759,212 µm` | `277` global vias |
| Final detailed-route wire length | **`2,129,123 µm`** | Max single net: `1,930.20 µm` |
| Final vias | `251,530` | Single-cut |
| Routed nets | `44,498` + `2` special (`VPWR`/`VGND`) | `0` routing violations |

**Detailed-Route DRC Convergence:**
| Iteration | 0 | 1 | 2 | 3 | 4 (Final) |
|---|---:|---:|---:|---:|---:|
| DRC Errors | `0` | `134` | `119` | `1` | **`0`** |

---

## 4. Multi-Corner Static Timing Analysis (`50 MHz` Target)

| Corner | Fmax | Setup WS | Setup R2R WS | Hold WS | Setup Skew | Hold Skew | Setup / Hold Vio |
|---|---:|---:|---:|---:|---:|---:|---:|
| **Fast (`1.32 V, −40 °C`)** | `142.80 MHz` | `+12.95 ns` | `+13.40 ns` | `+0.105 ns` | `+0.370 ns` | `−0.439 ns` | `0 / 0` |
| **Typical (`1.20 V, 25 °C`)** | `95.03 MHz` | `+9.48 ns` | `+9.48 ns` | `+0.299 ns` | `+0.385 ns` | `−0.491 ns` | `0 / 0` |
| **Slow (`1.08 V, 125 °C`)** | **`59.59 MHz`** | **`+3.22 ns`** | **`+3.22 ns`** | **`+0.617 ns`** | `+0.423 ns` | `−0.589 ns` | **`0 / 0`** |

- **WNS / TNS (all corners):** `0.00 ns` setup, `0.00 ns` hold.
- **Unannotated nets (filtered):** `0` across all corners.
- **Note on design margin:** Typical silicon runs at nearly **2×** the target clock (`95.03 MHz`), and worst-case slow/hot silicon still maintains **`+3.22 ns` (+16.1%)** setup margin.

---

## 5. Power & IR-Drop Integrity (`1.20 V, 25 °C`)

| Metric | Value | Share / Detail |
|---|---:|---|
| Internal power | `23.10 mW` | `81.2%` of total |
| Switching power | `5.33 mW` | `18.7%` of total |
| Leakage power | `31.63 µW` | `0.11%` of total |
| **Total power** | **`28.46 mW`** | Nominal @ `50 MHz` |
| `VPWR` voltage (avg / worst) | `1.19991 V` / `1.19972 V` | Worst drop: **`0.277 mV`** |
| `VGND` bounce (avg / worst) | `0.087 mV` / `0.243 mV` | Clean ground grid |
| Power-grid violations | `0` | Both `VPWR` and `VGND` |

---

## 6. Electrical Rules & Sign-Off Checks

| Check | Result | Notes |
|---|---:|---|
| Lint errors / warnings | `0 / 0` | Verilator clean |
| Inferred latches / unmapped cells | `0 / 0` | Fully synchronous RTL |
| Floating nets / pins | `0 / 0` | `1` non-critical disconnected pin (`0` critical) |
| Magic DRC / illegal overlaps | **`0 / 0`** | Tapeout-clean |
| Detailed-route DRC | **`0`** | Converged at iteration 4 |
| LVS errors (dev / net / prop / pin) | **`0`** | Exact schematic-to-layout match |
| Antenna violations (nets / pins) | **`0 / 0`** | `24` antenna diodes inserted |
| Max slew violations (fast / typ / slow) | `0 / 0 / 25` | Minor slow-corner slew warnings; timing still passes (`+3.22 ns`) |
| Max fanout violations (all corners) | `12` | High-fanout broadcast/reset nets; zero timing failure |
| Max cap violations (fast / typ / slow) | `4 / 3 / 3` | Non-blocking; zero setup/hold violations |
| Tiny Tapeout Precheck | **10 / 10 passed** | DRC, pin, boundary, layer, cell-name, analog, syntax |

---

## 7. Comparison vs. Baseline v1

| Metric | Baseline v1 (`64×16` IMEM, `16`-entry RLE) | Final v2 (`128×16` IMEM, `64×24` RLE, Trigger + TS) |
|---|---:|---:|
| TT routing utilization | `24.920%` | **`57.479%`** |
| Routed wire length | `731,739 µm` | **`2,129,123 µm`** |
| Flip-flops (`dfrbpq`) | `2,893` | **`6,398`** |
| Fill / decap cells | `76,196` | **`55,168`** |
| Timing / DRC / LVS | Baseline | **`59.59 MHz` slow Fmax, `0` DRC, `0` LVS** |

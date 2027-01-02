# `src/rle_capture.v` — 64-Entry × 24-Bit RLE Edge-Capture Ring Buffer

`rle_capture` is ChronoWire's built-in, protocol-agnostic logic analyzer. It continuously samples the 8-bit protocol bus (`uio_in`, or `uio_out` in loopback mode) at `50 MHz` (`20 ns` per sample) and compresses identical consecutive cycles into `{pins[7:0], run[15:0]}` entries inside a 64-deep ring buffer.

---

## Block Diagram

```mermaid
flowchart LR
    subgraph IN["Capture Inputs"]
        SI["sample_in[7:0]\n(uio_in / uio_out)"]
        EN["en, freeze, clr"]
        POP["rd_pop\n(SPI read @ 0x52)"]
    end

    subgraph RLE["rle_capture (64 × 24-bit)"]
        GATE["cap_active =\nen & ~freeze"]
        TRACK["Run-Length Tracker\ncur_sample[7:0]\ncur_run[15:0]\nhave_cur"]
        CMP["Change / Rollover Detector\n(sample_in != cur_sample)\n| (cur_run == 16'hFFFF)"]
        MEM["64 × 24-bit Ring Buffer\nmem\n{pins[7:0], run[15:0]}"]
        PTR["Pointer & Count Logic\nwr_ptr[5:0], rd_ptr[5:0]\nused[6:0], overflow"]
    end

    subgraph OUT["Host Readout & Status"]
        RD["rd_data[23:0]\n(0x50=pins, 0x51=hi, 0x52=lo)"]
        ST["empty, full, overflow,\ncount[6:0]"]
    end

    EN --> GATE
    GATE --> TRACK
    SI --> TRACK
    SI --> CMP
    TRACK --> CMP
    CMP -->|"do_push\n{cur_sample, cur_run}"| MEM
    CMP -->|"do_push"| PTR
    POP -->|"do_pop"| PTR
    PTR --> MEM
    MEM --> RD
    PTR --> ST
```

---

## Port Reference

| Port | Dir | Width | Description |
|---|---|---:|---|
| `clk` | in | `1` | `50 MHz` system clock (`20 ns` sample period) |
| `rst_n` | in | `1` | Active-low synchronous reset |
| `en` | in | `1` | Capture enable (`CTRL[4] \| cap_trig` from `project.v`) |
| `freeze` | in | `1` | Freezes capture when `trigger_engine` post-trigger holdoff expires |
| `clr` | in | `1` | Synchronous clear pulse (`CTRL[5]`): resets pointers, run state, and `overflow` |
| `sample_in` | in | `8` | Live 8-bit bus tap (`mode_loopback ? uio_out : uio_in`) |
| `rd_pop` | in | `1` | Single-cycle pop strobe (asserted on host read of `0x52 RLE_RUN_LO`) |
| `rd_data` | out | `24` | Head entry `{pins[7:0], run[15:0]}` (returns `0` when `empty`) |
| `empty` | out | `1` | High when `used == 0` |
| `full` | out | `1` | High when `used == 64` |
| `overflow` | out | `1` | Sticky flag set if a push occurs while `full` with no simultaneous pop |
| `count` | out | `7` | Current buffered entry count (`0..64`) |

---

## How It Works

1. **Active Run Tracking (`cap_active = en & ~freeze`):**
   - On the first active cycle (`!have_cur`), it latches `sample_in` into `cur_sample` and starts `cur_run` at `1`.
   - Each subsequent cycle with the same pin state increments `cur_run` (16-bit counter, up to `65,535` cycles ≈ `1.31 ms` per entry at `50 MHz`).
2. **Compression & Rollover Push (`do_push`):**
   - Whenever `sample_in != cur_sample` **or** `cur_run == 16'hFFFF`, the completed `{cur_sample, cur_run}` word is written to `mem[wr_ptr]`, `wr_ptr` wraps modulo 64, and `cur_sample`/`cur_run` restart for the new state.
   - If the buffer is full without a concurrent `do_pop`, the write is dropped and sticky `overflow` is asserted.
3. **Simultaneous Push & Pop Handling:**
   - The `case ({(do_push && (!full || do_pop)), do_pop})` counter update handles simultaneous read+write cleanly (`used` stays unchanged, `wr_ptr` and `rd_ptr` both advance).
4. **Non-Destructive Multi-Byte Readout (via `project.v`):**
   - Host reads `0x50` (`pins[7:0]`) and `0x51` (`run[15:8]`) without popping; reading `0x52` (`run[7:0]`) asserts `rd_pop` to advance to the next entry.

---

## Storage & Synthesis Footprint

- **Ring buffer memory:** `64 × 24 = 1,536` bits implemented as standard-cell flip-flops (no macro dependencies).
- **Working registers:** `cur_sample` (8b), `cur_run` (16b), `wr_ptr` (6b), `rd_ptr` (6b), `used` (7b), `have_cur` (1b), `overflow` (1b) = `45` bits.
- **Total sequential state:** `1,581` flip-flops — clean, fully synchronous, zero blocking assignments in `always @(posedge clk)`.

---

## Project Objectives Cross-Check

| Objective | Status | Notes |
|---|---|---|
| Protocol-agnostic debug primitive | **Pass** | Captures raw pin transitions with zero protocol assumptions. |
| Handles both fast & slow buses | **Pass** | `20 ns` edge resolution + 16-bit run length (`1.31 ms`/entry @ `50 MHz`). |
| Trigger/holdoff integration | **Pass** | `freeze` stops recording cleanly around post-trigger windows (verified in Surfer waveform: `cap_active` drops after `used = 06`). |
| Clean lint & synthesis (Verilator 5.054 / Yosys 0.72) | **Pass** | Explicit bit widths, combinational control wires, `0` latches/warnings. |

### Minor Notes 
- **In-flight final run on `freeze`:** When `freeze` goes high, capture stops immediately without auto-flushing the currently accumulating `cur_sample`/`cur_run` word into `mem`. All completed transitions prior to `freeze` are preserved intact.
- **Zero-latency `clr`:** `clr` shares the synchronous reset branch with `!rst_n`, resetting pointers and `overflow` cleanly in 1 clock cycle.

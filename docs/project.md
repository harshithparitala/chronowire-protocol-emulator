# `src/project.v` — Top-Level SoC Interconnect (`tt_um_harshithparitala_chronowire`)

`src/project.v` is the Tiny Tapeout top-level wrapper for **ChronoWire**. It integrates all four submodules (`spi_slave`, `lane_core` ×2, `trigger_engine`, and `rle_capture`) alongside dual `128×16` instruction banks, a fixed-slot alternating fetch arbiter, internal loopback routing, glitch-injection XOR logic, a 32-bit `EVENT_IRQ` timestamp counter, and a `24`-bit heartbeat divider.

---

## Top-Level Block Diagram

```mermaid
flowchart LR
    subgraph PINS["Tiny Tapeout Pinout"]
        UI["ui_in[7:0]\nSCK, MOSI, CS_N,\ntrig0/1, cap_trig,\nsys_start, loopback"]
        UO["uo_out[7:0]\nMISO, active0/1,\nev0/1, ~rle_empty,\nerr_any, heartbeat"]
        UIO["uio[7:0]\nL1[7:4] | L0[3:0]"]
    end

    subgraph TOP["tt_um_harshithparitala_chronowire"]
        SPI["spi_slave\n(u_spi)"]
        CSR["CSR Regs & Read Mux\n(0x00–0x61)"]
        ARB["Fixed-Slot Arbiter\n(slot_sel)"]
        IM0["l0_imem\n(128 × 16)"]
        IM1["l1_imem\n(128 × 16)"]
        L0["lane_core (u_lane0)"]
        L1["lane_core (u_lane1)"]
        TR["trigger_engine\n(u_trig)"]
        RLE["rle_capture\n(u_rle, 64 × 24)"]
        TS["ts_cnt[31:0] → ev_ts\n(0x20–0x23)"]
        HB["hb_cnt[23:0]\n(Heartbeat)"]
        XOR["XOR Glitch Inject\n(l0_pin_out ^ glitch_mask)"]
    end

    UI --> SPI
    SPI -->|"bus_wr/rd, addr, wdata"| CSR
    CSR -->|"bus_rdata"| SPI
    SPI --> UO

    CSR -->|"0x40 auto-inc"| IM0
    CSR -->|"0x42 auto-inc"| IM1
    ARB -->|"l0_grant"| L0
    ARB -->|"l1_grant"| L1
    IM0 --> L0
    IM1 --> L1

    L0 <-->|"cross_trig"| L1
    L0 --> XOR
    XOR -->|"Loopback / Ext"| UIO
    L1 <-->|"Loopback / Ext"| UIO

    UIO -->|"bus_sample"| TR
    UIO -->|"bus_sample"| RLE
    TR -->|"trig_start_l0/l1"| L0
    TR -->|"trig_start_l0/l1"| L1
    TR -->|"glitch_out_mask"| XOR
    TR -->|"cap_freeze"| RLE

    L0 -->|"event_valid"| TS
    L1 -->|"event_valid"| TS
    RLE --> CSR
    TS --> CSR
    HB --> UO
```

---

## Port Reference (Tiny Tapeout Standard)

| Port | Dir | Width | Pin Mapping |
|---|---|---:|---|
| `ui_in` | in | `8` | `[0]`=`spi_sck`, `[1]`=`spi_mosi`, `[2]`=`spi_cs_n`, `[3]`=`lane0_trig`, `[4]`=`lane1_trig`, `[5]`=`cap_trig`, `[6]`=`sys_start`, `[7]`=`mode_loopback` |
| `uo_out` | out | `8` | `[0]`=`spi_miso`, `[1]`=`l0_active`, `[2]`=`l1_active`, `[3]`=`l0_ev_v`, `[4]`=`l1_ev_v`, `[5]`=`~rle_empty`, `[6]`=`l0_err\|l1_err\|rle_overflow`, `[7]`=`hb_cnt[23]` |
| `uio_in` | in | `8` | `[3:0]`=Lane 0 input, `[7:4]`=Lane 1 input (ignored in loopback mode) |
| `uio_out` | out | `8` | `[3:0]`=`l0_pin_out ^ glitch_out_mask`, `[7:4]`=`l1_pin_out` |
| `uio_oe` | out | `8` | `[3:0]`=`l0_pin_oe`, `[7:4]`=`l1_pin_oe` (`0`=Hi-Z, `1`=drive) |
| `ena` | in | `1` | Tiny Tapeout power-enable (tied into `_unused`) |
| `clk` | in | `1` | `50 MHz` system clock |
| `rst_n` | in | `1` | Active-low synchronous reset |

---

## Submodule Instances & Interconnect Summary

| Instance | Module | Role |
|---|---|---|
| `u_spi` | `spi_slave` | Synchronizes Mode 0 SPI and drives internal `0x00–0x7F` register/stream bus |
| `u_lane0` | `lane_core #(8, 4)` | Protocol Lane 0 (`uio[3:0]`, even arbiter cycles, glitch-injectable output) |
| `u_lane1` | `lane_core #(8, 4)` | Protocol Lane 1 (`uio[7:4]`, odd arbiter cycles) |
| `u_trig` | `trigger_engine` | 2-stage sequential matcher, cross-starter, glitch pulse generator, RLE freeze controller |
| `u_rle` | `rle_capture` | `64 × 24`-bit RLE transition compressor with sticky overflow flag |

---

## Host SPI Register / Streaming Map

| Addr | Name | R/W | Description |
|---|---|---|---|
| `0x00` | `CTRL` | W | `[0]`=L0 start, `[1]`=L1 start, `[2]`=L0 stop, `[3]`=L1 stop, `[4]`=RLE en, `[5]`=RLE clr, `[6]`=reset load ptrs |
| `0x01` | `STATUS` | R | `{l1_tx_full, l0_tx_full, rle_full, rle_empty, l1_halted, l0_halted, l1_active, l0_active}` |
| `0x02` | `STATUS2` | R | `{2'b00, mode_loopback, rle_overflow, l1_err, l0_err, l1_rx_empty, l0_rx_empty}` |
| `0x03–0x04` | `L0_PC / L1_PC` | R | Live program counters for Lane 0 / Lane 1 |
| `0x05–0x08` | `L0/L1 CRC` | R | Live 16-bit CRC-16 readback (L/H bytes) |
| `0x09` | `ID` | R | Constant magic ID **`0xC7`** |
| `0x10` | `TRIG_CTRL` | R/W | `[0]`=en, `[1]`=arm pulse, `[2]`=edge_pol, `[5:3]`=action, `[7:6]`=glitch pin |
| `0x11–0x14` | `TRIG_S0 / S1` | R/W | Stage 0 & 1 match value and mask bytes |
| `0x15` | `TRIG_EDGE_MASK` | R/W | Stage 1 edge mask (`0x00` = ignore edges) |
| `0x16–0x17` | `TRIG_GLITCH / HOLDOFF` | R/W | Glitch pulse width (`0..255` cyc) and post-trigger RLE freeze holdoff |
| `0x18` | `TRIG_STATUS` | R | `{rle_count[6:3], glitch_active, cap_freeze, trig_state_dbg[1:0]}` |
| `0x20–0x23` | `EV_TS` | R | 32-bit `EVENT_IRQ` timestamp (little-endian) |
| `0x40 / 0x42` | `L0_PROG / L1_PROG` | W | Stream 16-bit instructions (hi byte then lo byte; auto-inc, `128` deep) |
| `0x50–0x52` | `RLE_DATA` | R | `0x50`=pins, `0x51`=run[15:8], `0x52`=run[7:0] (**auto-pop**) |
| `0x60 / 0x61` | `L0/L1 FIFO` | R/W | Write pushes TX FIFO; read pops RX FIFO |

---

## Key Architectural Decisions

1. **Fixed-Slot Alternating Fetch Arbiter (`slot_sel`):** Toggles every cycle (`l0_grant = ~slot_sel`, `l1_grant = slot_sel`), guaranteeing deterministic fetch latency and zero cross-lane interference.
2. **Un-reset Instruction Banks (`l0_imem` / `l1_imem`):** Both `128 × 16`-bit arrays (`4,096` flip-flops) intentionally omit synchronous reset to save reset-tree routing and fanout; host programs them before starting a lane.
3. **Single-Chip Loopback & Glitch Path:** `mode_loopback` internally routes `l0_pin_out_g` → `l1_pin_in` and `l1_pin_out` → `l0_pin_in` while `bus_sample` taps `uio_out`—allowing full UART/protocol + trigger + RLE self-testing with zero external wires.
4. **Heartbeat Indicator (`hb_cnt[23]`):** Divides `50 MHz` by `2^24` (`≈2.98` transitions/s, `~1.49 Hz` blink) for instant visual proof-of-life on silicon.

---

## Project Objectives Cross-Check

| Objective | Status | Notes |
|---|---|---|
| General-purpose dual-lane protocol SoC | **Pass** | Zero hardcoded UART/SPI/I2C blocks; all protocol logic lives in `l0_imem`/`l1_imem`. |
| Post-fabrication reprogrammability | **Pass** | `256` total instructions (`128` per lane) streamable live over SPI Mode 0. |
| Protocol-agnostic debug & fault injection | **Pass** | Integrates `trigger_engine`, glitch XOR, `64×24` `rle_capture`, and 32-bit `ev_ts`. |
| Tiny Tapeout / LibreLane sign-off | **Pass** | `0` lint/DRC/LVS/antenna errors, `59.59 MHz` slow Fmax, `10/10` precheck passed. |

### Notes 
- **Instruction address width:** `l0_pc[6:0]` and `l1_pc[6:0]` index the `128`-deep arrays; `PC` readback (`0x03`/`0x04`) remains 8-bit.
- **Glitch target:** `glitch_out_mask` XORs exclusively onto Lane 0 outputs (`l0_pin_out[3:0]`), allowing Lane 1 (or an external receiver) to observe injected faults.
- **Shared timestamp latch:** `ev_ts` latches `ts_cnt` on `l0_ev_v || l1_ev_v` (stores the most recent `EVENT_IRQ` timestamp from either lane).

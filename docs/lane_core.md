# `src/lane_core.v` — Deadline-Scheduled Protocol Lane Core

`lane_core` is the programmable 16-bit microcode processor at the heart of **ChronoWire**. It is instantiated twice in `src/project.v` (`u_lane0` and `u_lane1`), giving the chip two independent, zero-interference protocol engines capable of driving and sampling 4 bidirectional pins each with `20 ns` (`50 MHz`) timing resolution.

> **Core design principle:** *No protocol is hardcoded inside this module.* UART, SPI, I2C, and Low-Speed USB (`1.5 Mbps` NRZI) all execute as software programs loaded into external instruction memory (`l0_imem` / `l1_imem`).

---

## Block Diagram

```mermaid
flowchart LR
    subgraph IMEM["External Fetch Interface"]
        IA["imem_addr[PC_W-1:0]"]
        IR["imem_rdata[15:0]"]
        IG["imem_grant"]
    end

    subgraph CTRL["Run & Sync Control"]
        RC["start, stop,\next_trig, cross_trig_in"]
        ST["active, halted,\nerr_flag, cross_trig_out"]
    end

    subgraph CORE["lane_core (PC_W=8, PIN_W=4)"]
        DEC["Instruction Decoder\n(12 Opcodes)"]
        FSM["7-State Execution FSM\n(IDLE / FETCH / WAIT_TIMER /\nWAIT_PIN / SHIFT_OUT /\nSHIFT_IN / HALT)"]
        PC["PC, Loop Counter (12b),\nDeadline Timer (16b), zero_flag"]
        CFG["Config Regs:\nod_mask, pin_dir_cfg,\ncodec_mode, rx/tx_pin_sel"]
        SH["Shift Engine (8b)\nMSB/LSB, div 0–63,\nNRZI TX Codec"]
        CRC["16-bit Programmable\nCRC / LFSR"]
        TXF["4-Byte TX FIFO\n(tx_mem[0:3])"]
        RXF["4-Byte RX FIFO\n(rx_mem[0:3])"]
        IO["I/O Slice\n(Push-Pull / Open-Drain)"]
    end

    IR --> DEC
    IG --> FSM
    RC --> FSM
    FSM --> IA
    FSM --> ST
    DEC --> FSM
    DEC --> CFG
    DEC --> CRC
    DEC --> PC
    PC --> FSM
    CFG --> IO
    CFG --> SH
    TXF -->|"tx_mem[tx_rd_ptr]"| SH
    SH -->|"rx_push_data"| RXF
    SH <--> IO
    IO <-->|"pin_in / pin_out / pin_oe"| EXT["External Pins / Loopback"]
```

---

## Execution FSM

```mermaid
stateDiagram-v2
    [*] --> ST_IDLE
    ST_IDLE --> ST_FETCH : start
    ST_FETCH --> ST_WAIT_TIMER : OP_WAIT_AT (timer) / OP_SET_PIN (dly>0)
    ST_FETCH --> ST_WAIT_PIN : OP_WAIT_AT (pin)
    ST_FETCH --> ST_SHIFT_OUT : OP_SHIFT_OUT
    ST_FETCH --> ST_SHIFT_IN : OP_SHIFT_IN
    ST_FETCH --> ST_HALT : OP_HALT
    ST_WAIT_TIMER --> ST_FETCH : deadline_cnt <= 1
    ST_WAIT_PIN --> ST_FETCH : pin match (Z=1) / timeout (Z=0)
    ST_SHIFT_OUT --> ST_FETCH : last bit done
    ST_SHIFT_IN --> ST_FETCH : last bit done
    ST_HALT --> ST_FETCH : start
```

---

## Parameters

| Parameter | Default | Description |
|---|---:|---|
| `PC_W` | `8` | Program counter width (supports up to `256` instructions; `project.v` maps `128×16` banks) |
| `PIN_W` | `4` | Number of protocol I/O pins controlled by this lane |

---

## Port Reference

| Port | Dir | Width | Description |
|---|---|---:|---|
| `clk` | in | `1` | `50 MHz` system clock (`20 ns` period) |
| `rst_n` | in | `1` | Active-low synchronous reset |
| `start`, `stop` | in | `1` | Start/restart lane from `PC=0` or force stop back to `ST_IDLE` |
| `ext_trig`, `cross_trig_in` | in | `1` | External or peer-lane trigger inputs for `OP_BRANCH` (`cond=7`) |
| `cross_trig_out` | out | `1` | Single-cycle trigger pulse emitted by `OP_EVENT_IRQ` (`[7]=1`) |
| `active`, `halted`, `err_flag` | out | `1` | Lane status flags (error sets on RX overflow or invalid opcode) |
| `imem_addr` | out | `PC_W` | Current fetch address (`pc`) |
| `imem_rdata` | in | `16` | Current instruction word from program memory |
| `imem_grant` | in | `1` | Arbiter grant token (even cycles for L0, odd for L1) |
| `tx_push`, `tx_wdata` | in | `1`, `8` | Host write into internal 4-byte TX FIFO |
| `tx_full`, `tx_empty` | out | `1` | TX FIFO status flags |
| `rx_pop`, `rx_rdata` | in/out | `1`, `8` | Host read/pop from internal 4-byte RX FIFO |
| `rx_full`, `rx_empty` | out | `1` | RX FIFO status flags |
| `pin_in`, `pin_out`, `pin_oe` | in/out/out | `PIN_W` | Protocol pin slice (`pin_oe` supports push-pull & open-drain) |
| `event_valid`, `event_id`, `event_tag` | out | `1`, `4`, `7` | Event strobe (latches 32-bit `ev_ts` in `project.v`) |
| `dbg_pc`, `dbg_crc` | out | `PC_W`, `16` | Debug readback for PC and live CRC-16 register |

---

## Key Internal Mechanisms

1. **Open-Drain vs. Push-Pull I/O (`pin_oe` combinational block):**
   - If `od_mask[j] == 1` (e.g., I2C, 1-Wire), `pin_oe[j] = ~pin_out[j]` — drives low when `0`, releases to Hi-Z when `1`.
   - If `od_mask[j] == 0` (e.g., UART, SPI), `pin_oe[j] = pin_dir_cfg[j]`.
2. **Shift Engine Timing (`ST_SHIFT_OUT` / `ST_SHIFT_IN`):**
   - Each bit lasts `sh_div_reload + 1` clock cycles (`1–64` cycles = `20 ns–1.28 µs`).
   - `ST_SHIFT_OUT` drives `tx_pin_val` continuously (with optional **NRZI** encoding when `sh_codec_en && codec_mode == 2'b01`).
   - `ST_SHIFT_IN` samples `pin_in[rx_pin_sel]` at the **end** of each bit window (`sh_div_cnt == 0`) and pushes the completed byte into the RX FIFO when `sh_auto_push == 1`.
3. **16-Bit Programmable CRC/LFSR (`crc_next_bit`):**
   - Default polynomial `0x1021` (CRC-16-CCITT), default seed `0xFFFF`, both runtime-writable via `OP_CONFIG`.
4. **Clean FIFO Control (Verilator & Yosys Safe):**
   - `tx_pop_int`, `rx_push_int`, and `rx_push_data` are combinational `wire`s, eliminating blocking assignments inside `always @(posedge clk)`.
   - Separate loop indices (`integer j;` in `always @(*)` and `integer i;` in `always @(posedge clk)`) prevent multi-driver conflicts in Yosys.

---

## Project Objectives Cross-Check

| Objective | Status | Notes |
|---|---|---|
| General-purpose programmable ISA (no hardcoded protocols) | **Pass** | All 12 opcodes operate purely on pins, timers, shifts, loops, branches, and CRC. |
| Post-fabrication reprogrammability | **Pass** | Executes arbitrary 16-bit microcode fetched via `imem_addr`/`imem_rdata`. |
| Baseline protocols (UART, SPI, I2C) | **Pass** | Supports push-pull, open-drain (`od_mask`), MSB/LSB-first, and pin-level waits. |
| High-speed stretch (`1.5 Mbps` USB NRZI) | **Pass (TX)** | `codec_mode = 2'b01` performs hardware NRZI encoding in `ST_SHIFT_OUT`. |
| Clean lint & synthesis (Verilator 5.054 / Yosys 0.72) | **Pass** | `0` warnings, `0` latches, `0` multi-driver conflicts. |

### Minor Notes / Known Scope Limits (For Documentation Honesty)
- **NRZI RX decoding:** `sh_codec_en` is latched on `OP_SHIFT_IN`, but NRZI decoding is not yet applied in `ST_SHIFT_IN` (TX NRZI is implemented; RX currently samples raw bits).
- **`PC_W` coupling:** `pc + 8'd1` and `br_tgt[7:0]` assume `PC_W = 8` (matches `project.v`).
- **`OP_BRANCH` `cond=3`:** Always reads `pin_in[0]` rather than `rx_pin_sel`.
- **UART RX wait offset:** Because `ST_SHIFT_IN` samples at the *end* of each `div + 1` window, `uart_rx` waits `div // 3` cycles after detecting the falling start bit (verified in `test/test.py` and `tools/chronowire_asm.py`).

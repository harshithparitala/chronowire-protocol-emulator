![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) 

# ChronoWire — Closed-Loop, Dual-Lane Programmable Protocol Emulator ASIC

**IHP SG13CMOS5L** · **8×4 Tiles** · **50 MHz (20 ns)** · **Precheck 10/10 Passed** · **Apache-2.0**

**ChronoWire** (`tt_um_harshithparitala_chronowire`) is an open-source, **general-purpose programmable protocol emulator, hardware trigger/glitch engine, and RLE logic analyzer** built on **IHP SG13CMOS5L (`8×4` tiles, `50 MHz`)** for Tiny Tapeout.

> **Core philosophy:** *The protocol lives in the program, not in the silicon.*
> There are zero hardcoded UART, SPI, or I2C engines. All pin timing, framing, shifting, sampling, and CRC logic execute as 16-bit microcode loaded live over SPI after fabrication—so the fabricated chip can speak protocols never planned at design time.

---

## Challenge Alignment

| Challenge Requirement | ChronoWire Implementation | Proof in Repo |
|---|---|---|
| **General-purpose programmable processor** | Dual `lane_core` microcode engines (`128×16` banks, 12-opcode ISA, `20 ns` resolution) | `src/lane_core.v` |
| **Post-fabrication reprogrammability** | SPI Mode 0 host loader streams new microcode live to `0x40`/`0x42` at runtime | `src/spi_slave.v`, `src/project.v` |
| **Baseline protocols (UART, SPI, I2C)** | Software microcode programs running on identical silicon; UART TX→RX loopback verified | `tools/chronowire_asm.py`, `test/test.py` |
| **Stretch target (Low-Speed USB)** | `1.5 Mbps` NRZI framing (`codec_mode = 1`, `~33` cycles/bit @ `50 MHz`) | `tools/chronowire_asm.py` (`prog_usb_ls_sync`) |
| **Toolchain & examples included** | Pure-Python assembler outputting exact 16-bit hex matching RTL bit-for-bit | `tools/chronowire_asm.py` |
| **Protocol-agnostic debug value** | 2-stage sequential trigger + `1–255`-cycle glitch injector + `64×24` RLE analyzer + 32-bit `EVENT_IRQ` timestamp | `src/trigger_engine.v`, `src/rle_capture.v` |

---
## ChronoWire Datapath & Architecture

```mermaid
%%{init: {'theme': 'base', 'themeVariables': {'background': '#000000', 'lineColor': '#E2E8F0', 'textColor': '#F8FAFC', 'fontFamily': 'Arial'}}}%%
flowchart TB
    FSM["Control FSM & Decoder<br/>(7 States • 12 Opcodes)"]

    IN["Input pins<br/>uio_in[7:0]<br/>(or Loopback)"]

    subgraph DP["Datapath (one per lane: u_lane0 & u_lane1)"]
        direction LR
        subgraph C1["Input & Timing"]
            direction TB
            WP["Pin / Edge Wait<br/>WAIT_PIN + timeout"]
            TMR["Deadline Timer<br/>16-bit counter"]
            LOOP["Loop Counter<br/>12-bit up/down"]
        end

        subgraph C2["Processing & I/O"]
            direction TB
            SH["comm: 8-bit Shifter<br/>1–8 bits • div 0–63"]
            CRC["CRC-16 / LFSR<br/>poly 0x1021 (prog.)"]
            NRZI["NRZI TX Codec<br/>/ Raw bypass"]
            CFG["Config Regs<br/>OD_MASK, DIR, SEL"]
        end

        subgraph C3["FIFOs & Fault Inject"]
            direction TB
            TXF["4-Byte TX FIFO<br/>(0x60 / 0x61)"]
            RXF["4-Byte RX FIFO<br/>(0x60 / 0x61)"]
            XOR["Glitch XOR Unit<br/>L0 ^ glitch_mask"]
        end
    end

    subgraph HOST["Host, Memory & Closed-Loop Debug"]
        direction TB
        SPI["Host SPI & CSRs<br/>spi_slave.v (Mode 0)<br/>0x00–0x61 • ID 0xC7"]
        MEM["Program Memory<br/>l0/l1_imem (128×16)<br/>Fixed-Slot Arbiter"]
        DBG["2-Stage Trigger & Glitch<br/>trigger_engine.v<br/>64×24 RLE • 32-bit ev_ts"]
    end

    OUT["Output pins<br/>uio_out / uio_oe<br/>(Push-Pull / Open-Drain)"]

    FSM -->|"control commands"| DP
    DP -->|"status & zero_flag"| FSM

    IN --> WP
    IN --> SH
    IN --> DBG

    TXF -->|"bytes to send"| SH
    SH --> CRC
    SH --> NRZI
    SH -->|"received bytes"| RXF
    CFG --> NRZI
    NRZI --> XOR
    DBG -->|"glitch_out_mask"| XOR
    XOR --> OUT

    TXF <--> SPI
    RXF <--> SPI
    SPI <--> MEM
    SPI <--> DBG
    MEM --> FSM
    DBG -->|"trig_start / freeze"| DP

    classDef fsm fill:#C7D2FE,stroke:#6366F1,color:#0F172A,stroke-width:2px
    classDef navy fill:#0A1172,stroke:#CBD5E1,color:#FFFFFF,stroke-width:1.5px
    classDef shft fill:#E0E7FF,stroke:#312E81,color:#0F172A,stroke-width:1.5px
    classDef fifo fill:#FDE4C8,stroke:#D97706,color:#0F172A,stroke-width:1.5px
    classDef host fill:#FEF08A,stroke:#CA8A04,color:#0F172A,stroke-width:1.5px
    classDef pin fill:#0A1172,stroke:#FFFFFF,color:#FFFFFF,stroke-width:2px

    class FSM fsm
    class WP,TMR,LOOP,CRC,NRZI,CFG,XOR navy
    class SH shft
    class TXF,RXF fifo
    class SPI,MEM,DBG host
    class IN,OUT pin

    style DP fill:#ECEFF4,stroke:#64748B,color:#0F172A,stroke-width:2px
    style C1 fill:#ECEFF4,stroke:none
    style C2 fill:#ECEFF4,stroke:none
    style C3 fill:#ECEFF4,stroke:none
    style HOST fill:#000000,stroke:none,color:#FFFFFF
```


- **Control FSM & Decoder (Lavender):** Each lane (`u_lane0`, `u_lane1`) executes 16-bit microcode instructions through a 7-state FSM (`IDLE`, `FETCH`, `WAIT_TIMER`, `WAIT_PIN`, `SHIFT_OUT`, `SHIFT_IN`, `HALT`). It sends control commands down into the datapath and reads back flags (`zero_flag`, `tx_empty`, `rx_full`, `loop_cnt != 0`) for conditional branching.
- **Input & Timing Units (Navy — Left):**
  - **Pin / Edge Wait (`WAIT_PIN`):** Polls a selected pin for a target level with a programmable 7-bit timeout.
  - **Deadline Timer (16-bit):** Holds pin states for exact cycle multiples (`20 ns` resolution at `50 MHz`).
  - **Loop Counter (12-bit):** Hardware counter supporting zero-overhead protocol loops (`LOOP_SET` / `LOOP_DEC`).
- **Processing & I/O Units (Navy / Light Indigo — Center):**
  - **8-bit Shifter (`comm`):** Shifts `1–8` bits per instruction (MSB- or LSB-first) at `1–64` cycles/bit (`div = 0..63`).
  - **CRC-16 / LFSR:** Single-cycle programmable checksum engine (default `0x1021`, seed `0xFFFF`).
  - **NRZI TX Codec / Raw Bypass:** Encodes bitstreams in hardware for Low-Speed USB (`~1.515 Mbps` @ `50 MHz`) or outputs raw logic levels.
  - **Config Registers:** Runtime control of open-drain mask (`OD_MASK` for I2C/1-Wire), push-pull direction (`PIN_DIR`), and pin muxing.
- **FIFOs & Fault Injector (Peach / Navy — Right of Datapath):**
  - **4-Byte TX / RX FIFOs:** Auto-feed `SHIFT_OUT` and auto-capture `SHIFT_IN`, decoupled from host SPI speed.
  - **Glitch XOR Unit:** Inverts a selectable Lane 0 pin for `1–255` clock cycles (`20 ns` steps) when armed by `trigger_engine`.
- **Host, Memory & Closed-Loop Debug (Yellow — Far Right):**
  - **Host SPI & CSRs (`spi_slave.v`):** Mode 0 interface (`0x00–0x61`, magic ID `0xC7`) synchronized cleanly to `50 MHz`.
  - **Program Memory (`l0/l1_imem`):** Dual `128×16` banks fed by a fixed-slot alternating arbiter (even cycles = L0, odd = L1).
  - **Trigger, RLE & Timestamp:** 2-stage sequential trigger (`trigger_engine.v`), `64×24`-bit RLE logic analyzer (`rle_capture.v`), and 32-bit `EVENT_IRQ` timestamp (`ev_ts`).

## End-to-End Execution Workflow

```mermaid
flowchart TD
    A["1. Write Protocol in Python\n(tools/chronowire_asm.py)"] --> B["2. Assemble to 16-bit Microcode Words"]
    B --> C["3. Stream via SPI Mode 0\n(0x40 → L0_PROG, 0x42 → L1_PROG)"]
    C --> D["4. Optional: Configure Trigger & Glitch\n(0x10–0x17) + Enable RLE (CTRL[4])"]
    D --> E["5. Push Payload to TX FIFO (0x60/0x61)\n& Start Lanes (CTRL[1:0])"]
    E --> F["6. Dual Lanes Execute at 50 MHz\n(20 ns Deterministic Timing)"]
    F --> G["7. Trigger Matches → Cross-Start / Glitch /\nFreeze RLE after Holdoff"]
    G --> H["8. Read RX FIFO (0x60/0x61), RLE Words\n(0x50–0x52), CRC-16 & Timestamp (0x20–0x23)"]
```

---

## Module Breakdown

### 1. `src/project.v` — Top-Level SoC Interconnect (`tt_um_harshithparitala_chronowire`)
Ties together the SPI host bridge, dual-lane processors, fixed-slot fetch arbiter, program memories, trigger engine, RLE analyzer, and timestamp counter.
- **Fixed-slot alternating arbiter (`slot_sel`):** Grants `l0_imem` on even clock cycles and `l1_imem` on odd cycles—guaranteeing zero cross-lane fetch contention.
- **Dual-bank program memory:** `l0_imem[0:127]` and `l1_imem[0:127]` (`256 × 16`-bit total capacity, auto-incrementing on streaming writes to `0x40`/`0x42`).
- **Internal loopback (`mode_loopback = ui_in[7]`):** Connects `l0_pin_out_g` directly to `l1_pin_in` and vice versa for single-chip self-testing.
- **Glitch injection XOR:** `l0_pin_out_g = l0_pin_out ^ glitch_out_mask` lets `trigger_engine` inject cycle-exact inverted pulses onto any Lane 0 pin.
- **32-bit `EVENT_IRQ` timestamping:** Free-running `ts_cnt[31:0]` latched into `ev_ts[31:0]` whenever either lane pulses `event_valid`.

### 2. `src/lane_core.v` — 16-Bit Deadline-Scheduled Protocol Processor
Parameterized (`PC_W = 8`, `PIN_W = 4`), instantiated twice (`u_lane0`, `u_lane1`). Each lane contains:
- **7-state FSM:** `ST_IDLE`, `ST_FETCH`, `ST_WAIT_TIMER`, `ST_WAIT_PIN`, `ST_SHIFT_OUT`, `ST_SHIFT_IN`, `ST_HALT`.
- **Programmable I/O slice:** Per-pin output enable (`pin_dir_cfg`) and open-drain mode (`od_mask`, required for I2C/1-Wire).
- **Variable-rate shift engine:** 1–8 bits/instruction, MSB- or LSB-first, `div_reload` `0–63` (`1–64` cycles/bit), raw or **NRZI** line coding (`codec_mode = 1`).
- **4-byte TX & RX FIFOs:** Auto-pop on `OP_SHIFT_OUT` (when `pull_tx=1`) and auto-push on `OP_SHIFT_IN` (when `auto_push=1`), with overflow error flagging.
- **Programmable 16-bit CRC/LFSR:** Runtime-configurable polynomial and seed (`crc_poly`, `crc_reg`, default `0x1021` / `0xFFFF`).

### 3. `src/spi_slave.v` — Host Control & Program Loader (Mode 0)
Single-clock-domain SPI slave running fully synchronized to the `50 MHz` system clock:
- **Synchronizers:** 2-FF on `spi_cs_n` and `spi_mosi`, 3-FF edge detector on `spi_sck` (`sck_rise` / `sck_fall`).
- **Command format:** Byte 0 = `[7]` (`1`=write, `0`=read), `[6:0]`=address.
- **Auto-increment vs. streaming:** CSR addresses (`0x00–0x3F`) auto-increment; streaming windows (`0x40–0x7F`) hold the address for burst program loads and FIFO/RLE streaming.

### 4. `src/trigger_engine.v` — 2-Stage Sequential Trigger & Glitch Injector
Protocol-agnostic hardware state machine (`ST_IDLE → ST_WAIT_S0 → ST_WAIT_S1 → ST_FIRED`) sampling `uio_in` (or `uio_out` in loopback mode) every `20 ns`:
- **Stage 0:** Matches `(sample_in & s0_mask) == (s0_val & s0_mask)`.
- **Stage 1:** Matches `(sample_in & s1_mask) == (s1_val & s1_mask)` plus optional rising/falling edge check (`edge_mask`, `edge_pol`).
- **Hardware actions (`cfg_action[2:0]`):** Cross-start Lane 0 (`[0]`), cross-start Lane 1 (`[1]`), arm post-trigger holdoff (`[2]`) to freeze RLE capture (`cap_freeze`).
- **Fault/glitch injector:** Drives a one-hot `glitch_out_mask` on `cfg_glitch_pin` for exactly `cfg_glitch_len` clock cycles (`1–255` × `20 ns`; `0` disables).

### 5. `src/rle_capture.v` — 64-Entry × 24-Bit RLE Logic Analyzer
Compresses live bus transitions into `{pins[7:0], run_len[15:0]}` words:
- **64-entry ring buffer** with up to `65,535` cycles (`≈1.31 ms` @ `50 MHz`) per entry.
- **Sticky `overflow` flag** if a transition occurs while full without a simultaneous host pop.
- **Non-destructive peek + auto-pop:** Read `0x50` (`pins`) and `0x51` (`run[15:8]`) without advancing; reading `0x52` (`run[7:0]`) pops the entry.

---

## 16-Bit Instruction Set Architecture (`src/lane_core.v`)

| Opcode `[15:12]` | Mnemonic | Bit Encoding `[11:0]` | Function |
|---|---|---|---|
| `0x0` | `NOP` | `0000_0000_0000` | No operation |
| `0x1` | `WAIT_AT` | `0` + `cycles[10:0]` | Wait `1–2047` cycles (`20 ns` steps) |
| `0x1` | `WAIT_PIN` | `1` + `0` + `pin[1:0]` + `lvl` + `timeout[6:0]` | Wait for pin level (`Z=1` on match, `0` on timeout) |
| `0x2` | `SET_PIN` | `val[3:0]` + `mask[3:0]` + `dly[3:0]` | Masked pin update + optional `0–15` cycle delay |
| `0x3` | `SHIFT_OUT` | `(bits-1)[2:0]` + `msb` + `pull_tx` + `codec` + `div[5:0]` | Shift `1–8` bits out (`div+1` cycles/bit) |
| `0x4` | `SHIFT_IN` | `(bits-1)[2:0]` + `msb` + `auto_push` + `codec` + `div[5:0]` | Sample `1–8` bits in at end of each `div+1` window |
| `0x5` | `CRC_STEP` | `[10]=rst`, `[11]=imm_en`, `[0]=bit` | Reset CRC to `0xFFFF` or advance 1 bit |
| `0x6` | `BRANCH` | `cond[2:0]` + `0` + `target[7:0]` | `0=ALWAYS, 1=Z, 2=NZ, 3=PIN0, 4=TX_EMPTY, 5=RX_FULL, 6=LOOP_NZ, 7=TRIG` |
| `0x7` | `LOOP_SET` | `count[11:0]` | Load loop counter (`0–4095`) |
| `0x8` | `LOOP_DEC` | `0000` + `target[7:0]` | Decrement counter; branch if non-zero |
| `0x9` | `CONFIG` | `sel[2:0]` + `0` + `val[7:0]` | `0=OD_MASK, 1=CODEC/RX, 2/3=POLY_L/H, 4/5=CRC_L/H, 6=PIN_DIR, 7=TX_PIN` |
| `0xA` | `EVENT_IRQ` | `ev_id[3:0]` + `xtrig` + `tag[6:0]` | Pulse IRQ, latch 32-bit `ev_ts`, optional cross-trigger |
| `0xF` | `HALT` | `0000_0000_0000` | Halt lane and assert `halted` |

---

## Pinout & Host Register Map

### Pinout
- **`ui_in`:** `[0]`=`spi_sck`, `[1]`=`spi_mosi`, `[2]`=`spi_cs_n`, `[3]`=`lane0_trig`, `[4]`=`lane1_trig`, `[5]`=`cap_trig`, `[6]`=`sys_start`, `[7]`=`mode_loopback`
- **`uo_out`:** `[0]`=`spi_miso`, `[1]`=`l0_active`, `[2]`=`l1_active`, `[3]`=`l0_ev_v`, `[4]`=`l1_ev_v`, `[5]`=`~rle_empty`, `[6]`=`err_any`, `[7]`=`hb_cnt[23]`
- **`uio[3:0]`:** Lane 0 programmable protocol pins (`PROTO_P0..P3`)
- **`uio[7:4]`:** Lane 1 programmable protocol pins (`PROTO_P4..P7`)

### Host SPI CSR / Streaming Map
| Addr | Name | R/W | Description |
|---|---|---|---|
| `0x00` | `CTRL` | W | `[0]`=L0 start, `[1]`=L1 start, `[2]`=L0 stop, `[3]`=L1 stop, `[4]`=RLE en, `[5]`=RLE clr, `[6]`=reset load ptrs |
| `0x01` | `STATUS` | R | `{l1_tx_full, l0_tx_full, rle_full, rle_empty, l1_halted, l0_halted, l1_active, l0_active}` |
| `0x02` | `STATUS2` | R | `{2'b00, mode_loopback, rle_overflow, l1_err, l0_err, l1_rx_empty, l0_rx_empty}` |
| `0x03–0x04` | `L0_PC / L1_PC` | R | Current lane PC |
| `0x05–0x08` | `L0/L1 CRC` | R | 16-bit CRC readback (low/high bytes) |
| `0x09` | `ID` | R | Magic ID byte **`0xC7`** |
| `0x10` | `TRIG_CTRL` | R/W | `[0]`=en, `[1]`=arm pulse, `[2]`=edge_pol, `[5:3]`=action, `[7:6]`=glitch pin |
| `0x11–0x14` | `TRIG_S0 / S1` | R/W | Stage 0 & 1 match value and mask bytes |
| `0x15` | `TRIG_EDGE_MASK` | R/W | Stage 1 edge mask (`0x00` = ignore edges) |
| `0x16–0x17` | `TRIG_GLITCH / HOLDOFF` | R/W | Glitch width (`1–255` cyc) and post-trigger RLE freeze holdoff |
| `0x18` | `TRIG_STATUS` | R | `{rle_count[6:3], glitch_active, cap_freeze, trig_state[1:0]}` |
| `0x20–0x23` | `EV_TS` | R | 32-bit `EVENT_IRQ` timestamp (little-endian bytes) |
| `0x40 / 0x42` | `L0_PROG / L1_PROG` | W | Stream 16-bit instructions (hi byte, then lo byte; auto-inc, 128 deep) |
| `0x50–0x52` | `RLE_DATA` | R | `0x50`=pins, `0x51`=run[15:8], `0x52`=run[7:0] (**auto-pop**) |
| `0x60 / 0x61` | `L0/L1 FIFO` | R/W | Write pushes TX FIFO; read pops RX FIFO |

---

## Toolchain & Reference Programs

Run the pure-Python assembler from the repo root:
```bash
python tools/chronowire_asm.py
```
Outputs verified 16-bit microcode for:
- **`uart_tx` (9 words):** `9C01 9E00 2110 1028 201F 3E8F 211F A101 F000`
- **`uart_rx` (7 words):** `9200 18FF 187F 1005 4E8F A202 F000`
- **`spi_master` (7 words):** `9C07 9E00 2472 2042 3F88 2442 F000`
- **`i2c_write` (10 words):** `9003 9E00 2338 2218 2024 3F94 2014 2228 2318 F000`
- **`usb_ls_sync` (6 words):** `9C01 9E00 9201 3EE0 A310 F000`

### Simulation (`test/test.py`)
`test_chronowire_full` verifies end-to-end in Cocotb + Icarus Verilog:
1. SPI bring-up (`ID == 0xC7`) and `mode_loopback` reflection in `STATUS2[5]`
2. Trigger engine programming, arming, and `ST_FIRED (3)` transition on the UART start bit
3. Live microcode upload over `0x40`/`0x42`
4. Full-frame UART 8N1 TX (`0xA5`) → Lane 1 RX (`0xA5`) loopback with both lanes halting cleanly
5. RLE capture (`0x50–0x52`) recording bus transitions and freezing after post-trigger holdoff

---

## Physical Implementation & Precheck Results

- **Process / Footprint:** IHP SG13CMOS5L, **`8×4` tiles**, `50 MHz`
- **Routing Utilisation:** **`57.479%`**
- **Total Wire Length:** **`2,129,123 µm`**
- **Key Cell Counts:** `6,398` `dfrbpq` flip-flops, `7,220` muxes (`mux2`/`mux4`), `12,107` buffers, `6,679` hold-fix delay gates (`dlygate4sd3`), `1,885` NAND, `1,878` combo logic, `1,407` NOR, `276` AND, `192` OR, `55,168` fill/decap cells
- **Tiny Tapeout Precheck:** **10 / 10 passed** (KLayout pin label overlap, SG13CMOS5L DRC, zero area, KLayout checks, pin/boundary/layer/cell-name/analog-pin checks, Verilog syntax check)

### Visual Verification
- **`docs/waveform_uart_trigger.png`** — Surfer waveform showing `u_trig.state` transitioning `0 → 1 → 3 (ST_FIRED)` on the UART `0xA5` start bit, `cap_active` gating `rle_capture`, and `used[6:0]` capturing `06` transitions before post-trigger freeze.
- **`docs/gds_viewer.png`** — Tiny Tapeout 3D interactive layout viewer confirming uniform cell placement and vertical power grid across the full `8×4` macro.
- **`docs/precheck_pass.png`** — All 10/10 Tiny Tapeout precheck checks green.
- **`docs/routing_stats.png`** — LibreLane routing summary showing `57.479%` utilization and cell breakdown.

---

## License
Apache-2.0 — Copyright (c) 2027 Harshith Paritala

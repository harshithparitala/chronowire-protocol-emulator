# `test/test.py` — End-to-End Cocotb Verification Suite

`test/test.py` drives the Tiny Tapeout wrapper (`test/tb.v` → `tt_um_harshithparitala_chronowire`) using **Cocotb** and **Icarus Verilog**. It verifies ChronoWire end-to-end as a single black-box chip over the external SPI Mode 0 interface at `50 MHz` (`20 ns` clock period), exercising program loading, dual-lane loopback, hardware triggering, and RLE capture in one self-checking test (`test_chronowire_full`).

---

## Testbench Flow Diagram

```mermaid
flowchart TD
    RST["Reset & Clock Start\n(50 MHz, mode_loopback=1, CS_N=1)"] --> S1["1. SPI Bring-Up\nRead 0x09 == 0xC7\nRead 0x02[5] == 1"]
    S1 --> S2["2. Arm Trigger Engine\nS0: pin0==1 → S1: pin0==0\nHoldoff=64, glitch=0, freeze=1"]
    S2 --> S3["3. Clear & Enable RLE\nCTRL = 0x70 (rst ptrs, clr, en)"]
    S3 --> S4["4. Stream Microcode over SPI\n0x40 ← uart_tx (9 words)\n0x42 ← uart_rx (7 words)"]
    S4 --> S5["5. Push 0xA5 → L0 TX FIFO (0x60)\nStart Both Lanes (CTRL=0x13)\nWait 350 Cycles"]
    S5 --> S6["6. Check Status & RX Byte\nSTATUS[3:2]==11 (both halted)\nRead 0x61 == 0xA5"]
    S6 --> S7["7. Check RLE Capture\nRead 0x50/0x51/0x52 (auto-pop)\nAssert run_len > 0"]
    S7 --> S8["8. Check Trigger FSM\nRead 0x18[1:0] == 3 (ST_FIRED)"]
```

---

## Helper Functions

| Function | Description |
|---|---|
| `spi_transfer(dut, data_bytes)` | Bit-bangs SPI Mode 0 on `ui_in[2:0]` (`6` clocks per half-SCK, safely meeting the `clk/6` synchronizer rule) and shifts out `uo_out[0]` (`MISO`). |
| `spi_read(dut, addr)` | 2-byte read transaction `[addr & 0x7F, 0x00]`, returning the second byte. |
| `spi_write(dut, addr, val)` | 2-byte write transaction `[0x80 \| (addr & 0x7F), val]`. |
| `load_program(dut, prog_addr, words)` | Streams a list of 16-bit microcode words big-endian (hi byte, then lo byte) into `0x40` or `0x42`. |

---

## Assertions Verified in `test_chronowire_full`

| Step | Register(s) | Assertion / Check |
|---:|---|---|
| 1 | `0x09`, `0x02` | `ID == 0xC7` and `STATUS2[5] == 1` (`mode_loopback`) |
| 2 | `0x10–0x17` | 2-stage trigger configured (`pin0: 1 → 0`) and armed with post-trigger RLE freeze (`holdoff = 64`) |
| 3 | `0x00` | Load pointers reset, RLE buffer cleared and enabled |
| 4 | `0x40`, `0x42` | Loads `uart_tx` (`9` words) and `uart_rx` (`7` words) matching `tools/chronowire_asm.py` |
| 5–6 | `0x60`, `0x01`, `0x61` | Both lanes halt cleanly (`STATUS & 0x0C == 0x0C`) and Lane 1 receives exact byte **`0xA5`** |
| 7 | `0x50–0x52` | RLE buffer non-empty and `run_len > 0` (auto-pops on `0x52`) |
| 8 | `0x18` | `TRIG_STATUS[1:0] == 3` (`ST_FIRED`) |

---

## Timing Detail: Why `uart_rx` Uses `0x18FF, 0x187F, 0x1005`

1. **`0x18FF` (`wait_pin 0, 1`):** Waits for Lane 0 to drive idle-high first (Lane 0 resets `pin_out[0]` to `0`, so without this guard Lane 1 triggers prematurely on reset-low).
2. **`0x187F` (`wait_pin 0, 0`):** Detects the real falling UART start bit.
3. **`0x1005` (`wait_cycles 5`):** Because `lane_core.v` samples at the *end* of each `div + 1` bit window in `ST_SHIFT_IN`, waiting `5` cycles centers sampling cleanly inside bit `0` (verified valid margin: `0x00`–`0x0D`).

---

## Project Objectives Cross-Check

| Objective | Status | Notes |
|---|---|---|
| Proves SPI bring-up & post-fab loading | **Pass** | Streams microcode live via `0x40`/`0x42` with zero preloaded ROM. |
| Proves dual-lane execution & UART loopback | **Pass** | Exact `0xA5` TX→RX loopback at `16` cycles/bit with clean halt. |
| Proves trigger engine & RLE analyzer | **Pass** | Verifies `ST_FIRED (3)` and `0x50–0x52` RLE readout with auto-pop. |
| Matches `tools/chronowire_asm.py` | **Pass** | Hex words match `prog_uart_tx(15)` and `prog_uart_rx(15)` bit-for-bit. |

### Coverage Gaps 
- `spi_master`, `i2c_write`, and `usb_ls_sync` programs are assembled in `tools/chronowire_asm.py` but not yet run as separate Cocotb tests.
- Active glitch injection (`TRIG_GLITCH > 0`) and `EV_TS` (`0x20–0x23`) readback are not explicitly asserted in `test_chronowire_full`.

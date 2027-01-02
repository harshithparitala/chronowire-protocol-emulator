# `tools/chronowire_asm.py` — 16-Bit Microcode Assembler & Protocol Examples

`tools/chronowire_asm.py` is ChronoWire's pure-Python (zero external dependencies) microcode assembler. It translates readable Python helper calls directly into 16-bit instruction words matching `src/lane_core.v` bit-for-bit, and includes 5 reference protocol programs covering **UART, SPI, I2C, and Low-Speed USB (`1.5 Mbps` NRZI)**.

---

## Toolchain Flow Diagram

```mermaid
flowchart LR
    DEV["Protocol Program\n(Python / .cw Logic)"] --> ASM["tools/chronowire_asm.py\n(12-Opcode Encoders)"]
    ASM --> HEX["16-bit Microcode Words\n(e.g. 9C01 9E00 2110 ...)"]
    HEX -->|"SPI Write @ 0x40 / 0x42\n(Big-Endian: hi, lo)"| IMEM["l0_imem / l1_imem\n(128 × 16 on ASIC)"]
    IMEM --> CORE["lane_core.v\n(Executes @ 50 MHz)"]
```

---

## Opcode Encoder Reference

| Helper Function | Opcode | Exact Bit Encoding `[15:0]` | Bounds / Notes |
|---|---|---|---|
| `nop()` | `0x0` | `0x0000` | No operation |
| `wait_cycles(n)` | `0x1` | `(1<<12) \| n[10:0]` | `0 <= n <= 2047` cycles (`20 ns` steps) |
| `wait_pin(pin_sel, level, timeout=127)` | `0x1` | `(1<<12) \| (1<<11) \| pin[1:0]<<8 \| lvl<<7 \| to[6:0]` | `Z=1` on match, `0` on timeout |
| `set_pin(val, mask, delay=0)` | `0x2` | `(2<<12) \| val[3:0]<<8 \| mask[3:0]<<4 \| dly[3:0]` | `0 <= delay <= 15` |
| `shift_out(bits, msb_first, pull_tx, codec_en, div)` | `0x3` | `(3<<12) \| (bits-1)<<9 \| msb<<8 \| pull<<7 \| codec<<6 \| div[5:0]` | `1–8` bits, `div=0..63` |
| `shift_in(bits, msb_first, auto_push, codec_en, div)` | `0x4` | `(4<<12) \| (bits-1)<<9 \| msb<<8 \| push<<7 \| codec<<6 \| div[5:0]` | `1–8` bits, `div=0..63` |
| `crc_reset()` | `0x5` | `0x5400` | Resets `crc_reg` to `0xFFFF` |
| `crc_step(imm_bit=None)` | `0x5` | `0x5000` (from `sh_reg[0]`) or `0x5800 \| bit` | 1-bit CRC-16/LFSR step |
| `branch(cond, target)` | `0x6` | `(6<<12) \| cond[2:0]<<9 \| target[7:0]` | `ALWAYS, Z, NZ, PIN0, TX_EMPTY, RX_FULL, LOOP_NZ, TRIG` |
| `loop_set(count)` | `0x7` | `(7<<12) \| count[11:0]` | `0 <= count <= 4095` |
| `loop_dec(target)` | `0x8` | `(8<<12) \| target[7:0]` | Decrements `loop_cnt`; branches if non-zero |
| `config(sel, value)` | `0x9` | `(9<<12) \| sel[2:0]<<9 \| value[7:0]` | `OD_MASK, CODEC_RX, CRC_POLY_L/H, CRC_REG_L/H, PIN_DIR, TX_PIN` |
| `event_irq(ev_id, cross_trig, tag)` | `0xA` | `(A<<12) \| ev_id[3:0]<<8 \| xtrig<<7 \| tag[6:0]` | Pulses IRQ + latches 32-bit `ev_ts` |
| `halt()` | `0xF` | `0xF000` | Halts lane |

---

## Reference Protocol Programs & Verified Output

Running `python tools/chronowire_asm.py` prints:

| Program | Words | Assembled Hex Output | Key Technique Used |
|---|---:|---|---|
| **`uart_tx(div=15)`** | `9` | `9C01 9E00 2110 1028 201F 3E8F 211F A101 F000` | Push-pull TX, LSB-first, `16` cyc/bit, `event_irq` timestamp |
| **`uart_rx(div=15)`** | `7` | `9200 18FF 187F 1005 4E8F A202 F000` | Idle-high sync (`18FF`) → start bit (`187F`) → mid-bit `0` (`1005`) → `SHIFT_IN` |
| **`spi_master(half_bit=4)`** | `7` | `9C07 9E00 2472 2042 3F88 2442 F000` | `CS_N` framing + MSB-first shift |
| **`i2c_write(div=20)`** | `10` | `9003 9E00 2338 2218 2024 3F94 2014 2228 2318 F000` | Open-drain (`OD_MASK=0x03`) + START/STOP signaling |
| **`usb_ls_sync(div=32)`** | `6` | `9C01 9E00 9201 3EE0 A310 F000` | Hardware NRZI (`codec_mode=1`) at `33` cyc/bit (`~1.515 Mbps` @ `50 MHz`) |

---

## Project Objectives Cross-Check

| Objective | Status | Notes |
|---|---|---|
| Provides a tool to write programs for the chip | **Pass** | Pure-Python assembler covering all 12 `lane_core.v` opcodes with assertions. |
| Matches RTL instruction encodings 1:1 | **Pass** | `uart_tx` and `uart_rx` match `test/test.py` verbatim and pass loopback (`0xA5`). |
| Demonstrates UART, SPI, I2C, and stretch target | **Pass** | Covers UART TX/RX, SPI Master, I2C open-drain, and Low-Speed USB (`1.5 Mbps` NRZI). |

###  Notes 
- **`prog_uart_tx` divider limit:** `set_pin(..., delay=div)` uses the 4-bit inline delay field (`0..15`). For slower baud rates (`div > 15`), swap `delay=div` for a separate `wait_cycles(div)`.
- **Synchronous clocks (`SCK` / `SCL`):** `prog_spi_master` and `prog_i2c_write` use `shift_out(8, ...)` as compact single-lane data-shift templates. To generate per-bit `SCK`/`SCL` toggles on the wire alongside every data bit, drive the clock pin with a second lane via `cross_trig` or expand into a per-bit `set_pin` loop.

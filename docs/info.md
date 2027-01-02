## How it works

**ChronoWire** is an open-source, **general-purpose programmable protocol emulator ASIC** running at 50 MHz on IHP SG13CMOS5L (`8×4` tiles). **The protocol lives in the program, not in the silicon** — there are zero hardcoded UART, SPI, or I2C engines.

### Architecture
1. **Dual Deadline-Scheduled Protocol Lanes (`lane_core.v` × 2)** — Two independent 16-bit microcode processors executing from `128×16` instruction banks (`l0_imem`, `l1_imem`) via a fixed-slot alternating fetch arbiter. The 12-opcode ISA covers pin control, open-drain/push-pull config, cycle-accurate waits (`20 ns` steps), variable-rate raw/NRZI shifting, programmable CRC-16, loops, branching, and event IRQs.
2. **Post-Fabrication Reprogrammability (`spi_slave.v`)** — An SPI Mode 0 host interface streams new microcode programs into either lane (`0x40`/`0x42`) at runtime, allowing the fabricated chip to speak protocols never planned at tapeout.
3. **2-Stage Sequential Trigger & Glitch Injector (`trigger_engine.v`)** — Protocol-agnostic hardware trigger watching `uio_in[7:0]` (or `uio_out[7:0]` in loopback mode) every cycle (value/mask stage 0 → value/mask + edge stage 1). Can cross-trigger either lane, inject a `1–255`-cycle glitch pulse (`20 ns` resolution) onto Lane 0, or freeze capture after a configurable holdoff.
4. **64-Entry × 24-Bit RLE Logic Analyzer (`rle_capture.v`)** — Compresses bus transitions into `{pins[7:0], run_len[15:0]}` words (up to `65,535` cycles ≈ `1.31 ms` per entry at `50 MHz`) with overflow detection and streaming readout (`0x50`–`0x52`).
5. **32-Bit Event Timestamping** — Latches a free-running cycle counter on `EVENT_IRQ` (`0x20`–`0x23`) for deterministic latency/jitter measurement.

### Example Protocol Programs (`tools/chronowire_asm.py`)
All protocols run as software microcode on the exact same silicon:
- **UART TX / RX** (8N1, loopback verified with `0xA5` in `test/test.py`)
- **SPI Master** (Mode 0 data-shift template)
- **I2C Write** (open-drain config via `CONFIG od_mask` + START/STOP framing)
- **Low-Speed USB TX (`~1.515 Mbps`)** (hardware NRZI encoding via `codec_mode = 1` at `33` clocks/bit @ `50 MHz`)

### Sign-Off Summary
Hardened with LibreLane on **IHP SG13CMOS5L (`1.225 mm²`)**: **`59.59 MHz` slow-corner Fmax** (`95.03 MHz` typical), **`28.46 mW`** total power (`1.20 V, 25 °C`), **`0` DRC / LVS / antenna errors**, and **10 / 10 Tiny Tapeout precheck checks passed**.

## How to test

1. **SPI Bring-Up:** Read `0x09` (`ID`) → expect `0xC7`. Assert `ui_in[7]` (`mode_loopback`) and verify `0x02` (`STATUS2`) bit `[5]` = `1`.
2. **Load & Run Protocols:** Run `tools/chronowire_asm.py` to generate 16-bit program words, stream them into `0x40` (`L0_PROG`) and `0x42` (`L1_PROG`), push payload bytes to `0x60` (`L0_FIFO`), and pulse `0x00` (`CTRL[1:0]`).
3. **Trigger & Capture:** Configure `0x10`–`0x17`, arm with `TRIG_CTRL[1]`, and stream `{pins, run_hi, run_lo}` from `0x50`, `0x51`, `0x52` (auto-pop).

## External hardware

Any SPI host microcontroller (RP2040/Pico, ESP32, etc.) to load programs and read captures, or a logic analyzer on `uio[7:0]` to observe live waveforms.

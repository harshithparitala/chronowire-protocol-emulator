<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

**ChronoWire** is a dual-lane, deadline-scheduled programmable protocol emulator ASIC built for the Tiny Tapeout / Jane Street Protocol Emulator Competition (IHP 130 nm CMOS5L, 8×4 tiles, 50 MHz target clock).

Instead of relying on manual cycle-counting loops in software, each lane pairs a compact 16-bit instruction set with a hardware deadline scheduler, shift/FIFO engine, open-drain pin control (`uio_oe`), bypassable line-coding assists (NRZI, Manchester, bit-stuffing), and a runtime-configurable CRC/LFSR. Fixed-slot shared SRAM arbitration guarantees zero timing interference between the two lanes, and an on-chip Run-Length Encoded (RLE) edge-capture buffer timestamps transitions on `uio[7:0]` for loopback, sniffing, and replay.

* **Current status (Day 1 bring-up):** Top-level pinout, reset handling (`rst_n`), safe high-Z default on `uio[7:0]`, and heartbeat divider are in place to validate the CMOS5L flow before integrating the SPI loader, dual lane engines, SRAM macros, and RLE capture unit.

## How to test

Run the Cocotb testbench from the `test/` directory:

```bash
cd test
make -B

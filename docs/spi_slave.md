# `src/spi_slave.v` — Host SPI Control & Program Loader (Mode 0)

`spi_slave` provides ChronoWire's single-clock-domain **SPI Mode 0 (`CPOL=0, CPHA=0`)** host interface. It bridges an external microcontroller (e.g., RP2040, ESP32) to the internal 7-bit register and streaming bus (`0x00–0x7F`), enabling **post-fabrication program loading**, trigger configuration, FIFO streaming, and RLE capture readout—all synchronized cleanly to the `50 MHz` system clock with no separate clock domain.

---

## Block Diagram

```mermaid
flowchart LR
    subgraph EXT["External SPI Pins (ui_in[2:0] / uo_out[0])"]
        SCK["spi_sck"]
        MOSI["spi_mosi"]
        CSN["spi_cs_n"]
        MISO["spi_miso"]
    end

    subgraph SYNC["Clock-Domain Synchronizers (50 MHz)"]
        S1["3-FF Edge Detector\nsck_sync[2:0]\n→ sck_rise, sck_fall"]
        S2["2-FF Sync\ncs_n_sync[1:0] → cs_n_s"]
        S3["2-FF Sync\nmosi_sync[1:0] → mosi_s"]
    end

    subgraph PROTO["SPI Framing & Address Control"]
        RX["RX Shifter\nrx_shift[6:0] + mosi_s\nbit_cnt[2:0]"]
        CMD["Command / Addr Regs\nin_cmd, rw_flag\ncmd_addr[6:0]\nis_stream_addr = cmd_addr[6]"]
        TX["TX Shifter\ntx_shift[7:0]\nrd_pending"]
    end

    subgraph BUS["Internal Register / Stream Bus"]
        OUT["bus_wr_en, bus_rd_en\nbus_addr[6:0], bus_wdata[7:0]"]
        IN["bus_rdata[7:0]"]
    end

    SCK --> S1
    CSN --> S2
    MOSI --> S3
    S1 --> RX
    S1 --> TX
    S2 --> CMD
    S3 --> RX
    RX --> CMD
    CMD --> OUT
    RX --> OUT
    IN --> TX
    TX --> MISO
```

---

## Port Reference

| Port | Dir | Width | Description |
|---|---|---:|---|
| `clk` | in | `1` | `50 MHz` system clock |
| `rst_n` | in | `1` | Active-low synchronous reset |
| `spi_sck` | in | `1` | External SPI clock (`ui_in[0]`) |
| `spi_mosi` | in | `1` | External SPI master-out, slave-in (`ui_in[1]`) |
| `spi_cs_n` | in | `1` | Active-low chip select (`ui_in[2]`) |
| `spi_miso` | out | `1` | Slave-out, master-in (`uo_out[0]`; driven `0` when deselected) |
| `bus_wr_en` | out | `1` | Single-cycle internal write strobe |
| `bus_rd_en` | out | `1` | Single-cycle internal read strobe |
| `bus_addr` | out | `7` | Internal CSR / streaming address (`0x00–0x7F`) |
| `bus_wdata` | out | `8` | Write data byte latched on `bit_cnt == 7` |
| `bus_rdata` | in | `8` | Read data byte returned from `project.v` mux |

---

## Transaction Protocol

```mermaid
sequenceDiagram
    participant H as Host MCU
    participant S as spi_slave
    participant B as Internal Bus
    Note over H,S: CS_N goes LOW (in_cmd = 1)
    H->>S: Byte 0: [7]=R/W (1=W, 0=R), [6:0]=addr
    alt Read (R/W = 0)
        S->>B: Pulse bus_rd_en @ cmd_addr
        B-->>S: Latch bus_rdata → tx_shift (1 cycle later)
        H->>S: Byte 1..N (dummy 0x00)
        S-->>H: Shift out tx_shift on sck_fall
    else Write (R/W = 1)
        H->>S: Byte 1..N (payload)
        S->>B: Pulse bus_wr_en + bus_wdata @ cmd_addr
    end
    Note over H,S: 0x00–0x3F auto-increments; 0x40–0x7F holds addr
```

---

## Key Design Decisions

1. **Single-Clock-Domain Synchronization:** Eliminates multi-clock timing constraints and metastability risks. With 3-FF `sck_sync`, the host SPI clock safely runs well below `clk / 6` (up to `~6–8 MHz` at `50 MHz`).
2. **CSR Auto-Increment vs. Streaming Windows (`is_stream_addr = cmd_addr[6]`):**
   - `0x00–0x3F` (CSRs, trigger config, timestamp): `cmd_addr` increments after every byte for compact multi-register setup.
   - `0x40–0x7F` (`L0_PROG`, `L1_PROG`, `RLE_DATA`, `L0/L1_FIFO`): address stays fixed so a single SPI burst can stream an entire protocol program or FIFO payload.
3. **1-Cycle Read Pipeline (`rd_pending`):** Asserting `bus_rd_en` on the 8th `sck_rise` and latching `bus_rdata` one clock later guarantees valid data in `tx_shift` well before the next `sck_fall`.
4. **Lint Cleanliness:** `rx_shift` is sized `[6:0]` (not `[7:0]`), leaving zero unused flip-flop bits (`0` Verilator `UNUSEDSIGNAL` warnings).

---

## Project Objectives Cross-Check

| Objective | Status | Notes |
|---|---|---|
| Post-fabrication reprogrammability | **Pass** | Streams arbitrary 16-bit microcode into `0x40`/`0x42` with minimal pin overhead (`3` in, `1` out). |
| Reliable external host bring-up | **Pass** | 2-FF/3-FF synchronizers + `0x09` magic ID (`0xC7`) verified in simulation. |
| Clean synthesis & single clock domain | **Pass** | Purely synchronous to `50 MHz` `clk`; `0` CDC issues, `0` latches. |

###  Note 
- **Trailing prefetch on multi-byte reads:** In read mode (`rw_flag == 0`), completing the 8th bit of a data byte automatically pulses `bus_rd_en` for the next byte in case the host keeps clocking a burst. For single-byte reads of auto-popping addresses (`0x52 RLE_RUN_LO`, `0x60/0x61 RX_FIFO`), keep that in mind when draining multiple consecutive entries (use a continuous burst read or check `empty` before each read).

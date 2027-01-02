# `src/trigger_engine.v` — 2-Stage Sequential Hardware Trigger & Glitch Injector

`trigger_engine` is ChronoWire's **protocol-agnostic, closed-loop event responder**. It monitors the 8-bit protocol bus (`uio_in`, or `uio_out` in loopback mode) every `20 ns` (`50 MHz`) and, upon matching a programmable two-stage pattern/mask/edge sequence, responds deterministically in hardware with zero host/SPI latency: starting Lane 0/1, injecting a cycle-accurate fault/glitch pulse, and/or freezing the RLE logic analyzer after a configurable post-trigger holdoff.

---

## Block Diagram

```mermaid
flowchart LR
    subgraph IN["Live Bus & Configuration"]
        SI["sample_in[7:0]\n(uio_in / uio_out)"]
        EN["en, arm"]
        S0["s0_val[7:0], s0_mask[7:0]"]
        S1["s1_val[7:0], s1_mask[7:0]\nedge_mask[7:0], edge_pol"]
        ACT["cfg_action[2:0]\ncfg_glitch_len[7:0]\ncfg_glitch_pin[1:0]\ncfg_holdoff[7:0]"]
    end

    subgraph TE["trigger_engine"]
        EDGE["Edge Detector\nprev_sample[7:0]\nedge_rise / edge_fall"]
        M0["Stage 0 Matcher\n(sample & s0_mask)\n== (s0_val & s0_mask)"]
        M1["Stage 1 Matcher\nPattern + Optional\nEdge Match"]
        FSM["4-State Trigger FSM\n(IDLE / WAIT_S0 /\nWAIT_S1 / FIRED)"]
        GL["Glitch Pulse Timer\nglitch_cnt[7:0]\n→ One-Hot Mask[3:0]"]
        HO["Post-Trigger Holdoff\nholdoff_cnt[7:0]\nholdoff_active"]
    end

    subgraph OUT["Deterministic Hardware Actions"]
        TF["trig_fired"]
        TL["trig_start_l0,\ntrig_start_l1"]
        CF["cap_freeze → rle_capture"]
        GM["glitch_active,\nglitch_out_mask[3:0] → XOR L0"]
        DB["state_dbg[1:0] (@ 0x18)"]
    end

    SI --> EDGE
    SI --> M0
    SI --> M1
    EDGE --> M1
    S0 --> M0
    S1 --> M1
    EN --> FSM
    M0 --> FSM
    M1 --> FSM
    ACT --> FSM
    FSM --> TF
    FSM --> TL
    FSM --> GL
    FSM --> HO
    GL --> GM
    HO --> CF
    FSM --> DB
```

---

## Trigger FSM

```mermaid
stateDiagram-v2
    [*] --> ST_IDLE
    ST_IDLE --> ST_WAIT_S0 : en && arm
    ST_WAIT_S0 --> ST_WAIT_S1 : s0_match
    ST_WAIT_S1 --> ST_FIRED : s1_match\n(fire L0/L1, load glitch & holdoff)
    ST_WAIT_S0 --> ST_IDLE : !en
    ST_WAIT_S1 --> ST_IDLE : !en
    ST_FIRED --> ST_WAIT_S0 : en && arm (re-arm)
    ST_FIRED --> ST_IDLE : !en
```

---

## Port Reference

| Port | Dir | Width | Description |
|---|---|---:|---|
| `clk` | in | `1` | `50 MHz` system clock (`20 ns` period) |
| `rst_n` | in | `1` | Active-low synchronous reset |
| `en` | in | `1` | Trigger enable (`TRIG_CTRL[0]`; low clears state, glitch, and `cap_freeze`) |
| `arm` | in | `1` | Single-cycle arm/re-arm pulse (`TRIG_CTRL[1]`) |
| `sample_in` | in | `8` | Live 8-bit bus sample (`mode_loopback ? uio_out : uio_in`) |
| `s0_val`, `s0_mask` | in | `8`, `8` | Stage 0 match value and don't-care bitmask (`0x11`, `0x12`) |
| `s1_val`, `s1_mask` | in | `8`, `8` | Stage 1 match value and don't-care bitmask (`0x13`, `0x14`) |
| `edge_mask`, `edge_pol` | in | `8`, `1` | Stage 1 edge requirement (`0x00` disables; `1`=rising, `0`=falling) |
| `cfg_action` | in | `3` | `[0]`=start L0, `[1]`=start L1, `[2]`=freeze RLE after holdoff |
| `cfg_glitch_len` | in | `8` | Glitch pulse width in clocks (`0`=off, `1–255` × `20 ns` = up to `5.1 µs`) |
| `cfg_glitch_pin` | in | `2` | Target Lane 0 pin (`0..3`) for one-hot `glitch_out_mask` |
| `cfg_holdoff` | in | `8` | Post-trigger clocks before asserting `cap_freeze` |
| `trig_fired` | out | `1` | Single-cycle strobe on Stage 1 match |
| `trig_start_l0`, `trig_start_l1` | out | `1`, `1` | Single-cycle cross-start pulses wired into `u_lane0`/`u_lane1` |
| `cap_freeze` | out | `1` | Sticky freeze flag wired into `rle_capture.freeze` |
| `glitch_active` | out | `1` | High while `glitch_cnt != 0` |
| `glitch_out_mask` | out | `4` | One-hot pin-inversion mask (`l0_pin_out ^ glitch_out_mask` in `project.v`) |
| `state_dbg` | out | `2` | Current FSM state (`0=IDLE, 1=WAIT_S0, 2=WAIT_S1, 3=FIRED`) |

---

## Key Internal Mechanisms

1. **Sequential 2-Stage Matching (`ST_WAIT_S0 → ST_WAIT_S1`):**
   - Prevents false triggers on idle lines: e.g., in the UART loopback test, Stage 0 waits for idle-high (`s0_val=0x01, s0_mask=0x01`) and Stage 1 waits for the start bit low (`s1_val=0x00, s1_mask=0x01`).
   - Adding `edge_mask != 8'h00` requires an explicit rising (`edge_pol=1`) or falling (`edge_pol=0`) transition on at least one masked bit during Stage 1.
2. **Cycle-Accurate Glitch Injection (`glitch_cnt`):**
   - Loads `cfg_glitch_len` on match and asserts `4'b0001 << cfg_glitch_pin` for exactly `cfg_glitch_len` cycles (`20 ns` steps) before returning to `4'b0000`.
3. **Post-Trigger Capture Window (`holdoff_cnt`):**
   - When `cfg_action[2] == 1`, waits `cfg_holdoff` cycles after triggering before asserting sticky `cap_freeze`, preserving both pre-trigger and post-trigger activity in `rle_capture`.
4. **Compact Footprint:** Only `47` flip-flops total (`state`, `prev_sample`, `glitch_cnt`, `holdoff_cnt`, `holdoff_active`, and output registers).

---

## Project Objectives Cross-Check

| Objective | Status | Notes |
|---|---|---|
| Protocol-agnostic hardware primitive | **Pass** | Operates solely on masked 8-bit pin values and edges; zero protocol logic hardcoded. |
| Deterministic closed-loop response | **Pass** | Single-cycle hardware dispatch into `lane_core` start, glitch XOR, and `rle_capture` freeze. |
| Verified in simulation & waveform | **Pass** | Surfer waveform shows `state` stepping `0 → 1 → 3 (ST_FIRED)` and freezing `rle_capture` after holdoff. |
| Clean lint & synthesis (Verilator 5.054 / Yosys 0.72) | **Pass** | Fully synchronous, explicit widths, zero warnings or inferred latches. |

### Timing Note
- **Holdoff latency:** Because `holdoff_active` is latched on the match cycle and `cap_freeze` asserts when `holdoff_cnt == 0`, `cap_freeze` goes high **`cfg_holdoff + 2` clock cycles** after the matching sample.

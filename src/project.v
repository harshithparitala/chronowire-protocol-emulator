/*
 * ChronoWire: Deadline-Scheduled, Dual-Lane Programmable Protocol Emulator ASIC
 * Copyright (c) 2027 Harshith Paritala
 * SPDX-License-Identifier: Apache-2.0
 *
 * Host SPI Register / Streaming Map (Mode 0, byte 0: [7]=1 write / 0 read, [6:0]=addr):
 *   0x00       CTRL           [0]=L0 start, [1]=L1 start, [2]=L0 stop, [3]=L1 stop,
 *                             [4]=RLE enable, [5]=RLE clear, [6]=reset load ptrs
 *   0x01       STATUS         [0]=L0 active, [1]=L1 active, [2]=L0 halted, [3]=L1 halted,
 *                             [4]=RLE empty, [5]=RLE full, [6]=L0 tx_full, [7]=L1 tx_full
 *   0x02       STATUS2        [0]=L0 rx_empty, [1]=L1 rx_empty, [2]=L0 err, [3]=L1 err,
 *                             [4]=RLE overflow, [5]=loopback_en
 *   0x03..0x04 L0_PC / L1_PC  Current lane PC (read-only)
 *   0x05..0x08 L0/L1 CRC      Lane 0 & Lane 1 CRC-16 (L/H bytes, read-only)
 *   0x09       ID             Magic ID byte (0xC7)
 *   0x10       TRIG_CTRL      [0]=en, [1]=arm pulse, [2]=edge_pol, [3]=act_start_l0,
 *                             [4]=act_start_l1, [5]=act_freeze_rle, [7:6]=glitch_pin
 *   0x11..0x12 TRIG_S0        Stage 0 match value (0x11) / mask (0x12)
 *   0x13..0x14 TRIG_S1        Stage 1 match value (0x13) / mask (0x14)
 *   0x15       TRIG_EDGE_MASK Stage 1 edge mask (0x00 = ignore edges)
 *   0x16       TRIG_GLITCH    Glitch pulse length in clocks (0=off, 1..255 @ 20 ns)
 *   0x17       TRIG_HOLDOFF   Post-trigger clocks before RLE freeze
 *   0x18       TRIG_STATUS    [1:0]=state, [2]=cap_freeze, [3]=glitch_active, [7:4]=rle_cnt[6:3]
 *   0x20..0x23 EV_TS          32-bit cycle timestamp latched on EVENT_IRQ (LE bytes)
 *   0x40       L0_PROG        Stream Lane 0 16-bit instructions (hi, lo; auto-inc, 128 deep)
 *   0x42       L1_PROG        Stream Lane 1 16-bit instructions (hi, lo; auto-inc, 128 deep)
 *   0x50..0x52 RLE_DATA       0x50=pins[7:0], 0x51=run[15:8], 0x52=run[7:0] (+ auto-pop)
 *   0x60..0x61 L0/L1 FIFO     Write pushes TX FIFO; read pops RX FIFO
 */

`default_nettype none

module tt_um_harshithparitala_chronowire (
    input  wire [7:0] ui_in,    // Dedicated inputs (host SPI + triggers)
    output wire [7:0] uo_out,   // Dedicated outputs (SPI MISO + status/IRQ)
    input  wire [7:0] uio_in,   // IOs: Input path (PROTO_P0..P7)
    output wire [7:0] uio_out,  // IOs: Output path (PROTO_P0..P7)
    output wire [7:0] uio_oe,   // IOs: Enable path (0=input/Hi-Z, 1=output)
    input  wire       ena,      // always 1 when powered
    input  wire       clk,      // 50 MHz system clock
    input  wire       rst_n     // active-low reset
);

  // Input aliases
  wire spi_sck       = ui_in[0];
  wire spi_mosi      = ui_in[1];
  wire spi_cs_n      = ui_in[2];
  wire lane0_trig    = ui_in[3];
  wire lane1_trig    = ui_in[4];
  wire cap_trig      = ui_in[5];
  wire sys_start     = ui_in[6];
  wire mode_loopback = ui_in[7];

  // Host SPI control bus
  wire       bus_wr_en;
  wire       bus_rd_en;
  wire [6:0] bus_addr;
  wire [7:0] bus_wdata;
  reg  [7:0] bus_rdata;
  wire       spi_miso;

  spi_slave u_spi (
      .clk      (clk),
      .rst_n    (rst_n),
      .spi_sck  (spi_sck),
      .spi_mosi (spi_mosi),
      .spi_cs_n (spi_cs_n),
      .spi_miso (spi_miso),
      .bus_wr_en(bus_wr_en),
      .bus_rd_en(bus_rd_en),
      .bus_addr (bus_addr),
      .bus_wdata(bus_wdata),
      .bus_rdata(bus_rdata)
  );

  // Fixed-slot alternating fetch arbiter (even cycle = Lane 0, odd cycle = Lane 1)
  reg slot_sel;
  always @(posedge clk) begin
    if (!rst_n) slot_sel <= 1'b0;
    else        slot_sel <= ~slot_sel;
  end
  wire l0_grant = ~slot_sel;
  wire l1_grant =  slot_sel;

  // Dual-bank 128 x 16-bit program memory (256 instructions total)
  reg [15:0] l0_imem [0:127];
  reg [15:0] l1_imem [0:127];
  reg [6:0]  l0_ld_ptr, l1_ld_ptr;
  reg        l0_ld_hi,  l1_ld_hi;
  reg [7:0]  l0_hi_buf, l1_hi_buf;

  // Control & trigger CSR registers
  reg       l0_start_p, l1_start_p;
  reg       l0_stop_r,  l1_stop_r;
  reg       rle_en_r,   rle_clr_p;

  reg       trig_en_r, trig_arm_p, trig_edge_pol_r;
  reg [2:0] trig_act_r;
  reg [1:0] trig_gpin_r;
  reg [7:0] trig_s0_val, trig_s0_mask;
  reg [7:0] trig_s1_val, trig_s1_mask;
  reg [7:0] trig_edge_mask;
  reg [7:0] trig_glitch_len;
  reg [7:0] trig_holdoff;

  // Free-running 32-bit cycle counter + latched EVENT_IRQ timestamp
  reg [31:0] ts_cnt;
  reg [31:0] ev_ts;

  // Lane signals
  wire [7:0]  l0_pc, l1_pc;
  wire [7:0]  l0_dbg_pc, l1_dbg_pc;
  wire [15:0] l0_rdata = l0_imem[l0_pc[6:0]];
  wire [15:0] l1_rdata = l1_imem[l1_pc[6:0]];

  wire l0_active, l1_active, l0_halted, l1_halted;
  wire l0_err, l1_err;
  wire l0_xtrig, l1_xtrig;
  wire l0_ev_v, l1_ev_v;
  wire [3:0]  l0_ev_id, l1_ev_id;
  wire [6:0]  l0_ev_tag, l1_ev_tag;
  wire [15:0] l0_crc, l1_crc;

  wire l0_tx_full, l0_tx_empty, l0_rx_full, l0_rx_empty;
  wire l1_tx_full, l1_tx_empty, l1_rx_full, l1_rx_empty;
  wire [7:0] l0_rx_rdata, l1_rx_rdata;

  wire l0_tx_push = bus_wr_en && (bus_addr == 7'h60);
  wire l1_tx_push = bus_wr_en && (bus_addr == 7'h61);
  wire l0_rx_pop  = bus_rd_en && (bus_addr == 7'h60);
  wire l1_rx_pop  = bus_rd_en && (bus_addr == 7'h61);

  // Trigger engine outputs
  wire       trig_fired;
  wire       trig_start_l0, trig_start_l1;
  wire       cap_freeze;
  wire       glitch_active;
  wire [3:0] glitch_out_mask;
  wire [1:0] trig_state_dbg;

  // Lane I/O + optional internal loopback + cycle-accurate glitch injection on Lane 0
  wire [3:0] l0_pin_out, l0_pin_oe;
  wire [3:0] l1_pin_out, l1_pin_oe;
  wire [3:0] l0_pin_out_g = l0_pin_out ^ glitch_out_mask;
  wire [3:0] l0_pin_in    = mode_loopback ? l1_pin_out   : uio_in[3:0];
  wire [3:0] l1_pin_in    = mode_loopback ? l0_pin_out_g : uio_in[7:4];

  assign uio_out = {l1_pin_out, l0_pin_out_g};
  assign uio_oe  = {l1_pin_oe,  l0_pin_oe};

  lane_core #(.PC_W(8), .PIN_W(4)) u_lane0 (
      .clk           (clk),
      .rst_n         (rst_n),
      .start         (l0_start_p | sys_start | trig_start_l0),
      .stop          (l0_stop_r),
      .ext_trig      (lane0_trig),
      .cross_trig_in (l1_xtrig),
      .cross_trig_out(l0_xtrig),
      .active        (l0_active),
      .halted        (l0_halted),
      .err_flag      (l0_err),
      .imem_addr     (l0_pc),
      .imem_rdata    (l0_rdata),
      .imem_grant    (l0_grant),
      .tx_push       (l0_tx_push),
      .tx_wdata      (bus_wdata),
      .tx_full       (l0_tx_full),
      .tx_empty      (l0_tx_empty),
      .rx_pop        (l0_rx_pop),
      .rx_rdata      (l0_rx_rdata),
      .rx_full       (l0_rx_full),
      .rx_empty      (l0_rx_empty),
      .pin_in        (l0_pin_in),
      .pin_out       (l0_pin_out),
      .pin_oe        (l0_pin_oe),
      .event_valid   (l0_ev_v),
      .event_id      (l0_ev_id),
      .event_tag     (l0_ev_tag),
      .dbg_pc        (l0_dbg_pc),
      .dbg_crc       (l0_crc)
  );

  lane_core #(.PC_W(8), .PIN_W(4)) u_lane1 (
      .clk           (clk),
      .rst_n         (rst_n),
      .start         (l1_start_p | sys_start | trig_start_l1),
      .stop          (l1_stop_r),
      .ext_trig      (lane1_trig),
      .cross_trig_in (l0_xtrig),
      .cross_trig_out(l1_xtrig),
      .active        (l1_active),
      .halted        (l1_halted),
      .err_flag      (l1_err),
      .imem_addr     (l1_pc),
      .imem_rdata    (l1_rdata),
      .imem_grant    (l1_grant),
      .tx_push       (l1_tx_push),
      .tx_wdata      (bus_wdata),
      .tx_full       (l1_tx_full),
      .tx_empty      (l1_tx_empty),
      .rx_pop        (l1_rx_pop),
      .rx_rdata      (l1_rx_rdata),
      .rx_full       (l1_rx_full),
      .rx_empty      (l1_rx_empty),
      .pin_in        (l1_pin_in),
      .pin_out       (l1_pin_out),
      .pin_oe        (l1_pin_oe),
      .event_valid   (l1_ev_v),
      .event_id      (l1_ev_id),
      .event_tag     (l1_ev_tag),
      .dbg_pc        (l1_dbg_pc),
      .dbg_crc       (l1_crc)
  );

  // Live bus tap (uses uio_out in loopback mode)
  wire [7:0] bus_sample = mode_loopback ? uio_out : uio_in;

  trigger_engine u_trig (
      .clk            (clk),
      .rst_n          (rst_n),
      .en             (trig_en_r),
      .arm            (trig_arm_p),
      .sample_in      (bus_sample),
      .s0_val         (trig_s0_val),
      .s0_mask        (trig_s0_mask),
      .s1_val         (trig_s1_val),
      .s1_mask        (trig_s1_mask),
      .edge_mask      (trig_edge_mask),
      .edge_pol       (trig_edge_pol_r),
      .cfg_action     (trig_act_r),
      .cfg_glitch_len (trig_glitch_len),
      .cfg_glitch_pin (trig_gpin_r),
      .cfg_holdoff    (trig_holdoff),
      .trig_fired     (trig_fired),
      .trig_start_l0  (trig_start_l0),
      .trig_start_l1  (trig_start_l1),
      .cap_freeze     (cap_freeze),
      .glitch_active  (glitch_active),
      .glitch_out_mask(glitch_out_mask),
      .state_dbg      (trig_state_dbg)
  );

  // 64-entry x 24-bit RLE edge-capture buffer
  wire [23:0] rle_rdata;
  wire        rle_empty, rle_full, rle_overflow;
  wire [6:0]  rle_count;
  wire        rle_pop = bus_rd_en && (bus_addr == 7'h52);

  rle_capture u_rle (
      .clk      (clk),
      .rst_n    (rst_n),
      .en       (rle_en_r | cap_trig),
      .freeze   (cap_freeze),
      .clr      (rle_clr_p),
      .sample_in(bus_sample),
      .rd_pop   (rle_pop),
      .rd_data  (rle_rdata),
      .empty    (rle_empty),
      .full     (rle_full),
      .overflow (rle_overflow),
      .count    (rle_count)
  );

  // CSR writes, program loader, and timestamping
  always @(posedge clk) begin
    if (!rst_n) begin
      l0_start_p      <= 1'b0;
      l1_start_p      <= 1'b0;
      l0_stop_r       <= 1'b0;
      l1_stop_r       <= 1'b0;
      rle_en_r        <= 1'b0;
      rle_clr_p       <= 1'b0;
      l0_ld_ptr       <= 7'd0;
      l1_ld_ptr       <= 7'd0;
      l0_ld_hi        <= 1'b1;
      l1_ld_hi        <= 1'b1;
      l0_hi_buf       <= 8'h00;
      l1_hi_buf       <= 8'h00;
      trig_en_r       <= 1'b0;
      trig_arm_p      <= 1'b0;
      trig_edge_pol_r <= 1'b1;
      trig_act_r      <= 3'b000;
      trig_gpin_r     <= 2'd0;
      trig_s0_val     <= 8'h00;
      trig_s0_mask    <= 8'h00;
      trig_s1_val     <= 8'h00;
      trig_s1_mask    <= 8'h00;
      trig_edge_mask  <= 8'h00;
      trig_glitch_len <= 8'd0;
      trig_holdoff    <= 8'd0;
      ts_cnt          <= 32'd0;
      ev_ts           <= 32'd0;
    end else begin
      l0_start_p <= 1'b0;
      l1_start_p <= 1'b0;
      rle_clr_p  <= 1'b0;
      trig_arm_p <= 1'b0;
      ts_cnt     <= ts_cnt + 32'd1;

      if (l0_ev_v || l1_ev_v) begin
        ev_ts <= ts_cnt;
      end

      if (bus_wr_en) begin
        case (bus_addr)
          7'h00: begin
            l0_start_p <= bus_wdata[0];
            l1_start_p <= bus_wdata[1];
            l0_stop_r  <= bus_wdata[2];
            l1_stop_r  <= bus_wdata[3];
            rle_en_r   <= bus_wdata[4];
            rle_clr_p  <= bus_wdata[5];
            if (bus_wdata[6]) begin
              l0_ld_ptr <= 7'd0;
              l1_ld_ptr <= 7'd0;
              l0_ld_hi  <= 1'b1;
              l1_ld_hi  <= 1'b1;
            end
          end

          7'h10: begin
            trig_en_r       <= bus_wdata[0];
            trig_arm_p      <= bus_wdata[1];
            trig_edge_pol_r <= bus_wdata[2];
            trig_act_r      <= bus_wdata[5:3];
            trig_gpin_r     <= bus_wdata[7:6];
          end
          7'h11: trig_s0_val     <= bus_wdata;
          7'h12: trig_s0_mask    <= bus_wdata;
          7'h13: trig_s1_val     <= bus_wdata;
          7'h14: trig_s1_mask    <= bus_wdata;
          7'h15: trig_edge_mask  <= bus_wdata;
          7'h16: trig_glitch_len <= bus_wdata;
          7'h17: trig_holdoff    <= bus_wdata;

          7'h40: begin
            if (l0_ld_hi) begin
              l0_hi_buf <= bus_wdata;
              l0_ld_hi  <= 1'b0;
            end else begin
              l0_imem[l0_ld_ptr] <= {l0_hi_buf, bus_wdata};
              l0_ld_ptr          <= l0_ld_ptr + 7'd1;
              l0_ld_hi           <= 1'b1;
            end
          end

          7'h42: begin
            if (l1_ld_hi) begin
              l1_hi_buf <= bus_wdata;
              l1_ld_hi  <= 1'b0;
            end else begin
              l1_imem[l1_ld_ptr] <= {l1_hi_buf, bus_wdata};
              l1_ld_ptr          <= l1_ld_ptr + 7'd1;
              l1_ld_hi           <= 1'b1;
            end
          end

          default: ;
        endcase
      end
    end
  end

  // Combinational read mux for SPI slave
  always @(*) begin
    case (bus_addr)
      7'h01: bus_rdata = {l1_tx_full, l0_tx_full, rle_full, rle_empty,
                          l1_halted, l0_halted, l1_active, l0_active};
      7'h02: bus_rdata = {2'b00, mode_loopback, rle_overflow,
                          l1_err, l0_err, l1_rx_empty, l0_rx_empty};
      7'h03: bus_rdata = l0_pc;
      7'h04: bus_rdata = l1_pc;
      7'h05: bus_rdata = l0_crc[7:0];
      7'h06: bus_rdata = l0_crc[15:8];
      7'h07: bus_rdata = l1_crc[7:0];
      7'h08: bus_rdata = l1_crc[15:8];
      7'h09: bus_rdata = 8'hC7;
      7'h10: bus_rdata = {trig_gpin_r, trig_act_r, trig_edge_pol_r, 1'b0, trig_en_r};
      7'h11: bus_rdata = trig_s0_val;
      7'h12: bus_rdata = trig_s0_mask;
      7'h13: bus_rdata = trig_s1_val;
      7'h14: bus_rdata = trig_s1_mask;
      7'h15: bus_rdata = trig_edge_mask;
      7'h16: bus_rdata = trig_glitch_len;
      7'h17: bus_rdata = trig_holdoff;
      7'h18: bus_rdata = {rle_count[6:3], glitch_active, cap_freeze, trig_state_dbg};
      7'h20: bus_rdata = ev_ts[7:0];
      7'h21: bus_rdata = ev_ts[15:8];
      7'h22: bus_rdata = ev_ts[23:16];
      7'h23: bus_rdata = ev_ts[31:24];
      7'h50: bus_rdata = rle_rdata[23:16];
      7'h51: bus_rdata = rle_rdata[15:8];
      7'h52: bus_rdata = rle_rdata[7:0];
      7'h60: bus_rdata = l0_rx_rdata;
      7'h61: bus_rdata = l1_rx_rdata;
      default: bus_rdata = 8'h00;
    endcase
  end

  // Heartbeat divider
  reg [23:0] hb_cnt;
  always @(posedge clk) begin
    if (!rst_n) hb_cnt <= 24'd0;
    else        hb_cnt <= hb_cnt + 24'd1;
  end

  assign uo_out = {
      hb_cnt[23],
      l0_err | l1_err | rle_overflow,
      ~rle_empty,
      l1_ev_v,
      l0_ev_v,
      l1_active,
      l0_active,
      spi_miso
  };

  wire _unused = &{
      ena,
      l0_dbg_pc, l1_dbg_pc,
      l0_tx_empty, l0_rx_full,
      l1_tx_empty, l1_rx_full,
      l0_ev_id, l1_ev_id,
      l0_ev_tag, l1_ev_tag,
      trig_fired,
      rle_count[2:0],
      1'b0
  };

endmodule

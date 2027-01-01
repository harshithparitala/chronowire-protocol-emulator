/*
 * ChronoWire: Deadline-Scheduled, Dual-Lane Programmable Protocol Emulator ASIC
 * Copyright (c) 2027 Harshith Paritala
 * SPDX-License-Identifier: Apache-2.0
 *
 * Host SPI Register / Streaming Map (Mode 0, byte 0: [7]=1 write / 0 read, [6:0]=addr):
 *   0x00  CTRL       [0]=L0 start pulse, [1]=L1 start pulse, [2]=L0 stop, [3]=L1 stop,
 *                    [4]=RLE enable, [5]=RLE clear pulse, [6]=reset load ptrs pulse
 *   0x01  STATUS     [0]=L0 active, [1]=L1 active, [2]=L0 halted, [3]=L1 halted,
 *                    [4]=RLE empty, [5]=RLE full, [6]=L0 tx_full, [7]=L1 tx_full
 *   0x02  STATUS2    [0]=L0 rx_empty, [1]=L1 rx_empty, [2]=L0 err, [3]=L1 err,
 *                    [4]=RLE overflow, [5]=loopback_en
 *   0x03  L0_PC      Current Lane 0 PC (read-only)
 *   0x04  L1_PC      Current Lane 1 PC (read-only)
 *   0x05  L0_CRC_L   Lane 0 CRC[7:0] (read-only)
 *   0x06  L0_CRC_H   Lane 0 CRC[15:8] (read-only)
 *   0x07  L1_CRC_L   Lane 1 CRC[7:0] (read-only)
 *   0x08  L1_CRC_H   Lane 1 CRC[15:8] (read-only)
 *   0x09  ID         Magic ID byte (0xC7) for quick SPI bring-up sanity check
 *   0x40  L0_PROG    Stream Lane 0 16-bit instructions (hi byte, then lo byte; auto-inc)
 *   0x42  L1_PROG    Stream Lane 1 16-bit instructions (hi byte, then lo byte; auto-inc)
 *   0x50  RLE_DATA   Stream RLE capture 16-bit words (hi=pins, lo=run_len + auto-pop)
 *   0x60  L0_FIFO    Write pushes L0 TX FIFO; read pops L0 RX FIFO
 *   0x61  L1_FIFO    Write pushes L1 TX FIFO; read pops L1 RX FIFO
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

  // Input aliases (matching info.yaml)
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
  // Guarantees provably zero cross-lane timing interference.
  reg slot_sel;
  always @(posedge clk) begin
    if (!rst_n) slot_sel <= 1'b0;
    else        slot_sel <= ~slot_sel;
  end
  wire l0_grant = ~slot_sel;
  wire l1_grant =  slot_sel;

  // Dual-bank 64 x 16-bit program memory (128 instructions total)
  reg [15:0] l0_imem [0:63];
  reg [15:0] l1_imem [0:63];
  reg [5:0]  l0_ld_ptr, l1_ld_ptr;
  reg        l0_ld_hi,  l1_ld_hi;
  reg [7:0]  l0_hi_buf, l1_hi_buf;

  // Control / strobe registers
  reg l0_start_p, l1_start_p;
  reg l0_stop_r,  l1_stop_r;
  reg rle_en_r,   rle_clr_p;
  reg rle_rd_hi;

  // Lane wires
  wire [7:0] l0_pc, l1_pc;
  wire [7:0] l0_dbg_pc, l1_dbg_pc;
  wire [15:0] l0_rdata = l0_imem[l0_pc[5:0]];
  wire [15:0] l1_rdata = l1_imem[l1_pc[5:0]];

  wire l0_active, l1_active, l0_halted, l1_halted;
  wire l0_err, l1_err;
  wire l0_xtrig, l1_xtrig;
  wire l0_ev_v, l1_ev_v;
  wire [3:0] l0_ev_id, l1_ev_id;
  wire [6:0] l0_ev_tag, l1_ev_tag;
  wire [15:0] l0_crc, l1_crc;

  wire l0_tx_full, l0_tx_empty, l0_rx_full, l0_rx_empty;
  wire l1_tx_full, l1_tx_empty, l1_rx_full, l1_rx_empty;
  wire [7:0] l0_rx_rdata, l1_rx_rdata;

  wire l0_tx_push = bus_wr_en && (bus_addr == 7'h60);
  wire l1_tx_push = bus_wr_en && (bus_addr == 7'h61);
  wire l0_rx_pop  = bus_rd_en && (bus_addr == 7'h60);
  wire l1_rx_pop  = bus_rd_en && (bus_addr == 7'h61);

  // Lane I/O + optional internal loopback (L0 out <-> L1 in)
  wire [3:0] l0_pin_out, l0_pin_oe;
  wire [3:0] l1_pin_out, l1_pin_oe;
  wire [3:0] l0_pin_in = mode_loopback ? l1_pin_out : uio_in[3:0];
  wire [3:0] l1_pin_in = mode_loopback ? l0_pin_out : uio_in[7:4];

  assign uio_out = {l1_pin_out, l0_pin_out};
  assign uio_oe  = {l1_pin_oe,  l0_pin_oe};

  lane_core #(.PC_W(8), .PIN_W(4)) u_lane0 (
      .clk           (clk),
      .rst_n         (rst_n),
      .start         (l0_start_p | sys_start),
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
      .start         (l1_start_p | sys_start),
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

  // RLE edge-capture buffer (sniffs uio_in, or uio_out in loopback mode)
  wire [15:0] rle_rdata;
  wire        rle_empty, rle_full, rle_overflow;
  wire        rle_pop = bus_rd_en && (bus_addr == 7'h50) && !rle_rd_hi;

  rle_capture u_rle (
      .clk      (clk),
      .rst_n    (rst_n),
      .enable   (rle_en_r | cap_trig),
      .clear    (rle_clr_p),
      .sample_in(mode_loopback ? uio_out : uio_in),
      .pop      (rle_pop),
      .rdata    (rle_rdata),
      .empty    (rle_empty),
      .full     (rle_full),
      .overflow (rle_overflow)
  );

  // CSR writes + program streaming loader
  always @(posedge clk) begin
    if (!rst_n) begin
      l0_start_p <= 1'b0;
      l1_start_p <= 1'b0;
      l0_stop_r  <= 1'b0;
      l1_stop_r  <= 1'b0;
      rle_en_r   <= 1'b0;
      rle_clr_p  <= 1'b0;
      l0_ld_ptr  <= 6'd0;
      l1_ld_ptr  <= 6'd0;
      l0_ld_hi   <= 1'b1;
      l1_ld_hi   <= 1'b1;
      l0_hi_buf  <= 8'h00;
      l1_hi_buf  <= 8'h00;
      rle_rd_hi  <= 1'b1;
    end else begin
      l0_start_p <= 1'b0;
      l1_start_p <= 1'b0;
      rle_clr_p  <= 1'b0;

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
              l0_ld_ptr <= 6'd0;
              l1_ld_ptr <= 6'd0;
              l0_ld_hi  <= 1'b1;
              l1_ld_hi  <= 1'b1;
              rle_rd_hi <= 1'b1;
            end
          end

          7'h40: begin
            if (l0_ld_hi) begin
              l0_hi_buf <= bus_wdata;
              l0_ld_hi  <= 1'b0;
            end else begin
              l0_imem[l0_ld_ptr] <= {l0_hi_buf, bus_wdata};
              l0_ld_ptr          <= l0_ld_ptr + 6'd1;
              l0_ld_hi           <= 1'b1;
            end
          end

          7'h42: begin
            if (l1_ld_hi) begin
              l1_hi_buf <= bus_wdata;
              l1_ld_hi  <= 1'b0;
            end else begin
              l1_imem[l1_ld_ptr] <= {l1_hi_buf, bus_wdata};
              l1_ld_ptr          <= l1_ld_ptr + 6'd1;
              l1_ld_hi           <= 1'b1;
            end
          end

          default: ;
        endcase
      end

      if (bus_rd_en && bus_addr == 7'h50) begin
        rle_rd_hi <= ~rle_rd_hi;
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
      7'h09: bus_rdata = 8'hC7; // ChronoWire Magic ID
      7'h50: bus_rdata = rle_rd_hi ? rle_rdata[15:8] : rle_rdata[7:0];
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
      1'b0
  };

endmodule

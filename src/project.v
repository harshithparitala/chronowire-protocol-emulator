/*
 * ChronoWire: Deadline-Scheduled, Dual-Lane Programmable Protocol Emulator ASIC
 * Copyright (c) 2027 Harshith Paritala
 * SPDX-License-Identifier: Apache-2.0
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

  // Named input aliases (matching info.yaml)
  wire spi_sck       = ui_in[0];
  wire spi_mosi      = ui_in[1];
  wire spi_cs_n      = ui_in[2];
  wire lane0_trig    = ui_in[3];
  wire lane1_trig    = ui_in[4];
  wire cap_trig      = ui_in[5];
  wire sys_start     = ui_in[6];
  wire mode_loopback = ui_in[7];

  // Day 1 smoke-test sequential logic (heartbeat divider)
  reg [23:0] hb_cnt;
  always @(posedge clk) begin
    if (!rst_n) begin
      hb_cnt <= 24'd0;
    end else begin
      hb_cnt <= hb_cnt + 24'd1;
    end
  end

  // Placeholder status/control outputs (replaced as submodules land)
  wire spi_miso     = 1'b0;
  wire lane0_active = 1'b0;
  wire lane1_active = 1'b0;
  wire lane0_irq    = 1'b0;
  wire lane1_irq    = 1'b0;
  wire cap_ready    = 1'b0;
  wire err_flag     = 1'b0;
  wire heartbeat    = hb_cnt[23];

  assign uo_out = {
      heartbeat,
      err_flag,
      cap_ready,
      lane1_irq,
      lane0_irq,
      lane1_active,
      lane0_active,
      spi_miso
  };

  // Safe default: all protocol IOs tri-stated (high-Z) on power-up/reset
  assign uio_out = 8'h00;
  assign uio_oe  = 8'h00;

  // Prevent unused-signal lint warnings during Day 1 bring-up
  wire _unused = &{
      ena,
      spi_sck, spi_mosi, spi_cs_n,
      lane0_trig, lane1_trig, cap_trig,
      sys_start, mode_loopback,
      uio_in,
      1'b0
  };

endmodule

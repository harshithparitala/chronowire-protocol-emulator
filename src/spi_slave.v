/*
 * ChronoWire Host SPI Control & Program Loader (Mode 0, single clk domain)
 * Copyright (c) 2027 Harshith Paritala
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module spi_slave (
    input  wire       clk,       // 50 MHz system clock
    input  wire       rst_n,     // active-low synchronous reset

    // External SPI pins (synchronized internally)
    input  wire       spi_sck,
    input  wire       spi_mosi,
    input  wire       spi_cs_n,
    output reg        spi_miso,

    // Internal register / streaming bus
    output reg        bus_wr_en,
    output reg        bus_rd_en,
    output reg  [6:0] bus_addr,
    output reg  [7:0] bus_wdata,
    input  wire [7:0] bus_rdata
);

  // Synchronizers (2-FF for CS/MOSI, 3-FF for SCK edge detection)
  reg [2:0] sck_sync;
  reg [1:0] cs_n_sync;
  reg [1:0] mosi_sync;

  wire sck_rise = (sck_sync[2:1] == 2'b01);
  wire sck_fall = (sck_sync[2:1] == 2'b10);
  wire cs_n_s   = cs_n_sync[1];
  wire mosi_s   = mosi_sync[1];

  // Protocol state
  reg [2:0] bit_cnt;
  reg [6:0] rx_shift;
  reg [7:0] tx_shift;
  reg       in_cmd;
  reg       rw_flag;
  reg [6:0] cmd_addr;
  reg       rd_pending;

  wire [7:0] rx_byte = {rx_shift, mosi_s};

  // Auto-increment CSR space (0x00..0x3F); hold address for streaming windows (0x40..0x7F)
  wire is_stream_addr = cmd_addr[6];

  always @(posedge clk) begin
    if (!rst_n) begin
      sck_sync   <= 3'b000;
      cs_n_sync  <= 2'b11;
      mosi_sync  <= 2'b00;
      bit_cnt    <= 3'd0;
      rx_shift   <= 7'h00;
      tx_shift   <= 8'h00;
      in_cmd     <= 1'b1;
      rw_flag    <= 1'b0;
      cmd_addr   <= 7'd0;
      rd_pending <= 1'b0;
      spi_miso   <= 1'b0;
      bus_wr_en  <= 1'b0;
      bus_rd_en  <= 1'b0;
      bus_addr   <= 7'd0;
      bus_wdata  <= 8'h00;
    end else begin
      // Shift input synchronizers every cycle
      sck_sync  <= {sck_sync[1:0], spi_sck};
      cs_n_sync <= {cs_n_sync[0], spi_cs_n};
      mosi_sync <= {mosi_sync[0], spi_mosi};

      // Default single-cycle strobes
      bus_wr_en <= 1'b0;
      bus_rd_en <= 1'b0;

      // Latch read data one cycle after bus_rd_en pulse (ready well before SCK fall)
      if (rd_pending) begin
        tx_shift   <= bus_rdata;
        rd_pending <= 1'b0;
      end

      if (cs_n_s) begin
        // Idle / deselected: reset transaction framing
        bit_cnt    <= 3'd0;
        in_cmd     <= 1'b1;
        rd_pending <= 1'b0;
        spi_miso   <= 1'b0;
      end else begin
        // Sample MOSI on rising edge of SCK (SPI Mode 0)
        if (sck_rise) begin
          rx_shift <= rx_byte[6:0];
          if (bit_cnt == 3'd7) begin
            bit_cnt <= 3'd0;
            if (in_cmd) begin
              rw_flag  <= rx_byte[7];
              cmd_addr <= rx_byte[6:0];
              in_cmd   <= 1'b0;
              if (!rx_byte[7]) begin
                bus_addr   <= rx_byte[6:0];
                bus_rd_en  <= 1'b1;
                rd_pending <= 1'b1;
              end
            end else begin
              if (rw_flag) begin
                bus_addr  <= cmd_addr;
                bus_wdata <= rx_byte;
                bus_wr_en <= 1'b1;
              end else begin
                bus_addr   <= is_stream_addr ? cmd_addr : (cmd_addr + 7'd1);
                bus_rd_en  <= 1'b1;
                rd_pending <= 1'b1;
              end
              if (!is_stream_addr) begin
                cmd_addr <= cmd_addr + 7'd1;
              end
            end
          end else begin
            bit_cnt <= bit_cnt + 3'd1;
          end
        end

        // Update MISO on falling edge of SCK
        if (sck_fall && !in_cmd) begin
          spi_miso <= tx_shift[7];
          tx_shift <= {tx_shift[6:0], 1'b0};
        end
      end
    end
  end

endmodule

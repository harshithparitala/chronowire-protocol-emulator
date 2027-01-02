/*
 * ChronoWire RLE Edge-Capture Ring Buffer (64 x 24-bit: {pins[7:0], run[15:0]})
 * Copyright (c) 2027 Harshith Paritala
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module rle_capture (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        en,
    input  wire        freeze,
    input  wire        clr,
    input  wire [7:0]  sample_in,
    input  wire        rd_pop,
    output wire [23:0] rd_data,
    output wire        empty,
    output wire        full,
    output reg         overflow,
    output wire [6:0]  count
);

  reg [23:0] mem [0:63];
  reg [5:0]  wr_ptr;
  reg [5:0]  rd_ptr;
  reg [6:0]  used;

  reg [7:0]  cur_sample;
  reg [15:0] cur_run;
  reg        have_cur;

  assign empty   = (used == 7'd0);
  assign full    = (used == 7'd64);
  assign count   = used;
  assign rd_data = empty ? 24'h000000 : mem[rd_ptr];

  wire cap_active = en & ~freeze;
  wire change     = have_cur & ((sample_in != cur_sample) | (cur_run == 16'hFFFF));
  wire do_push    = cap_active & change;
  wire do_pop     = rd_pop & ~empty;
  wire [23:0] push_word = {cur_sample, cur_run};

  always @(posedge clk) begin
    if (!rst_n || clr) begin
      wr_ptr     <= 6'd0;
      rd_ptr     <= 6'd0;
      used       <= 7'd0;
      cur_sample <= 8'h00;
      cur_run    <= 16'd0;
      have_cur   <= 1'b0;
      overflow   <= 1'b0;
    end else begin
      // Active run-length tracking
      if (cap_active) begin
        if (!have_cur) begin
          cur_sample <= sample_in;
          cur_run    <= 16'd1;
          have_cur   <= 1'b1;
        end else if (change) begin
          cur_sample <= sample_in;
          cur_run    <= 16'd1;
        end else begin
          cur_run    <= cur_run + 16'd1;
        end
      end

      // Ring buffer write
      if (do_push) begin
        if (!full || do_pop) begin
          mem[wr_ptr] <= push_word;
          wr_ptr      <= wr_ptr + 6'd1;
        end else begin
          overflow <= 1'b1;
        end
      end

      // Ring buffer read pointer
      if (do_pop) begin
        rd_ptr <= rd_ptr + 6'd1;
      end

      // Used entry count
      case ({(do_push && (!full || do_pop)), do_pop})
        2'b10:   used <= used + 7'd1;
        2'b01:   used <= used - 7'd1;
        default: used <= used;
      endcase
    end
  end

endmodule

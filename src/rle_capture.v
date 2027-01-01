/*
 * ChronoWire RLE Edge-Capture Ring Buffer (16 entries x 16-bit: {sample[7:0], count[7:0]})
 * Copyright (c) 2027 Harshith Paritala
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module rle_capture (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        enable,
    input  wire        clear,
    input  wire [7:0]  sample_in,
    input  wire        pop,
    output wire [15:0] rdata,
    output wire        empty,
    output wire        full,
    output reg         overflow
);

  reg [15:0] mem [0:15];
  reg [3:0]  wr_ptr;
  reg [3:0]  rd_ptr;
  reg [4:0]  cnt;

  reg [7:0]  prev_sample;
  reg [7:0]  run_len;
  reg        armed;

  assign empty = (cnt == 5'd0);
  assign full  = (cnt == 5'd16);
  assign rdata = mem[rd_ptr];

  reg push_en;
  reg [15:0] push_word;

  always @(posedge clk) begin
    if (!rst_n || clear) begin
      wr_ptr      <= 4'd0;
      rd_ptr      <= 4'd0;
      cnt         <= 5'd0;
      prev_sample <= 8'h00;
      run_len     <= 8'd0;
      armed       <= 1'b0;
      overflow    <= 1'b0;
    end else begin
      push_en   = 1'b0;
      push_word = 16'h0000;

      if (enable) begin
        if (!armed) begin
          prev_sample <= sample_in;
          run_len     <= 8'd0;
          armed       <= 1'b1;
        end else if ((sample_in != prev_sample) || (run_len == 8'hFF)) begin
          push_en     = 1'b1;
          push_word   = {prev_sample, run_len};
          prev_sample <= sample_in;
          run_len     <= 8'd0;
        end else begin
          run_len <= run_len + 8'd1;
        end
      end else begin
        armed <= 1'b0;
      end

      // Write to ring buffer
      if (push_en) begin
        if (!full || pop) begin
          mem[wr_ptr] <= push_word;
          wr_ptr      <= wr_ptr + 4'd1;
        end else begin
          overflow <= 1'b1;
        end
      end

      // Read / pop from ring buffer
      if (pop && !empty) begin
        rd_ptr <= rd_ptr + 4'd1;
      end

      // Count update
      case ({push_en && (!full || pop), pop && !empty})
        2'b10: cnt <= cnt + 5'd1;
        2'b01: cnt <= cnt - 5'd1;
        default: ;
      endcase
    end
  end

endmodule

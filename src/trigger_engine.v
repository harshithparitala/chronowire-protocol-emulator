/*
 * ChronoWire 2-Stage Sequential Hardware Trigger & Glitch Injector
 * Copyright (c) 2027 Harshith Paritala
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module trigger_engine (
    input  wire       clk,
    input  wire       rst_n,

    input  wire       en,
    input  wire       arm,
    input  wire [7:0] sample_in,

    // 2-stage pattern/mask/edge config
    input  wire [7:0] s0_val,
    input  wire [7:0] s0_mask,
    input  wire [7:0] s1_val,
    input  wire [7:0] s1_mask,
    input  wire [7:0] edge_mask,
    input  wire       edge_pol,        // 1=rising, 0=falling

    // Action & timing config
    input  wire [2:0] cfg_action,      // [0]=start L0, [1]=start L1, [2]=freeze RLE
    input  wire [7:0] cfg_glitch_len,  // 0=off, 1..255 cycles (20 ns steps @ 50 MHz)
    input  wire [1:0] cfg_glitch_pin,  // target pin [0..3]
    input  wire [7:0] cfg_holdoff,     // post-trigger clocks before RLE freeze

    // Outputs
    output reg        trig_fired,
    output reg        trig_start_l0,
    output reg        trig_start_l1,
    output reg        cap_freeze,
    output wire       glitch_active,
    output wire [3:0] glitch_out_mask,
    output wire [1:0] state_dbg
);

  localparam [1:0] ST_IDLE    = 2'd0;
  localparam [1:0] ST_WAIT_S0 = 2'd1;
  localparam [1:0] ST_WAIT_S1 = 2'd2;
  localparam [1:0] ST_FIRED   = 2'd3;

  reg [1:0] state;
  reg [7:0] prev_sample;
  reg [7:0] glitch_cnt;
  reg [7:0] holdoff_cnt;
  reg       holdoff_active;

  wire [7:0] edge_rise     = sample_in & ~prev_sample;
  wire [7:0] edge_fall     = ~sample_in & prev_sample;
  wire [7:0] edge_sel      = edge_pol ? edge_rise : edge_fall;
  wire       s0_match      = ((sample_in & s0_mask) == (s0_val & s0_mask));
  wire       s1_pat_match  = ((sample_in & s1_mask) == (s1_val & s1_mask));
  wire       s1_edge_match = (edge_mask == 8'h00) | ((edge_sel & edge_mask) != 8'h00);
  wire       s1_match      = s1_pat_match & s1_edge_match;

  assign glitch_active   = (glitch_cnt != 8'd0);
  assign glitch_out_mask = glitch_active ? (4'b0001 << cfg_glitch_pin) : 4'b0000;
  assign state_dbg       = state;

  always @(posedge clk) begin
    if (!rst_n) begin
      state          <= ST_IDLE;
      prev_sample    <= 8'h00;
      glitch_cnt     <= 8'd0;
      holdoff_cnt    <= 8'd0;
      holdoff_active <= 1'b0;
      trig_fired     <= 1'b0;
      trig_start_l0  <= 1'b0;
      trig_start_l1  <= 1'b0;
      cap_freeze     <= 1'b0;
    end else begin
      prev_sample   <= sample_in;
      trig_fired    <= 1'b0;
      trig_start_l0 <= 1'b0;
      trig_start_l1 <= 1'b0;

      // Glitch pulse countdown
      if (glitch_cnt != 8'd0) begin
        glitch_cnt <= glitch_cnt - 8'd1;
      end

      // Post-trigger holdoff countdown
      if (holdoff_active) begin
        if (holdoff_cnt == 8'd0) begin
          holdoff_active <= 1'b0;
          if (cfg_action[2]) begin
            cap_freeze <= 1'b1;
          end
        end else begin
          holdoff_cnt <= holdoff_cnt - 8'd1;
        end
      end

      if (!en) begin
        state          <= ST_IDLE;
        glitch_cnt     <= 8'd0;
        holdoff_active <= 1'b0;
        cap_freeze     <= 1'b0;
      end else if (arm) begin
        state          <= ST_WAIT_S0;
        glitch_cnt     <= 8'd0;
        holdoff_active <= 1'b0;
        cap_freeze     <= 1'b0;
      end else begin
        case (state)
          ST_WAIT_S0: begin
            if (s0_match) begin
              state <= ST_WAIT_S1;
            end
          end

          ST_WAIT_S1: begin
            if (s1_match) begin
              state         <= ST_FIRED;
              trig_fired    <= 1'b1;
              trig_start_l0 <= cfg_action[0];
              trig_start_l1 <= cfg_action[1];
              glitch_cnt    <= cfg_glitch_len;
              if (cfg_action[2]) begin
                holdoff_active <= 1'b1;
                holdoff_cnt    <= cfg_holdoff;
              end
            end
          end

          default: ;
        endcase
      end
    end
  end

endmodule

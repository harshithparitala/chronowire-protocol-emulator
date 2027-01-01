/*
 * ChronoWire Protocol Lane Core (16-bit Deadline-Scheduled ISA)
 * Copyright (c) 2027 Harshith Paritala
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module lane_core #(
    parameter integer PC_W  = 8,
    parameter integer PIN_W = 4
) (
    input  wire             clk,
    input  wire             rst_n,

    // Run control
    input  wire             start,
    input  wire             stop,
    input  wire             ext_trig,
    input  wire             cross_trig_in,
    output reg              cross_trig_out,
    output wire             active,
    output reg              halted,
    output reg              err_flag,

    // Program memory fetch interface (compatible with fixed-slot SRAM arbiter)
    output wire [PC_W-1:0]  imem_addr,
    input  wire [15:0]      imem_rdata,
    input  wire             imem_grant,

    // Host TX / RX FIFO streaming interface
    input  wire             tx_push,
    input  wire [7:0]       tx_wdata,
    output wire             tx_full,
    output wire             tx_empty,
    input  wire             rx_pop,
    output wire [7:0]       rx_rdata,
    output wire             rx_full,
    output wire             rx_empty,

    // Protocol I/O slice (push-pull or open-drain)
    input  wire [PIN_W-1:0] pin_in,
    output reg  [PIN_W-1:0] pin_out,
    output reg  [PIN_W-1:0] pin_oe,

    // Event / IRQ output (feeds RLE capture & status pins)
    output reg              event_valid,
    output reg  [3:0]       event_id,
    output reg  [6:0]       event_tag,

    // Debug / status readback
    output wire [PC_W-1:0]  dbg_pc,
    output wire [15:0]      dbg_crc
);

  // FSM states
  localparam [2:0] ST_IDLE       = 3'd0;
  localparam [2:0] ST_FETCH      = 3'd1;
  localparam [2:0] ST_WAIT_TIMER = 3'd2;
  localparam [2:0] ST_WAIT_PIN   = 3'd3;
  localparam [2:0] ST_SHIFT_OUT  = 3'd4;
  localparam [2:0] ST_SHIFT_IN   = 3'd5;
  localparam [2:0] ST_HALT       = 3'd6;

  // Opcodes [15:12]
  localparam [3:0] OP_NOP        = 4'h0;
  localparam [3:0] OP_WAIT_AT    = 4'h1;
  localparam [3:0] OP_SET_PIN    = 4'h2;
  localparam [3:0] OP_SHIFT_OUT  = 4'h3;
  localparam [3:0] OP_SHIFT_IN   = 4'h4;
  localparam [3:0] OP_CRC_STEP   = 4'h5;
  localparam [3:0] OP_BRANCH     = 4'h6;
  localparam [3:0] OP_LOOP_SET   = 4'h7;
  localparam [3:0] OP_LOOP_DEC   = 4'h8;
  localparam [3:0] OP_CONFIG     = 4'h9;
  localparam [3:0] OP_EVENT_IRQ  = 4'hA;
  localparam [3:0] OP_HALT       = 4'hF;

  reg [2:0]      state;
  reg [PC_W-1:0] pc;
  reg [15:0]     deadline_cnt;
  reg [11:0]     loop_cnt;
  reg            zero_flag;

  // Pin wait state
  reg [1:0]      wait_pin_sel;
  reg            wait_pin_lvl;
  reg [6:0]      wait_timeout;

  // Config registers
  reg [PIN_W-1:0] od_mask;      // 1 = open-drain (drive low when out=0, Hi-Z when out=1)
  reg [PIN_W-1:0] pin_dir_cfg;  // 1 = output enable for push-pull pins
  reg [1:0]       codec_mode;   // 0=raw, 1=NRZI
  reg [1:0]       rx_pin_sel;
  reg [1:0]       tx_pin_sel;

  // Shift engine state
  reg [7:0] sh_reg;
  reg [3:0] sh_bits_rem;
  reg       sh_msb_first;
  reg       sh_auto_push;
  reg       sh_codec_en;
  reg [5:0] sh_div_reload;
  reg [5:0] sh_div_cnt;
  reg       nrzi_state;

  // Programmable 16-bit CRC/LFSR
  reg [15:0] crc_poly;
  reg [15:0] crc_reg;

  // 4-byte TX FIFO
  reg [7:0] tx_mem [0:3];
  reg [1:0] tx_wr_ptr, tx_rd_ptr;
  reg [2:0] tx_cnt;
wire tx_pop_int = !stop && (state == ST_FETCH) && imem_grant &&
                  (opcode == OP_SHIFT_OUT) && imem_rdata[7] && !tx_empty;
    
  assign tx_full  = (tx_cnt == 3'd4);
  assign tx_empty = (tx_cnt == 3'd0);

  // 4-byte RX FIFO
  reg [7:0] rx_mem [0:3];
  reg [1:0] rx_wr_ptr, rx_rd_ptr;
  reg [2:0] rx_cnt;
  wire rx_push_int = !stop && (state == ST_SHIFT_IN) && (sh_div_cnt == 6'd0) &&
                   (sh_bits_rem <= 4'd1) && sh_auto_push && !rx_full;
  wire [7:0] rx_push_data = sh_msb_first ? {sh_reg[6:0], rx_raw_bit}
                                       : {rx_raw_bit, sh_reg[7:1]};
  assign rx_full  = (rx_cnt == 3'd4);
  assign rx_empty = (rx_cnt == 3'd0);
  assign rx_rdata = rx_mem[rx_rd_ptr];

  assign active    = (state != ST_IDLE) && (state != ST_HALT);
  assign imem_addr = pc;
  assign dbg_pc    = pc;
  assign dbg_crc   = crc_reg;

  // Helper: compute output enable for open-drain vs push-pull
  integer i;
  always @(*) begin
    for (i = 0; i < PIN_W; i = i + 1) begin
      if (od_mask[i]) begin
        pin_oe[i] = ~pin_out[i]; // Drive LOW only when pin_out==0, release Hi-Z when 1
      end else begin
        pin_oe[i] = pin_dir_cfg[i];
      end
    end
  end

  // Helper: single-bit CRC step
  function [15:0] crc_next_bit;
    input [15:0] state_in;
    input [15:0] poly;
    input        din;
    begin
      if (state_in[15] ^ din)
        crc_next_bit = {state_in[14:0], 1'b0} ^ poly;
      else
        crc_next_bit = {state_in[14:0], 1'b0};
    end
  endfunction

  // Instruction decode wires
  wire [3:0] opcode   = imem_rdata[15:12];
  wire [2:0] br_cond  = imem_rdata[11:9];
  wire [7:0] br_tgt   = imem_rdata[7:0];
  wire [3:0] pin_val  = imem_rdata[11:8];
  wire [3:0] pin_mask = imem_rdata[7:4];
  wire [3:0] pin_dly  = imem_rdata[3:0];

  wire [2:0] tx_bit_sel = imem_rdata[11:9];
  wire       sh_bit_cur = sh_msb_first ? sh_reg[7] : sh_reg[0];
  wire       nrzi_out   = sh_bit_cur ? nrzi_state : ~nrzi_state;
  wire       tx_pin_val = (sh_codec_en && codec_mode == 2'b01) ? nrzi_out : sh_bit_cur;
  wire       rx_raw_bit = pin_in[rx_pin_sel];

  reg cond_met;
  always @(*) begin
    case (br_cond)
      3'd0: cond_met = 1'b1;                   // ALWAYS
      3'd1: cond_met = zero_flag;              // Z
      3'd2: cond_met = ~zero_flag;             // NZ
      3'd3: cond_met = pin_in[0];              // PIN0 high
      3'd4: cond_met = tx_empty;               // TX_EMPTY
      3'd5: cond_met = rx_full;                // RX_FULL
      3'd6: cond_met = (loop_cnt != 12'd0);    // LOOP_NZ
      3'd7: cond_met = ext_trig | cross_trig_in; // EXT/CROSS TRIG
      default: cond_met = 1'b0;
    endcase
  end

  // Main sequential engine
  always @(posedge clk) begin
    if (!rst_n) begin
      state          <= ST_IDLE;
      pc             <= {PC_W{1'b0}};
      deadline_cnt   <= 16'd0;
      loop_cnt       <= 12'd0;
      zero_flag      <= 1'b0;
      wait_pin_sel   <= 2'd0;
      wait_pin_lvl   <= 1'b0;
      wait_timeout   <= 7'd0;
      od_mask        <= {PIN_W{1'b0}};
      pin_dir_cfg    <= {PIN_W{1'b0}};
      codec_mode     <= 2'd0;
      rx_pin_sel     <= 2'd1;
      tx_pin_sel     <= 2'd0;
      pin_out        <= {PIN_W{1'b0}};
      sh_reg         <= 8'h00;
      sh_bits_rem    <= 4'd0;
      sh_msb_first   <= 1'b0;
      sh_auto_push   <= 1'b0;
      sh_codec_en    <= 1'b0;
      sh_div_reload  <= 6'd0;
      sh_div_cnt     <= 6'd0;
      nrzi_state     <= 1'b1;
      crc_poly       <= 16'h1021; // Default CRC-16-CCITT (overridable via CONFIG)
      crc_reg        <= 16'hFFFF;
      tx_wr_ptr      <= 2'd0;
      tx_rd_ptr      <= 2'd0;
      tx_cnt         <= 3'd0;
      rx_wr_ptr      <= 2'd0;
      rx_rd_ptr      <= 2'd0;
      rx_cnt         <= 3'd0;
      halted         <= 1'b0;
      err_flag       <= 1'b0;
      cross_trig_out <= 1'b0;
      event_valid    <= 1'b0;
      event_id       <= 4'd0;
      event_tag      <= 7'd0;
    end else begin
      // Default single-cycle pulses
      cross_trig_out <= 1'b0;
      event_valid    <= 1'b0;
      tx_pop_int      = 1'b0;
      rx_push_int     = 1'b0;
      rx_push_data    = 8'h00;

      if (stop) begin
        state  <= ST_IDLE;
        halted <= 1'b0;
      end else begin
        case (state)
          ST_IDLE: begin
            halted <= 1'b0;
            if (start) begin
              pc    <= {PC_W{1'b0}};
              state <= ST_FETCH;
            end
          end

          ST_HALT: begin
            halted <= 1'b1;
            if (start) begin
              pc     <= {PC_W{1'b0}};
              halted <= 1'b0;
              state  <= ST_FETCH;
            end
          end

          ST_FETCH: begin
            if (imem_grant) begin
              case (opcode)
                OP_NOP: begin
                  pc <= pc + 8'd1;
                end

                OP_WAIT_AT: begin
                  pc <= pc + 8'd1;
                  if (!imem_rdata[11]) begin
                    deadline_cnt <= {5'd0, imem_rdata[10:0]};
                    if (imem_rdata[10:0] != 11'd0)
                      state <= ST_WAIT_TIMER;
                  end else begin
                    wait_pin_sel <= imem_rdata[9:8];
                    wait_pin_lvl <= imem_rdata[7];
                    wait_timeout <= imem_rdata[6:0];
                    state        <= ST_WAIT_PIN;
                  end
                end

                OP_SET_PIN: begin
                  pc <= pc + 8'd1;
                  for (i = 0; i < PIN_W; i = i + 1) begin
                    if (pin_mask[i])
                      pin_out[i] <= pin_val[i];
                  end
                  if (pin_dly != 4'd0) begin
                    deadline_cnt <= {12'd0, pin_dly};
                    state        <= ST_WAIT_TIMER;
                  end
                end

                OP_SHIFT_OUT: begin
                  if (imem_rdata[7] && tx_empty) begin
                    // Auto-pull requested but TX FIFO empty: wait cleanly
                    state <= ST_FETCH;
                  end else begin
                    if (imem_rdata[7]) begin
                      sh_reg     <= tx_mem[tx_rd_ptr];
                      tx_pop_int  = 1'b1;
                    end
                    sh_bits_rem   <= {1'b0, tx_bit_sel} + 4'd1;
                    sh_msb_first  <= imem_rdata[8];
                    sh_codec_en   <= imem_rdata[6];
                    sh_div_reload <= imem_rdata[5:0];
                    sh_div_cnt    <= imem_rdata[5:0];
                    pc            <= pc + 8'd1;
                    state         <= ST_SHIFT_OUT;
                  end
                end

                OP_SHIFT_IN: begin
                  sh_bits_rem   <= {1'b0, imem_rdata[11:9]} + 4'd1;
                  sh_msb_first  <= imem_rdata[8];
                  sh_auto_push  <= imem_rdata[7];
                  sh_codec_en   <= imem_rdata[6];
                  sh_div_reload <= imem_rdata[5:0];
                  sh_div_cnt    <= imem_rdata[5:0];
                  sh_reg        <= 8'h00;
                  pc            <= pc + 8'd1;
                  state         <= ST_SHIFT_IN;
                end

                OP_CRC_STEP: begin
                  pc <= pc + 8'd1;
                  if (imem_rdata[10]) begin
                    crc_reg <= 16'hFFFF;
                  end else begin
                    crc_reg <= crc_next_bit(crc_reg, crc_poly,
                                            imem_rdata[11] ? imem_rdata[0] : sh_reg[0]);
                  end
                end

                OP_BRANCH: begin
                  if (cond_met)
                    pc <= br_tgt;
                  else
                    pc <= pc + 8'd1;
                end

                OP_LOOP_SET: begin
                  loop_cnt  <= imem_rdata[11:0];
                  zero_flag <= (imem_rdata[11:0] == 12'd0);
                  pc        <= pc + 8'd1;
                end

                OP_LOOP_DEC: begin
                  if (loop_cnt != 12'd0) begin
                    loop_cnt  <= loop_cnt - 12'd1;
                    zero_flag <= (loop_cnt == 12'd1);
                    pc        <= imem_rdata[7:0];
                  end else begin
                    zero_flag <= 1'b1;
                    pc        <= pc + 8'd1;
                  end
                end

                OP_CONFIG: begin
                  pc <= pc + 8'd1;
                  case (imem_rdata[11:9])
                    3'd0: od_mask      <= imem_rdata[3:0];
                    3'd1: begin
                      codec_mode <= imem_rdata[1:0];
                      rx_pin_sel <= imem_rdata[3:2];
                    end
                    3'd2: crc_poly[7:0]  <= imem_rdata[7:0];
                    3'd3: crc_poly[15:8] <= imem_rdata[7:0];
                    3'd4: crc_reg[7:0]   <= imem_rdata[7:0];
                    3'd5: crc_reg[15:8]  <= imem_rdata[7:0];
                    3'd6: pin_dir_cfg    <= imem_rdata[3:0];
                    3'd7: tx_pin_sel     <= imem_rdata[1:0];
                    default: ;
                  endcase
                end

                OP_EVENT_IRQ: begin
                  event_valid    <= 1'b1;
                  event_id       <= imem_rdata[11:8];
                  cross_trig_out <= imem_rdata[7];
                  event_tag      <= imem_rdata[6:0];
                  pc             <= pc + 8'd1;
                end

                OP_HALT: begin
                  state  <= ST_HALT;
                  halted <= 1'b1;
                end

                default: begin
                  err_flag <= 1'b1;
                  pc       <= pc + 8'd1;
                end
              endcase
            end
          end

          ST_WAIT_TIMER: begin
            if (deadline_cnt <= 16'd1) begin
              deadline_cnt <= 16'd0;
              state        <= ST_FETCH;
            end else begin
              deadline_cnt <= deadline_cnt - 16'd1;
            end
          end

          ST_WAIT_PIN: begin
            if (pin_in[wait_pin_sel] == wait_pin_lvl) begin
              zero_flag <= 1'b1;
              state     <= ST_FETCH;
            end else if (wait_timeout == 7'd0) begin
              zero_flag <= 1'b0;
              state     <= ST_FETCH;
            end else begin
              wait_timeout <= wait_timeout - 7'd1;
            end
          end

          ST_SHIFT_OUT: begin
            pin_out[tx_pin_sel] <= tx_pin_val;
            if (sh_div_cnt == 6'd0) begin
              if (sh_codec_en && codec_mode == 2'b01)
                nrzi_state <= nrzi_out;
              sh_reg <= sh_msb_first ? {sh_reg[6:0], 1'b0} : {1'b0, sh_reg[7:1]};
              if (sh_bits_rem <= 4'd1) begin
                state <= ST_FETCH;
              end else begin
                sh_bits_rem <= sh_bits_rem - 4'd1;
                sh_div_cnt  <= sh_div_reload;
              end
            end else begin
              sh_div_cnt <= sh_div_cnt - 6'd1;
            end
          end

          ST_SHIFT_IN: begin
            if (sh_div_cnt == 6'd0) begin
              if (sh_msb_first)
                sh_reg <= {sh_reg[6:0], rx_raw_bit};
              else
                sh_reg <= {rx_raw_bit, sh_reg[7:1]};
              if (sh_bits_rem <= 4'd1) begin
                if (sh_auto_push) begin
                  if (!rx_full) begin
                    rx_push_int  = 1'b1;
                    rx_push_data = sh_msb_first ? {sh_reg[6:0], rx_raw_bit}
                                                : {rx_raw_bit, sh_reg[7:1]};
                  end else begin
                    err_flag <= 1'b1;
                  end
                end
                state <= ST_FETCH;
              end else begin
                sh_bits_rem <= sh_bits_rem - 4'd1;
                sh_div_cnt  <= sh_div_reload;
              end
            end else begin
              sh_div_cnt <= sh_div_cnt - 6'd1;
            end
          end

          default: state <= ST_IDLE;
        endcase
      end

      // TX FIFO bookkeeping (host push + lane auto-pull)
      if (tx_push && !tx_full) begin
        tx_mem[tx_wr_ptr] <= tx_wdata;
        tx_wr_ptr         <= tx_wr_ptr + 2'd1;
      end
      if (tx_pop_int && !tx_empty) begin
        tx_rd_ptr <= tx_rd_ptr + 2'd1;
      end
      case ({tx_push && !tx_full, tx_pop_int && !tx_empty})
        2'b10: tx_cnt <= tx_cnt + 3'd1;
        2'b01: tx_cnt <= tx_cnt - 3'd1;
        default: ;
      endcase

      // RX FIFO bookkeeping (lane auto-push + host pop)
      if (rx_push_int && !rx_full) begin
        rx_mem[rx_wr_ptr] <= rx_push_data;
        rx_wr_ptr         <= rx_wr_ptr + 2'd1;
      end
      if (rx_pop && !rx_empty) begin
        rx_rd_ptr <= rx_rd_ptr + 2'd1;
      end
      case ({rx_push_int && !rx_full, rx_pop && !rx_empty})
        2'b10: rx_cnt <= rx_cnt + 3'd1;
        2'b01: rx_cnt <= rx_cnt - 3'd1;
        default: ;
      endcase
    end
  end

endmodule

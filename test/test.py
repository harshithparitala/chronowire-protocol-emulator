# SPDX-FileCopyrightText: © 2027 Harshith Paritala
# SPDX-License-Identifier: Apache-2.0

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles


@cocotb.test()
async def test_reset_and_idle(dut):
    dut._log.info("Start ChronoWire Day 1 smoke test")

    # 50 MHz clock (20 ns period, matches src/config.json)
    clock = Clock(dut.clk, 20, unit="ns")
    cocotb.start_soon(clock.start())

    # Apply reset
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)

    # Safe idle state during reset
    assert dut.uo_out.value == 0, f"Expected uo_out=0 in reset, got {dut.uo_out.value}"
    assert dut.uio_out.value == 0, f"Expected uio_out=0 in reset, got {dut.uio_out.value}"
    assert dut.uio_oe.value == 0, f"Expected uio_oe=0 (Hi-Z) in reset, got {dut.uio_oe.value}"

    # Release reset and confirm pins remain safely idle/tri-stated
    dut.rst_n.value = 1
    dut.ui_in.value = 0xAA
    dut.uio_in.value = 0x55
    await ClockCycles(dut.clk, 20)

    assert dut.uo_out.value == 0, f"Expected uo_out=0 while idle, got {dut.uo_out.value}"
    assert dut.uio_out.value == 0, f"Expected uio_out=0 while idle, got {dut.uio_out.value}"
    assert dut.uio_oe.value == 0, f"Expected uio_oe=0 (Hi-Z) while idle, got {dut.uio_oe.value}"

    dut._log.info("ChronoWire Day 1 smoke test passed")

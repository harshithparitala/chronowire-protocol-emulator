import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles


async def spi_transfer(dut, data_bytes):
    def set_spi(sck, mosi, cs_n):
        val = int(dut.ui_in.value) & ~0x07
        val |= (sck & 1) | ((mosi & 1) << 1) | ((cs_n & 1) << 2)
        dut.ui_in.value = val

    rx = []
    set_spi(0, 0, 0)
    await ClockCycles(dut.clk, 6)
    for b in data_bytes:
        out_b = 0
        for bit in range(7, -1, -1):
            mosi = (b >> bit) & 1
            set_spi(0, mosi, 0)
            await ClockCycles(dut.clk, 6)
            set_spi(1, mosi, 0)
            await ClockCycles(dut.clk, 6)
            out_b = (out_b << 1) | (int(dut.uo_out.value) & 1)
        rx.append(out_b)
    set_spi(0, 0, 1)
    await ClockCycles(dut.clk, 6)
    return rx


async def spi_read(dut, addr):
    return (await spi_transfer(dut, [addr & 0x7F, 0x00]))[1]


async def spi_write(dut, addr, val):
    await spi_transfer(dut, [0x80 | (addr & 0x7F), val & 0xFF])


async def load_program(dut, prog_addr, words):
    for w in words:
        await spi_write(dut, prog_addr, (w >> 8) & 0xFF)
        await spi_write(dut, prog_addr, w & 0xFF)


@cocotb.test()
async def test_chronowire_full(dut):
    cocotb.start_soon(Clock(dut.clk, 20, units="ns").start())

    dut.ena.value = 1
    dut.ui_in.value = 0x84  # CS_N=1, mode_loopback=1
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 10)

    # 1. Magic ID & loopback check
    assert await spi_read(dut, 0x09) == 0xC7
    assert (await spi_read(dut, 0x02)) & 0x20

    # 2. Configure 2-stage trigger & RLE capture
    await spi_write(dut, 0x11, 0x01)  # S0 val = pin0 high
    await spi_write(dut, 0x12, 0x01)  # S0 mask = pin0
    await spi_write(dut, 0x13, 0x00)  # S1 val = pin0 low (start bit)
    await spi_write(dut, 0x14, 0x01)  # S1 mask = pin0
    await spi_write(dut, 0x15, 0x00)  # ignore edge mask
    await spi_write(dut, 0x16, 0x00)  # glitch len = 0 (clean UART test)
    await spi_write(dut, 0x17, 0x40)  # holdoff = 64 cycles
    # en=1, arm=1, act_freeze_rle=1
    await spi_write(dut, 0x10, (1 << 5) | (1 << 1) | 1)

    # 3. Reset load pointers, clear & enable RLE
    await spi_write(dut, 0x00, (1 << 6) | (1 << 5) | (1 << 4))

    # 4. Load UART TX (Lane 0) & RX (Lane 1) microcode (div=15 -> 16 cyc/bit)
    uart_tx = [0x9C01, 0x9E00, 0x2110, 0x1028, 0x201F, 0x3E8F, 0x211F, 0xA101, 0xF000]
    uart_rx = [0x9200, 0x18FF, 0x187F, 0x1005, 0x4E8F, 0xA202, 0xF000]
    await load_program(dut, 0x40, uart_tx)
    await load_program(dut, 0x42, uart_rx)

    # 5. Push 0xA5 into L0 TX FIFO and start both lanes
    await spi_write(dut, 0x60, 0xA5)
    await spi_write(dut, 0x00, (1 << 4) | (1 << 1) | 1)
    await ClockCycles(dut.clk, 350)

    # 6. Verify Lane 1 received 0xA5 and both lanes halted
    status = await spi_read(dut, 0x01)
    assert (status & 0x0C) == 0x0C, f"Expected both lanes halted, STATUS=0x{status:02X}"
    rx_byte = await spi_read(dut, 0x61)
    dut._log.info(f"UART loopback received: 0x{rx_byte:02X}")
    assert rx_byte == 0xA5, f"Expected 0xA5, got 0x{rx_byte:02X}"

    # 7. Verify RLE capture recorded transitions (0x50/0x51/0x52)
    assert (status & 0x10) == 0, "RLE buffer should be non-empty"
    pins = await spi_read(dut, 0x50)
    run_hi = await spi_read(dut, 0x51)
    run_lo = await spi_read(dut, 0x52)  # auto-pop
    run_len = (run_hi << 8) | run_lo
    dut._log.info(f"RLE[0]: pins=0x{pins:02X}, run={run_len}")
    assert run_len > 0

    # 8. Verify trigger FSM reached FIRED (state == 3)
    trig_st = await spi_read(dut, 0x18)
    assert (trig_st & 0x03) == 3, f"Expected trigger FIRED (3), got {trig_st & 3}"

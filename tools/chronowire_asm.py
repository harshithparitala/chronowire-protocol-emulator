#!/usr/bin/env python3
"""ChronoWire 16-bit microcode assembler & reference protocol programs.

Matches src/lane_core.v opcodes [15:12] bit-for-bit.
"""

# Condition codes for OP_BRANCH
COND = {
    "ALWAYS": 0, "Z": 1, "NZ": 2, "PIN0": 3,
    "TX_EMPTY": 4, "RX_FULL": 5, "LOOP_NZ": 6, "TRIG": 7,
}

# Config register selectors for OP_CONFIG
CFG = {
    "OD_MASK": 0, "CODEC_RX": 1, "CRC_POLY_L": 2, "CRC_POLY_H": 3,
    "CRC_REG_L": 4, "CRC_REG_H": 5, "PIN_DIR": 6, "TX_PIN": 7,
}


def nop():
    return 0x0000


def wait_cycles(n):
    assert 0 <= n <= 2047
    return (0x1 << 12) | (n & 0x7FF)


def wait_pin(pin_sel, level, timeout=127):
    assert 0 <= pin_sel <= 3 and level in (0, 1) and 0 <= timeout <= 127
    return (0x1 << 12) | (1 << 11) | (pin_sel << 8) | (level << 7) | timeout


def set_pin(val, mask, delay=0):
    assert 0 <= val <= 0xF and 0 <= mask <= 0xF and 0 <= delay <= 0xF
    return (0x2 << 12) | (val << 8) | (mask << 4) | delay


def shift_out(bits, msb_first=False, pull_tx=True, codec_en=False, div=15):
    assert 1 <= bits <= 8 and 0 <= div <= 63
    return ((0x3 << 12) | ((bits - 1) << 9) | (int(msb_first) << 8) |
            (int(pull_tx) << 7) | (int(codec_en) << 6) | div)


def shift_in(bits, msb_first=False, auto_push=True, codec_en=False, div=15):
    assert 1 <= bits <= 8 and 0 <= div <= 63
    return ((0x4 << 12) | ((bits - 1) << 9) | (int(msb_first) << 8) |
            (int(auto_push) << 7) | (int(codec_en) << 6) | div)


def crc_reset():
    return (0x5 << 12) | (1 << 10)


def crc_step(imm_bit=None):
    if imm_bit is None:
        return 0x5 << 12
    return (0x5 << 12) | (1 << 11) | (imm_bit & 1)


def branch(cond, target):
    c = COND[cond] if isinstance(cond, str) else cond
    return (0x6 << 12) | ((c & 7) << 9) | (target & 0xFF)


def loop_set(count):
    assert 0 <= count <= 0xFFF
    return (0x7 << 12) | count


def loop_dec(target):
    return (0x8 << 12) | (target & 0xFF)


def config(sel, value):
    s = CFG[sel] if isinstance(sel, str) else sel
    return (0x9 << 12) | ((s & 7) << 9) | (value & 0xFF)


def event_irq(ev_id=0, cross_trig=False, tag=0):
    return (0xA << 12) | ((ev_id & 0xF) << 8) | (int(cross_trig) << 7) | (tag & 0x7F)


def halt():
    return 0xF000


# ── Example 1: UART 8N1 TX & RX (div=15 -> 16 cycles/bit) ────────────────────
def prog_uart_tx(div=15):
    return [
        config("PIN_DIR", 0x01),        # p0 = output
        config("TX_PIN", 0),            # TX on p0
        set_pin(0x1, 0x1, delay=0),     # idle high
        wait_cycles(40),                # give RX time to arm
        set_pin(0x0, 0x1, delay=div),   # start bit (low)
        shift_out(8, msb_first=False, pull_tx=True, div=div),
        set_pin(0x1, 0x1, delay=div),   # stop bit (high)
        event_irq(ev_id=1, tag=0x01),   # latch timestamp
        halt(),
    ]


def prog_uart_rx(div=15):
    return [
        config("CODEC_RX", 0x00),       # raw codec, rx_pin_sel=0
        wait_pin(0, 1, timeout=127),    # wait for idle high
        wait_pin(0, 0, timeout=127),    # wait for falling start bit
        wait_cycles(div // 3),          # sample mid-bit 0 (SHIFT_IN adds +div)
        shift_in(8, msb_first=False, auto_push=True, div=div),
        event_irq(ev_id=2, tag=0x02),   # latch timestamp
        halt(),
    ]

# ── Example 2: SPI Mode 0 Master (p0=MOSI, p1=SCK, p2=CS_N) ──────────────────
def prog_spi_master(half_bit=4):
    return [
        config("PIN_DIR", 0x07),        # p0,p1,p2 outputs
        config("TX_PIN", 0),
        set_pin(0x4, 0x7, delay=2),     # CS_N high, SCK low
        set_pin(0x0, 0x4, delay=2),     # assert CS_N low
        shift_out(8, msb_first=True, pull_tx=True, div=half_bit * 2),
        set_pin(0x4, 0x4, delay=2),     # deassert CS_N high
        halt(),
    ]


# ── Example 3: I2C Open-Drain Byte Frame (p0=SDA, p1=SCL) ────────────────────
def prog_i2c_write(div=20):
    return [
        config("OD_MASK", 0x03),        # open-drain on p0, p1
        config("TX_PIN", 0),
        set_pin(0x3, 0x3, delay=8),     # bus idle (SDA=H, SCL=H)
        set_pin(0x2, 0x1, delay=8),     # START: SDA low while SCL high
        set_pin(0x0, 0x2, delay=4),     # SCL low
        shift_out(8, msb_first=True, pull_tx=True, div=div),
        set_pin(0x0, 0x1, delay=4),     # SDA low before STOP
        set_pin(0x2, 0x2, delay=8),     # SCL high
        set_pin(0x3, 0x1, delay=8),     # STOP: SDA high while SCL high
        halt(),
    ]


# ── Example 4: Low-Speed USB (1.5 Mbps NRZI @ 50 MHz -> ~33 cycles/bit) ──────
def prog_usb_ls_sync(div=32):
    return [
        config("PIN_DIR", 0x01),
        config("TX_PIN", 0),
        config("CODEC_RX", 0x01),       # codec_mode=1 (NRZI)
        shift_out(8, msb_first=False, pull_tx=True, codec_en=True, div=div),
        event_irq(ev_id=3, tag=0x10),
        halt(),
    ]


if __name__ == "__main__":
    for name, words in [
        ("uart_tx", prog_uart_tx()),
        ("uart_rx", prog_uart_rx()),
        ("spi_master", prog_spi_master()),
        ("i2c_write", prog_i2c_write()),
        ("usb_ls_sync", prog_usb_ls_sync()),
    ]:
        print(f"// {name} ({len(words)} words)")
        print(" ".join(f"{w:04X}" for w in words))

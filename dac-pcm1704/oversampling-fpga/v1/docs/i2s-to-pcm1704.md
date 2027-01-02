# From I2S to two PCM1704

How the stereo I2S signal of the AK4137 becomes the serial data for two mono DACs, bit
by bit. What the oversampling filters do in between is described in
[oversampling-filters.md](oversampling-filters.md), wiring and build in the
[README](../README.md).

1. [What has to be converted](#1-what-has-to-be-converted)
2. [Overview](#2-overview)
3. [Clocks](#3-clocks)
4. [Step 1: receive I2S](#4-step-1-receive-i2s)
5. [Step 2: filter and 24 bits](#5-step-2-filter-and-24-bits)
6. [Step 3: send to the DACs](#6-step-3-send-to-the-dacs)
7. [Example with real bits](#7-example-with-real-bits)
8. [Timing limits of the PCM1704](#8-timing-limits-of-the-pcm1704)
9. [Delay from input to output](#9-delay-from-input-to-output)
10. [Reset and change of mode](#10-reset-and-change-of-mode)
11. [Checking with an oscilloscope](#11-checking-with-an-oscilloscope)

All rates are for the 24.576 MHz clock. One clock is 40.7 ns.

## 1. What has to be converted

The PCM1704 has no I2S input. It is a mono DAC with a simple shift register, made to be
driven by a digital filter chip.

| | I2S from the AK4137 | PCM1704 input |
|---|---|---|
| Channels | left and right, one after the other on one wire | one channel per chip, one data wire each |
| Word length | 32 bit | 24 bit |
| Number format | two's complement, MSB first | the same |
| Start of a word | one BCK after the edge of LRCK | not marked |
| End of a word | not marked | falling edge of WCLK, directly after the LSB |
| Word signal | LRCK: level selects the channel | WCLK: falling edge takes over the word |
| Samples per second | 384 kHz or 192 kHz | 768 kHz or 384 kHz |

So four things happen in the FPGA:

1. **Separate** left and right, and hold left until right is complete.
2. **Oversample** to the DAC rate (not in mode "none").
3. **Shorten** the words from 32 to 24 bits.
4. **Send** both channels at the same time, with a WCLK pulse that ends after the LSB.

The bits themselves need no recoding: both sides use two's complement with the MSB first.

## 2. Overview

```mermaid
flowchart LR
    A["AK4137<br/>output port, slave"] -->|i2s_data| RX["I2S receiver<br/>i2s_rx"]
    CK["Clock divider"] -->|"i2s_bck, i2s_lrck"| A
    CK --> RX
    RX -->|"left, right<br/>32 bit, parallel"| F["Filter<br/>none, 2x, 4x"]
    F -->|32 bit| R["24 bit, dither,<br/>noise shaping"]
    R -->|"left, right<br/>24 bit, parallel"| TX["Transmitter<br/>pcm1704_tx"]
    TX -->|dac_data_l| L["PCM1704 left"]
    TX -->|dac_data_r| Q["PCM1704 right"]
    TX -->|"dac_wclk, shared"| L
    TX -->|"dac_wclk, shared"| Q
```

`dac_bclk` also goes to both DACs. It is the 24.576 MHz clock itself.

The blocks hand over complete words in parallel, together with a `valid` signal that is
high for one clock. The picture shows the GW1N-UV4. The Tang Nano 1K differs in these
points:

| | GW1N-UV4 | Tang Nano 1K |
|---|---|---|
| Receiver | `i2s_rx.v`, 32 bit, finds the words from LRCK | part of `gw1n_os_pcm1704.v`, 24 bit, counts clocks |
| Handed to the filter | left and right together | left and right half a frame apart |
| To 24 bits | at the output, with dither and noise shaping | in the receiver, lower 8 bits cut off |
| Transmitter | `pcm1704_tx.v` | the same |

## 3. Clocks

Everything runs from one clock, `clk` = 24.576 MHz. The FPGA is the I2S master: it makes
BCK and LRCK with a divider, and the AK4137 follows. So the input and the DACs are always
synchronous, and no FIFO or clock recovery is needed. The AK4137 does the conversion from
the clock of the music source.

| Mode | `i2s_bck` | `i2s_lrck` | Clocks per I2S frame | DAC words per frame | Clocks per DAC word |
|---|---|---|---|---|---|
| none | 24.576 MHz | 384 kHz | 64 | 1 | 64 |
| 2x | 24.576 MHz | 384 kHz | 64 | 2 | 32 |
| 4x | 12.288 MHz | 192 kHz | 128 | 4 | 32 |

- `i2s_bck` is the inverted `clk` in modes "none" and 2x, and `clk` / 2 in 4x mode.
  A frame always has 64 BCK, 32 for each channel.
- `dac_bclk` is `clk` in every mode and never stops. Only the distance of the words
  changes.

## 4. Step 1: receive I2S

![One I2S frame in 2x mode](i2s-frame.svg)

LRCK low means left, high means right. The MSB comes **one BCK after** the edge of LRCK.
Therefore the last bit of each word arrives when LRCK has already changed to the other
channel.

### Which clock edge

LRCK changes with the falling edge of BCK, and the AK4137 puts out a new bit after the
falling edge. I2S receivers normally sample on the next rising edge, half a period
later. Here the FPGA samples on the **next falling edge**, a whole period later:

```text
BCK falls        AK4137 puts out bit n
BCK rises        (a normal receiver would sample here)
BCK falls        FPGA samples bit n, and the AK4137 starts to change to bit n+1
```

At 24.576 MHz half a period is only 20 ns. In this time BCK would have to leave the FPGA,
reach the AK4137, and the data would have to come back. With a whole period there are
40.7 ns (81 ns in 4x mode), less the setup time of the FPGA input. The simulation uses
30 ns for the round trip. Keep the three I2S wires short.

The old bit is still valid at the sampling edge, because the new one needs the round trip
before it reaches the FPGA.

### GW1N-UV4: `i2s_rx.v`

The receiver watches LRCK and does not need to know the length of the slots.

- A register `bitpos` has a single 1 that marks the place of the next bit. It starts at
  the MSB and moves one place to the right with every bit. If `i2s_data` is 1, the marked
  bit is set in the word.
- After 32 bits the 1 has moved out, and further bits are ignored. In shorter slots the
  missing low bits stay 0.
- When LRCK changes, the bit sampled at this moment still belongs to the old word. It is
  added, then the word is complete.
- End of the left word: it goes to `left_hold`. End of the right word: `left` and `right`
  are put out **together**, with `valid`.

After a reset the first frame may be incomplete and is not put out.

### Tang Nano 1K

The FPGA makes LRCK itself, so the position in the frame is known from the clock divider.
This saves logic. The position `pos` counts the BCK periods from 0 to 63:

| `pos` | Bit |
|---|---|
| 1 to 24 | left, MSB to bit 8 |
| 25 to 31, 32 | left, lower 8 bits, ignored |
| 33 to 56 | right, MSB to bit 8 |
| 57 to 63, 0 | right, lower 8 bits, ignored |

Left is handed to the filter at `pos` = 25 and right at 57. The filter processes them one
after the other and gives the results to the transmitter at the same time.

## 5. Step 2: filter and 24 bits

The filter turns one sample pair into 1, 2 or 4 pairs with equal distance, see
[oversampling-filters.md](oversampling-filters.md).

On the GW1N-UV4 `shape_round` then makes 24 bits out of 32, with dither and noise
shaping ([section 7](oversampling-filters.md#7-rounding-dither-noise-shaping-and-clipping)
there). It takes two clocks. On the Tang Nano 1K the words already have 24 bits.

The PCM1704 accepts 24 bit words when its pin 9 (`20BIT`) is open. Pin 10 (`INVERT`) open
means normal polarity. Both have a pull-up in the DAC. Their low level is -5 V, so never
connect them to an FPGA pin.

## 6. Step 3: send to the DACs

![One word to both PCM1704](pcm1704-word.svg)

`pcm1704_tx.v` has one 24 bit shift register per channel and one common bit counter. The
picture starts with the clock in which `valid` is high. The small numbers are the bits.

| Clock | What happens |
|---|---|
| 0 | `valid` is high, both words wait at the inputs |
| 1 | both words are in the shift registers, the counter starts at 24 |
| 1.5 | falling edge of `clk`: the MSB (bit 23) appears on both data pins |
| 2 | rising edge: both DACs take the MSB |
| 2.5 to 24.5 | every falling edge puts out the next bit, every rising edge takes it |
| 13.5 | WCLK goes high, together with bit 11 |
| 25 | both DACs take the LSB (bit 0) |
| 25.5 | WCLK falls: both DACs copy their shift register to the DAC latch |
| 27 | second rising edge after that: both analog outputs change |
| 32 (64) | next `valid` in 2x and 4x mode (in mode "none") |

- **Data and WCLK change on the falling edge of `clk`, the DACs read on the rising edge.**
  This gives half a period, 20 ns, of setup and hold time.
- **The end of the word counts.** The PCM1704 uses the last 24 bits before WCLK falls. The
  8 clocks between two words (40 in mode "none") carry zeros, they are pushed through and
  have no effect.
- **The position of the rising edge of WCLK is not critical.** It only has to be high and
  low for more than one BCLK period. Here WCLK is high for 12 clocks.
- **Both outputs change at the same moment**, because BCLK and WCLK are shared. There is
  no time shift between left and right, although I2S sends them one after the other.
- **The jitter of the analog output comes from `dac_bclk`,** because its rising edge
  changes the output. Jitter of WCLK and data does not matter as long as the limits in
  section 8 are kept. For the lowest jitter, connect BCLK of the DACs to the buffer of the
  oscillator and not to the FPGA pin.

## 7. Example with real bits

One sample pair, sent with silence before and after it. The pictures above show it, from
the simulation of the GW1N-UV4 with `DITHER = 0` and `SHAPE = 0`.

| | Left | Right |
|---|---|---|
| I2S, 32 bit | `A5C3F17E` | `5A3C0E81` |
| Lower 8 bits | `7E` = 126, less than half | `81` = 129, more than half |
| PCM1704, 24 bit, GW1N-UV4 | `A5C3F1`, rounded down | `5A3C0F`, rounded up |
| PCM1704, 24 bit, Tang Nano 1K | `A5C3F1`, cut off | `5A3C0E`, cut off |
| First 8 bits on the data pin | 1 0 1 0 0 1 0 1 | 0 1 0 1 1 0 1 0 |
| Value, full scale = 1 | -0.70 | +0.70 |

Every second sample (2x) or fourth sample (4x) at the DAC is an unchanged input sample, so
these values appear there in all modes. With dither and noise shaping the lowest bits are
different each time: up to 6 LSB from the exact value.

## 8. Timing limits of the PCM1704

Limits from the datasheet, and what this design gives in the ideal case without delays in
the FPGA and on the board:

| Parameter | Limit | Here |
|---|---|---|
| tBCY, BCLK period | at least 40 ns | 40.7 ns |
| tBCH, tBCL, BCLK high and low | at least 14 ns | 20.3 ns |
| tDS, data before rising BCLK | at least 10 ns | 20.3 ns |
| tDH, data after rising BCLK | at least 10 ns | 20.3 ns |
| tWH, rising BCLK to falling WCLK | at least 10 ns | 20.3 ns |
| tWS, falling WCLK to rising BCLK | at least 10 ns | 20.3 ns |
| tWCH, WCLK high | more than one BCLK period | 12 periods |
| tWCL, WCLK low | more than one BCLK period | 20 periods (52 in mode "none") |

- The BCLK period is only 0.7 ns above its limit. Do not use a faster oscillator, the
  maximum is 25 MHz.
- With BCLK from the FPGA pin, clock and data have similar delays, and most of them
  cancel.
- With BCLK directly from the oscillator buffer, data and WCLK come later by the delay
  through the FPGA. About 10 ns are available for this, less the differences between the
  wires. Check it with an oscilloscope.
- The inputs need at least 2.0 V for a high level, so the 3.3 V outputs fit directly.

`pcm1704_model.v` checks all these limits in every simulation.

## 9. Delay from input to output

From the start of the I2S frame that carries a sample to the change of the DAC output for
the same sample, measured in the simulation:

| Mode | GW1N-UV4 | Tang Nano 1K |
|---|---|---|
| none | 94 clocks, 3.8 us | 559 clocks, 22.7 us |
| 2x | 927 clocks, 37.7 us | 559 clocks, 22.7 us |
| 4x | 4705 clocks, 191 us | 2716 clocks, 111 us |

Where it comes from, GW1N-UV4 in mode "none":

| Clocks | For |
|---|---|
| 65 | receive left and right |
| 2 | 32 to 24 bits |
| 27 | send the word until the output changes |

In 2x and 4x mode most of the delay is half the filter length. On the Tang Nano 1K the
sample passes through the memory of the filter in mode "none" too, therefore the delay is
the same as in 2x mode.

## 10. Reset and change of mode

- A change of the mode pins restarts the clock divider, the receiver and the filter. The
  transmitter is not reset: a word on its way to the DACs is completed, so they never get
  half a word. Until new samples arrive, the DACs hold the last value.
- The reset input stops the transmitter too, WCLK and data go low. BCLK continues.
- The change of the I2S rate disturbs the AK4137, so mute the amplifier first, see the
  README.

## 11. Checking with an oscilloscope

Set the trigger to the falling edge of `dac_wclk`.

| Check | Expected, 2x mode |
|---|---|
| `dac_wclk` | 768 kHz, high for 12 BCLK |
| `i2s_lrck` | 384 kHz, one period for two periods of `dac_wclk` |
| Last rising BCLK before WCLK falls | the LSB is stable on the data wires |
| `dac_data_l` and `dac_data_r` | change with the falling BCLK |
| MSB, 23.5 BCLK periods before WCLK falls | follows the sign of the signal: 0 positive, 1 negative |
| Same test signal on both channels | both data wires equal, except the lowest bits (dither) |

Left and right swapped points to LRCK, loud noise instead of music to a wrong I2S format
or word length of the AK4137: it must be 32 bit, I2S, not left justified.

## Drawing the figures again

```sh
python3 docs/i2s_timing.py           # needs iverilog and matplotlib
```

The script simulates the GW1N-UV4 design with the sample pair from section 7 and draws
both figures from the simulated signals.

## Source

Burr-Brown / Texas Instruments, PCM1704 datasheet (SBAS097): serial interface, timing and
control pins.

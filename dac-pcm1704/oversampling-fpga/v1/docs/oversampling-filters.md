# The oversampling filters

How the 2x and 4x filters work, why they are built this way, and how to change
them. Wiring, build and test are in the [README](../README.md). The way from I2S to
the DACs, bit by bit, is in [i2s-to-pcm1704.md](i2s-to-pcm1704.md).

1. [Why oversample](#1-why-oversample)
2. [Overview](#2-overview)
3. [Half-band filters](#3-half-band-filters)
4. [Frequency response](#4-frequency-response)
5. [GW1N-UV4: multiplier and 32 bit](#5-gw1n-uv4-multiplier-and-32-bit)
6. [Tang Nano 1K: no multiplier](#6-tang-nano-1k-no-multiplier)
7. [Rounding, dither, noise shaping and clipping](#7-rounding-dither-noise-shaping-and-clipping)
8. [Delay](#8-delay)
9. [Changing a filter](#9-changing-a-filter)
10. [How it is verified](#10-how-it-is-verified)

All rates are for the 24.576 MHz clock.

## 1. Why oversample

A DAC without a filter repeats the audio spectrum around every multiple of its
sample rate. A 20 kHz tone at a DAC rate of 384 kHz also appears at 364 kHz,
404 kHz and so on. These copies are called images. They are not audible
themselves, but the analog stages have to handle them, and the analog filter has
to remove them.

Oversampling inserts calculated samples between the original ones. This removes
the images in the digital domain up to the new, higher rate. What is left starts
much higher, where a gentle analog filter is enough.

| Mode | DAC rate | First image of 20 kHz | Its level | Droop at 20 kHz |
|---|---|---|---|---|
| none | 384 kHz | 364 kHz | -25 dB | -0.04 dB |
| 2x, 4x | 768 kHz | 748 kHz | -31 dB | -0.01 dB |

Level and droop come from the DAC holding each value for one sample period
(sin(x)/x), before any analog filter.

2x and 4x end at the same DAC rate. They differ in who does the step from 192 to
384 kHz: the AK4137 (2x mode) or the FPGA (4x mode).

## 2. Overview

```mermaid
flowchart LR
    A[AK4137] -->|192 kHz| S1["Stage 1<br/>192 to 384 kHz"]
    S1 -->|384 kHz| S2["Stage 2<br/>384 to 768 kHz"]
    A -->|384 kHz| S2
    A -->|384 kHz| O
    S2 -->|768 kHz| O["Output<br/>24 bit"]
    O --> L[PCM1704 left]
    O --> R[PCM1704 right]
```

| Mode | Path |
|---|---|
| 4x | stage 1, stage 2, output |
| 2x | stage 2, output |
| none | directly to the output |

Two stages need far less calculation than one 4x filter: only stage 1 has to be
steep. After it there is a wide empty gap in the spectrum, so stage 2 can be short.

| | Stage 1, Tang Nano 1K | Stage 2, Tang Nano 1K | Stage 1, GW1N-UV4 | Stage 2, GW1N-UV4 |
|---|---|---|---|---|
| Rates | 192 to 384 kHz | 384 to 768 kHz | 192 to 384 kHz | 384 to 768 kHz |
| Taps (4K - 1) | 63 | 27 | 115 | 51 |
| Different coefficients K | 16 | 7 | 29 | 13 |
| Coefficient bits | 24 | 24 | 32 | 32 |
| Passband, ripple below 0.00001 dB | 70 kHz | 80 kHz | 80 kHz | 112 kHz |
| Stopband starts at | 122 kHz | 304 kHz | 112 kHz | 272 kHz |
| Stopband attenuation | 132 dB | 132 dB | 151 dB | 173 dB |

On the Tang Nano 1K the attenuation is limited by the 24 bit coefficients (23 bits
after the binary point). On the GW1N-UV4 the multiplier is a 36 x 36 block anyway, so
32 bit coefficients (31 after the binary point) cost no extra multiplier. With 24 bits
its stage 1 would reach only 129 dB.

## 3. Half-band filters

Both stages are linear-phase half-band FIR filters. Their response is symmetric
around half the input rate, where it is exactly -6 dB. Two properties save most of
the work:

- Every second coefficient is zero, except the one in the middle. So every second
  output sample is an **unchanged input sample**.
- The others are symmetric, so two samples are added first and share one
  multiplication.

For each input sample `x[n]` a stage gives two output samples:

```text
pass = x[n-K]
mid  = sum over k = 0 .. K-1 of  c[k] * ( x[n-k] + x[n-(2K-1)+k] )
```

`mid` lies exactly halfway between `x[n-K]` and `x[n-K+1]`. The coefficients run
from the outermost `c[0]` to the innermost `c[K-1]`. Stage 2 of the Tang Nano 1K:

| c[0] | c[1] | c[2] | c[3] | c[4] | c[5] | c[6] |
|---|---|---|---|---|---|---|
| 0.000114 | -0.001148 | 0.005996 | -0.021696 | 0.062504 | -0.164961 | 0.619192 |

Used on both sides they add up to 1, so a constant input stays unchanged.

The cost is K multiplications per input sample and channel. A direct calculation
would need 4K - 1 for every output sample.

The price of the half-band shape is the -6 dB at half the input rate: content just
below it is reduced a little and leaves a weak image just above it (see section 4).

## 4. Frequency response

The figure shows the GW1N-UV4.

![Response of the 2x and 4x filters up to 384 kHz](filter-response.svg)

The response of stage 1 repeats at 384 kHz, down to 272 kHz. Stage 2 of the GW1N-UV4
has its stopband from exactly there, so nothing is left of it. On the Tang Nano 1K
stage 2 is not fully closed yet near 287 kHz. Only input content close to 96 kHz can
get there, at least 84 dB down.

![Transition of the two 4x filters](transition-4x.svg)

In 4x mode the input rate is 192 kHz, and content near 96 kHz lies in the
transition. The image of a frequency f appears at 192 kHz - f:

| Content | Tang Nano 1K | Its image | GW1N-UV4 | Its image |
|---|---|---|---|---|
| up to 70 kHz | 0.00 dB | below -130 dB | 0.00 dB | below -150 dB |
| 80 kHz | -0.07 dB | -42 dB | 0.00 dB | below -150 dB |
| 85 kHz | -0.5 dB | -26 dB | -0.02 dB | -55 dB |
| 90 kHz | -1.9 dB | -14 dB | -0.6 dB | -23 dB |

This matters only for recordings with a sample rate of 176.4 or 192 kHz, and only
far above hearing. In 2x mode the input rate is 384 kHz and the transition lies
around 192 kHz, so such recordings pass unchanged.

## 5. GW1N-UV4: multiplier and 32 bit

Module `hb2x_mac` in `hq_os_pcm1704.v`, one instance per stage.

```mermaid
flowchart LR
    I["Input L, R<br/>32 bit"] --> M["Delay line<br/>64 x 64 bit RAM, two copies"]
    M -->|"x[n-k]"| P["Pre-adder<br/>33 bit"]
    M -->|"x[n-(2K-1)+k]"| P
    P --> X["Multiplier<br/>33 x 32 bit"]
    C["Coefficient c[k]"] --> X
    X --> A["Accumulator<br/>71 bit"]
    A --> Q["Round and saturate<br/>32 bit"]
    Q -->|mid| O[Output]
    M -->|"pass = x[n-K]"| O
```

One multiplier per stage calculates both channels one after the other: K clocks
for left, K for right, and 6 clocks for the pipeline and the `pass` sample. The
result must be ready after half an input period, when `mid` is sent on.

| Stage | Clocks needed (2K + 6) | Clocks available |
|---|---|---|
| 1 | 64 | 64 |
| 2 | 32 | 32 |

The accumulator is wide enough for the exact sum. Rounding happens once per stage,
to 32 bits.

## 6. Tang Nano 1K: no multiplier

Module `hb2x_da` in `gw1n_os_pcm1704.v`. The GW1NZ-1 has no multipliers. The filter
uses **distributed arithmetic** instead: it works through the samples bit by bit and
looks up sums of coefficients in a table.

### The idea

A sample is a sum of bits with weights 1, 2, 4 and so on. So the filter sum can be
sorted by bit position: for each position, add the coefficients of those samples
that have a 1 there, then apply the weight. With K coefficients there are only
2^K possible sums per position. They are calculated in advance and stored.

Example with two coefficients, c = (3, 5), and the samples 6 and 3:

| Bit | Weight | 6 = 110 | 3 = 011 | Table gives | Times weight |
|---|---|---|---|---|---|
| 0 | 1 | 0 | 1 | 5 | 5 |
| 1 | 2 | 1 | 1 | 3 + 5 = 8 | 16 |
| 2 | 4 | 1 | 0 | 3 | 12 |
| | | | | **Sum** | **33** |

The direct way gives the same: 3 * 6 + 5 * 3 = 33. In two's complement the top bit
has a negative weight, so its table value is subtracted.

### The hardware

```mermaid
flowchart LR
    I["Input sample<br/>LSB first"] --> D["Delay line RAM<br/>one bit position of<br/>2K samples per word"]
    D -->|2K bits| S["K serial adders"]
    S -->|K bits| T["Table ROM"]
    T -->|25 bit| A["Add, then shift right"]
    A --> A
    A --> Q["Saturate to 24 bit"]
    Q --> O["mid"]
    D -->|"1 bit of x[n-K]"| P["Shift register"] --> O2["pass"]
```

- **Delay line:** each RAM word holds the same bit of the last 2K samples. One read
  gives everything that is needed for one bit position. The new bit is shifted in
  and the word is written back.
- **Serial adders:** they form the K sums `x[n-k] + x[n-(2K-1)+k]` bit by bit, with
  one full adder and one carry flip-flop each.
- **Table:** 2^7 = 128 entries for stage 2. Stage 1 would need 2^16 entries, so its
  coefficients are split into two groups of 8 with 256 entries each, looked up one
  after the other.
- **Accumulator:** instead of shifting the table value left, it shifts the sum
  right. The bits shifted out are final, so nothing is lost: the result equals the
  exact sum, rounded once to 24 bits.

The sum of two 24 bit samples has 25 bits, so a sample takes 25 steps. Left and
right arrive half a period apart and are processed when they arrive.

| Stage | Clocks per sample | Clocks available |
|---|---|---|
| 1, two table lookups per bit | 50 | 64 |
| 2, one lookup per bit | 25 | 32 |

Each stage uses two block RAMs, one for the delay line and one for the table.

## 7. Rounding, dither, noise shaping and clipping

| | Tang Nano 1K | GW1N-UV4 |
|---|---|---|
| Input | 24 bit, lower bits cut off | 32 bit |
| After each stage | rounded to 24 bit | rounded to 32 bit |
| Output | 24 bit, no dither | 24 bit with TPDF dither and noise shaping |

### Dither

Plain rounding makes an error that depends on the signal. For very quiet tones that
is distortion. Dither adds a small random value before rounding, and the error
becomes a constant noise that does not depend on the signal.

`shape_round` in `hq_os_pcm1704.v` adds two independent random numbers of 8 bits
each. Their sum has a triangular distribution of +/- 1 LSB of the 24 bit output:

```text
y = floor( (v + r1 + r2 - 127) / 256 )      v: 32 bit, r1 and r2: 0 to 255
```

The average of `r1 + r2` is 255. The constant -127 removes it and includes the 128
for rounding to the nearest value, so the dither adds no offset.

The random bits come from a 64 bit shift register with feedback (taps 64, 63, 61,
60) that runs at 24.576 MHz. Two output words are at least 32 clocks apart, and one
word pair needs 32 bits. So every sample of both channels gets fresh bits.

Without noise shaping `v` is the input sample `x`, and the noise is spread evenly over
the whole range up to 384 kHz. In the audio band it adds up to about -154 dBFS.

### Noise shaping

The DAC takes 24 bits, so the last 8 bits have to go. But the error made on one sample
is known exactly and can be corrected on the next ones:

```text
v[n] = x[n] - 2 e[n-1] + e[n-2]
y[n] = v[n] + dither, rounded to 24 bits
e[n] = y[n] - v[n]
```

Put together, `y = x + e[n] - 2 e[n-1] + e[n-2]`. The signal passes unchanged, the
error goes through the filter (1 - z^-1)^2. That is zero at DC, very small in the audio
band, and up to 12 dB gain at 384 kHz. The noise is not removed but moved:

| 2x and 4x mode | 0-20 kHz | 0-384 kHz |
|---|---|---|
| Dither only | -154 dBFS | -141 dBFS |
| With noise shaping | -192 dBFS | -134 dBFS |

In mode "none" the DAC runs at 384 kHz and there is less room above the audio band. The
noise there is about -175 dBFS from 0 to 20 kHz.

The output is at most 6 LSB of 24 bits away from the input sample. When it clips at full
scale, the stored error is cleared, so the loop cannot wind up.

The PCM1704 itself has a signal to noise ratio of 112 to 120 dB, so the difference can
be measured in the digital signal but is not expected to be audible.

### Clipping

All stages saturate at full scale, they never wrap around. Calculated samples can
still be higher than the input samples on both sides of them, because the peak of a
wave can lie between two samples:

| Signal | Input rate | Peak above the samples |
|---|---|---|
| 20 kHz tone | 384 kHz | up to 0.1 dB |
| 20 kHz tone | 192 kHz | up to 0.5 dB |

For audio signals this is small. Much higher peaks between samples occur in the
original 44.1 or 48 kHz recording, and those can
already clip in the AK4137. About 3 dB
less digital volume before the AK4137 covers most recordings.

The mathematical worst case, a full scale signal made to fit the coefficients, is
5 dB for stage 2 and 7 dB for stage 1 on the Tang Nano 1K, 6 dB and 8 dB on the
GW1N-UV4.

## 8. Delay

The filters have linear phase: all frequencies are delayed equally, by half the
filter length.

| | Tang Nano 1K | GW1N-UV4 |
|---|---|---|
| Stage 1 | 81 us | 148 us |
| Stage 2 | 17 us | 33 us |
| 4x in total | 98 us | 181 us |

The calculation and the I2S transfer add a few sample periods, which are not
included here.

Linear phase also means that the ringing of a filter lies before and after an
impulse. Here it is at the edge of the filter, near 96 kHz in 4x mode and near
192 kHz in 2x mode, and at most as long as the filter.

## 9. Changing a filter

The filters are described at the top of `hb_filter.py`, one entry per stage:

```python
# Name, K, output rate, passband edge, coefficient bits after the binary point
DA = (("hb_da1.hex", 16, 384e3, 70e3, 23), ("hb_da2.hex", 7, 768e3, 80e3, 23))     # nano1k
HQ = (("HQ1", 29, 384e3, 80e3, 31), ("HQ2", 13, 768e3, 112e3, 31))                 # uv4
```

1. Change K or the passband edge. The stopband starts at half the input rate plus
   the distance from there to the passband edge. A wider passband needs a larger K
   for the same attenuation. Do not change the coefficient bits, they are fixed in the
   Verilog.
2. `python3 hb_filter.py gen` calculates the coefficients, writes the files for the
   FPGA and prints ripple and attenuation.
3. Tang Nano 1K only: set the same `.K()` at `u_hb1` or `u_hb2` in
   `gw1n_os_pcm1704.v`. The GW1N-UV4 takes K from `hq_coefs.vh`.
4. `python3 hb_filter.py check` must end with PASS.
5. `python3 hb_filter.py plot` draws the figures in this document again. The numbers
   in the text have to be changed by hand.

Limits for K:

| | Stage 1 | Stage 2 | Reason |
|---|---|---|---|
| GW1N-UV4 | 29 | 13 | 2K + 6 clocks must fit into half an input period |
| Tang Nano 1K | 16, even | 9 | size of one block RAM for the table |

The GW1N-UV4 already uses the largest possible K. These values and K = 9 for the Tang Nano 1K were tested in
simulation. The Tang Nano 1K is nearly full, a longer stage 2 may not fit there.

The design method is the usual one for half-band filters: `scipy.signal.remez`
designs a filter of length 2K that only has a passband. With zeros in between and
the middle coefficient added it becomes the half-band filter, with the same error
in passband and stopband.

## 10. How it is verified

`hb_filter.py` contains the filters a second time, as an exact integer calculation
in Python. `check` simulates the whole path from the I2S input to a model of the
PCM1704 and compares every output word:

- random samples over the full range, then full scale blocks that force saturation
- a 19 kHz and a 1 kHz tone, whose spectrum is printed
- all three modes, also after switching from another mode
- spacing of the output words and the timing limits of the PCM1704

Without dither every word must be identical, with and without noise shaping. With
dither no word may be more than 1 LSB away from the rounded value, 6 LSB with noise
shaping. The error must have no offset, a variance of 0.25 LSB^2 (the ideal value for
this dither) and no correlation between left and right. With noise shaping this is
tested after undoing the filter (1 - z^-1)^2, which also proves that the error has
exactly this shape.

Not covered: the PLL of the Tang Nano 1K, delays inside the FPGA, and real hardware.

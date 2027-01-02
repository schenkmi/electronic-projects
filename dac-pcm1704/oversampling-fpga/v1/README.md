# AK4137 -> none / 2x / 4x oversampling -> 2x PCM1704 on Gowin FPGAs

| | Sipeed Tang Nano 1K | own board |
|---|---|---|
| FPGA | GW1NZ-LV1QN48C6/I5 | GW1N-UV4QN32C6/I5 |
| Top module | `tang_nano_1k_top` | `gw1n_uv4_top` |
| Filter core | `gw1n_os_pcm1704.v` | `hq_os_pcm1704.v` |
| Word length | 24 bit | 32 bit, TPDF dither and noise shaping to 24 bit at the output |
| 4x filter flat to | 70 kHz | 80 kHz |
| LUT4, flip-flops | 67 %, 61 % | 44 %, 46 % |
| BSRAM, multipliers | 4 of 4, none | 8 of 10, 2 of 4 (36x36) |

All I/O 3.3 V. Modes, clocks and wiring are the same for both.

## Filter selection

Pins for the Tang Nano 1K, in brackets for the GW1N-UV4.

| Jumper to GND | Filter | AK4137 output | PCM1704 | LED |
|---|---|---|---|---|
| none | 2x, 27 [51] taps | 384 kHz | 768 kHz | green |
| pin 34 [32] (`sel_4x_n`) | 4x, 63 [115] + 27 [51] taps | 192 kHz | 768 kHz | blue |
| pin 35 [5] (`sel_1x_n`) | none | 384 kHz | 384 kHz | red |

The FPGA makes the I2S clocks, so the AK4137 follows by itself. Its datasheet
recommends a reset with PDN when the output rate changes: mute the amplifier,
change the jumper, reset the AK4137.

How the filters work and how to change them:
[docs/oversampling-filters.md](docs/oversampling-filters.md).

Images are about 130 dB down, on the GW1N-UV4 about 150 dB. The response is flat to 80 kHz, on the Tang Nano in
4x mode to 70 kHz. Content between that and 96 kHz is not fully filtered in 4x
mode.

## Word length, dither and noise shaping (GW1N-UV4)

`hq_os_pcm1704.v` takes 32 bits from the AK4137 and keeps 32 bits through both
filters. The only reduction to 24 bits is at the output, with TPDF dither (two
independent random numbers of 1 LSB per sample and channel) and second order noise
shaping, which moves the rounding noise out of the audio band. In `gw1n_uv4_top.v`
`DITHER = 0` switches the dither off and `SHAPE = 0` the noise shaping. Switch the
dither of the AK4137 off, so that it is not added twice.

Calculated with a 1 kHz tone of -90, -120 and -135 dBFS, 2x filter:

| | Dither only | Dither and noise shaping |
|---|---|---|
| Noise 0-20 kHz | -154 dBFS | -192 dBFS |
| Noise 0-384 kHz | -141 dBFS | -134 dBFS |

No harmonics stand out of the noise in either case. Without oversampling filter (DAC
at 384 kHz) the shaped noise is about -175 dBFS in the audio band.

For comparison, the PCM1704 itself has a signal to noise ratio of 112 to 120 dB, so
this is not expected to be audible.

## I2S format

MSB first, I2S (one bit delay). The FPGA is the master and makes 64 BCK per
frame, the AK4137 output port is the slave. Set the AK4137 to 32 bit, I2S.

- Tang Nano 1K: small receiver, uses the first 24 bits of each 32 bit slot.
- GW1N-UV4: `i2s_rx.v`, 32 bit, finds the words from the LRCK edges, tested with
  16 to 40 bit slots.

## Clock

The GW1N-UV4 always uses a 24.576 MHz oscillator. Tang Nano 1K:

| `ONBOARD_CLK` | Source | Clock | 768 kHz becomes |
|---|---|---|---|
| 1 (default) | on-board 27 MHz crystal and PLL | 24.000 MHz | 750 kHz |
| 0 | 24.576 MHz oscillator on pin 33 | 24.576 MHz | 768 kHz |

Use 1 for first tests only, the PLL adds jitter.

## Wiring

| Signal | Tang Nano 1K | GW1N-UV4 | Connect to |
|---|---|---|---|
| `clk_ext` | 33 | 4 | 24.576 MHz oscillator, 3.3 V (Tang Nano: only for `ONBOARD_CLK = 0`) |
| `i2s_bck` | 16 | 8 | AK4137 OBICK |
| `i2s_lrck` | 17 | 9 | AK4137 OLRCK |
| `i2s_data` | 18 | 16 | AK4137 SDTO |
| `dac_bclk` | 41 | 17 | both PCM1704, pin 2 |
| `dac_wclk` | 38 | 20 | both PCM1704, pin 7 |
| `dac_data_l` | 39 | 21 | left PCM1704, pin 1 |
| `dac_data_r` | 40 | 22 | right PCM1704, pin 1 |
| `sel_4x_n` | 34 | 32 | open, or GND for 4x |
| `sel_1x_n` | 35 | 5 | open, or GND for no filter |
| `key_rst_n`, `rst_n` | 13 (button) | 1 | reset, active low |
| `led_r_n`, `led_g_n`, `led_b_n` | 9, 11, 10 | 11, 12, 13 | LEDs, active low: none, 2x, 4x |

Tang Nano 1K: the pins are shared with the LCD connector, leave it empty.
GW1N-UV4: JTAG is on pins 24, 25, 27 and 28.

## Gowin IDE

Add the top level, `.cst` and `.sdc` file of the target, `pcm1704_tx.v`, and

- Tang Nano 1K: `gw1n_os_pcm1704.v`. Keep `hb_da1.hex` and `hb_da2.hex` where
  `$readmemh` finds them. The report must show 4 BSRAMs.
- GW1N-UV4: `hq_os_pcm1704.v`, `i2s_rx.v`. Keep `hq_coefs.vh` in the same folder.
  Enable "Use MSPI as regular IO" in the dual-purpose pin settings, the LEDs are on
  these pins. Leave the JTAG pins as JTAG.

## Open source toolchain

### Install (Ubuntu 24.04)

```sh
sudo apt install iverilog gtkwave openfpgaloader python3-venv

python3 -m venv ~/fpga-venv          # about 500 MB
. ~/fpga-venv/bin/activate
pip install yowasp-yosys yowasp-nextpnr-himbaechel-gowin apycula numpy scipy
```

| Tool | Job |
|---|---|
| Icarus Verilog (`iverilog`) | simulation |
| Yosys | synthesis |
| nextpnr-himbaechel | place and route |
| Apycula (`gowin_pack`) | writes the `.fs` bitstream |
| openFPGALoader | loads the board over USB |
| GTKWave | shows waveforms |

In every new terminal:

```sh
. ~/fpga-venv/bin/activate
export YOSYS=yowasp-yosys NEXTPNR=yowasp-nextpnr-himbaechel-gowin
```

Alternative (not tested with this project): unpack a release of
[OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) and source its
`environment` file. The `export` line is then not needed. The simulation
script also needs numpy and scipy.

### Simulate

```sh
python3 hb_filter.py check           # both targets, about 10 minutes, must end with PASS
```

`python3 hb_filter.py plot` draws the figures in `docs/` again (needs
`pip install matplotlib`).

### Build

```sh
./build.sh 1                         # Tang Nano 1K, on-board crystal     -> onboard_clk.fs
./build.sh 0                         # Tang Nano 1K, 24.576 MHz on pin 33 -> ext_clk.fs
./build.sh uv4                       # GW1N-UV4QN32                       -> uv4.fs
```

The Tang Nano 1K is nearly full, about one placement in four fails. The script
then tries the next seed. `bitstream/` contains the result of all three builds.

### Load the board (Tang Nano 1K)

```sh
sudo usermod -aG plugdev $USER       # once, then log out and in, replug the board
openFPGALoader -b tangnano1k onboard_clk.fs      # SRAM, lost at power-off
openFPGALoader -b tangnano1k -f onboard_clk.fs   # internal flash, permanent
```

### Load the board (GW1N-UV4QN32)

Your own board has no USB programmer, so a 3.3 V JTAG adapter is needed, for example
an FT232H or FT2232H module:

| FPGA pin | Signal | FT232H, FT2232H channel A |
|---|---|---|
| 25 | TCK, 4.7 kOhm to GND | AD0 |
| 27 | TDI | AD1 |
| 28 | TDO | AD2 |
| 24 | TMS | AD3 |
| | GND | GND |

Supply the board itself, do not connect the 3.3 V of the adapter.

Connect `MODE1` (pin 23) to GND. It has an internal pull-up, and only with a low level
does the FPGA start from its internal flash at power-on. Leave `RECONFIG_N` (pin 29)
open or pull it up with 4.7 kOhm.

```sh
openFPGALoader -c ft232 --detect                 # must show GW1N-4, idcode 0x0100381b
openFPGALoader -c ft232 -m uv4.fs                # SRAM, lost at power-off
openFPGALoader -c ft232 -f uv4.fs                # internal flash, permanent
```

Use `-c ft2232` for an FT2232H. `openFPGALoader --list-cables` shows all adapters. With
long wires add `--freq 1000000`. `DONE` (pin 30) is high when the FPGA is configured.

### View waveforms

Run the simulation first, it creates the input file `stim.hex`.

```sh
iverilog -g2012 -Ptb_os.OSR=4 -Ptb_os.N=200 -s tb_os -s dump -o wave.vvp \
    tang_nano_1k_top.v gw1n_os_pcm1704.v pcm1704_tx.v pcm1704_model.v \
    tb_os_pcm1704.v dump.v
vvp wave.vvp
gtkwave wave.vcd
```

`OSR` is 1, 2 or 4. The warning "Too many words" is harmless, only the first 200 samples are used.
Signals to start with, in `tb_os`: `bck`, `lrck`, `sd` (I2S), `b` (BCLK),
`w` (WCLK), `dl`, `dr` (DATA).

## Status

In simulation all modes, and switching between them, are bit exact against an
integer model for both targets, on the GW1N-UV4 with `DITHER = 0`, with and without
noise shaping. With dither the error has the ideal mean, variance and channel independence. The PLL is not
simulated. All three builds are placed and routed with the open source tools. Not
tested on hardware.

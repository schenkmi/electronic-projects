// On-board crystal (the PLL output clock is derived from it)
create_clock -name xtal_27m -period 37.037 -waveform {0 18.518} [get_ports {xtal_27m}]
// External 24.576 MHz oscillator
create_clock -name clk_ext -period 40.69 -waveform {0 20.345} [get_ports {clk_ext}]

// 24.576 MHz oscillator
create_clock -name clk_ext -period 40.69 -waveform {0 20.345} [get_ports {clk_ext}]

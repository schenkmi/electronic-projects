// Waveform dump for GTKWave, see README.md
module dump; initial begin $dumpfile("wave.vcd"); $dumpvars(0, tb_os); end endmodule

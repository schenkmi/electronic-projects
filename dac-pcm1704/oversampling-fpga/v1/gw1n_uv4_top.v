// Top level for a Gowin GW1N-UV4QN32C6/I5 with a 24.576 MHz oscillator
//
//   Pin to GND   Filter   AK4137 output   PCM1704
//   none         2x       384 kHz         768 kHz
//   sel_4x_n     4x       192 kHz         768 kHz
//   sel_1x_n     none     384 kHz         384 kHz   (has priority)
`default_nettype none

module gw1n_uv4_top #(
    parameter DITHER = 1,       // 0: round to 24 bits without dither
    parameter SHAPE  = 1        // 0: no noise shaping
) (
    input  wire clk_ext,        // 24.576 MHz, global clock pin
    input  wire rst_n,          // pull-up in the FPGA
    input  wire sel_4x_n,       // pull-up in the FPGA
    input  wire sel_1x_n,       // pull-up in the FPGA
    output wire i2s_bck,
    output wire i2s_lrck,
    input  wire i2s_data,
    output wire dac_bclk,       // or open, and the DACs on the oscillator buffer
    output wire dac_wclk,
    output wire dac_data_l,
    output wire dac_data_r,
    output wire led_r_n,        // no filter
    output wire led_g_n,        // 2x
    output wire led_b_n         // 4x
);
    wire [1:0] mode = !sel_1x_n ? 2'd0 : !sel_4x_n ? 2'd2 : 2'd1;

    hq_os_pcm1704 #(.DITHER(DITHER), .SHAPE(SHAPE)) u_dac (
        .clk(clk_ext), .rst_n(rst_n), .mode(mode),
        .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_data(i2s_data),
        .dac_wclk(dac_wclk), .dac_data_l(dac_data_l), .dac_data_r(dac_data_r));

    assign dac_bclk = clk_ext;
    assign led_r_n  = ~(rst_n && mode == 2'd0);
    assign led_g_n  = ~(rst_n && mode == 2'd1);
    assign led_b_n  = ~(rst_n && mode == 2'd2);
endmodule

`default_nettype wire

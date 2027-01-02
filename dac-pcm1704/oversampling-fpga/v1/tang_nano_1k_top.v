// Board top level for the Sipeed Tang Nano 1K (GW1NZ-LV1QN48C6/I5)
//
//   ONBOARD_CLK = 1 : 27 MHz crystal and PLL, 24.0 MHz. For first tests, the
//                     PLL adds jitter. All rates are 2.3 % lower than below.
//   ONBOARD_CLK = 0 : 24.576 MHz oscillator on pin 33.
//
//   Jumper to GND   Filter   AK4137 output   PCM1704
//   none            2x       384 kHz         768 kHz
//   sel_4x_n        4x       192 kHz         768 kHz
//   sel_1x_n        none     384 kHz         384 kHz   (has priority)
//
// The pitch is right in both cases, the AK4137 converts to any output rate.
`default_nettype none

module tang_nano_1k_top #(
    parameter ONBOARD_CLK = 1
) (
    input  wire xtal_27m,
    input  wire clk_ext,
    input  wire key_rst_n,  // button, pressed = 0
    input  wire sel_4x_n,   // jumper to GND, pull-up in the FPGA
    input  wire sel_1x_n,   // jumper to GND, pull-up in the FPGA
    output wire i2s_bck,
    output wire i2s_lrck,
    input  wire i2s_data,
    output wire dac_bclk,
    output wire dac_wclk,
    output wire dac_data_l,
    output wire dac_data_r,
    output wire led_r_n,
    output wire led_g_n,
    output wire led_b_n
);
    wire clk, clk_ok;
    generate
        if (ONBOARD_CLK) begin : g_pll
            rPLL #(                         // 27 MHz / 9 * 8 = 24 MHz
                .FCLKIN("27"), .DEVICE("GW1NZ-1"),
                .IDIV_SEL(8), .FBDIV_SEL(7), .ODIV_SEL(32)
            ) pll (
                .CLKIN(xtal_27m), .CLKOUT(clk), .LOCK(clk_ok),
                .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(),
                .RESET(1'b0), .RESET_P(1'b0), .CLKFB(1'b0),
                .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
                .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0));
        end else begin : g_ext
            assign clk    = clk_ext;
            assign clk_ok = 1'b1;
        end
    endgenerate

    wire [1:0] mode = !sel_1x_n ? 2'd0 : !sel_4x_n ? 2'd2 : 2'd1;

    gw1n_os_pcm1704 u_dac (
        .clk(clk), .rst_n(key_rst_n & clk_ok), .mode(mode),
        .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_data(i2s_data),
        .dac_wclk(dac_wclk), .dac_data_l(dac_data_l), .dac_data_r(dac_data_r));

    // BCLK through the FPGA. For lowest jitter leave this pin open and wire
    // the 24.576 MHz oscillator buffer to the DACs.
    assign dac_bclk = clk;

    // Mode: red = none, green = 2x, blue = 4x. Dark without PLL lock or in reset.
    wire ok = key_rst_n & clk_ok;
    assign led_r_n = ~(ok && mode == 2'd0);
    assign led_g_n = ~(ok && mode == 2'd1);
    assign led_b_n = ~(ok && mode == 2'd2);
endmodule

`default_nettype wire

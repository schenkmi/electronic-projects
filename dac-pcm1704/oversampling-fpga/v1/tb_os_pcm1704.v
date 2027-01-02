// Testbench for tang_nano_1k_top and (with -DUV4) gw1n_uv4_top, run by hb_filter.py check.
// Reads left/right samples from stim.hex, writes what the DACs put out to out.txt.
`timescale 1ns/1ps
module tb_os;
    parameter OSR = 2;              // 1, 2 or 4
    parameter N = 1000;
    parameter DITHER = 1;           // gw1n_uv4_top only
    parameter SHAPE = 1;            // gw1n_uv4_top only
    parameter SWITCH = 0;           // 1: start in another mode, then switch
    parameter real TDLY = 30.0;     // BCK/LRCK pad -> AK4137 -> data pad, total
    reg clk = 0, rst_n = 0, go = 0;
    reg sel4_n = 1, sel1_n = 1;
    always #20.345 clk = ~clk;      // 24.576 MHz

    wire bck, lrck, b, w, dl, dr;
    reg  sd = 0;
`ifdef UV4
    gw1n_uv4_top #(.DITHER(DITHER), .SHAPE(SHAPE)) dut (
        .clk_ext(clk), .rst_n(rst_n),
`else
    tang_nano_1k_top #(.ONBOARD_CLK(0)) dut (
        .xtal_27m(1'b0), .clk_ext(clk), .key_rst_n(rst_n),
`endif
        .sel_4x_n(sel4_n), .sel_1x_n(sel1_n),
        .i2s_bck(bck), .i2s_lrck(lrck), .i2s_data(sd),
        .dac_bclk(b), .dac_wclk(w), .dac_data_l(dl), .dac_data_r(dr),
        .led_r_n(), .led_g_n(), .led_b_n());

    initial begin
        if (SWITCH) begin           // run silence in the other mode first
            sel4_n = (OSR == 4);
            #200 rst_n = 1;
            #300000;
        end
        sel4_n = (OSR != 4);
        sel1_n = (OSR != 1);
        #200 rst_n = 1;
        #1000 go = 1;
    end

    // AK4137 output port, I2S slave, 32 bit
    reg [63:0] stim [0:N-1];
    initial $readmemh("stim.hex", stim);
    integer idx = -1;
    reg [31:0] sh = 0;
    reg lr_q = 1;
    always @(posedge bck) begin     // the slave samples LRCK on the rising edge
        if (go && lrck !== lr_q) begin
            if (!lrck) idx = idx + 1;
            sh = (idx < 0 || idx >= N) ? 32'd0
               : lrck ? stim[idx][31:0] : stim[idx][63:32];
        end
        lr_q = lrck;
    end
    always @(negedge bck) begin
        sd <= #(TDLY) sh[31]; sh = {sh[30:0], 1'b0};
    end

    wire [23:0] ol, or_; wire ul, ur;
    pcm1704_model ml (b, w, dl, ol, ul);
    pcm1704_model mr (b, w, dr, or_, ur);
    localparam real TOUT = 40.69 * (OSR == 1 ? 64 : 32);
    integer f, gap = 0;
    realtime t = 0;
    initial f = $fopen("out.txt", "w");
    always @(ul) if (go) begin
        #1 $fdisplay(f, "%0d %0d", $signed(ol), $signed(or_));
        if (t > 0 && ($realtime - t < TOUT - 0.01 || $realtime - t > TOUT + 0.01)) gap = gap + 1;
        t = $realtime;
        if (idx >= N + 60) begin
            $display("timing violations %0d, uneven output intervals %0d", ml.errors + mr.errors, gap);
            $fclose(f); $finish(0);
        end
    end
endmodule

// AK4137 (I2S, 32 bit, slave output port) -> oversampling filter -> 2x PCM1704
// 32 bit version with dither, for FPGAs with multipliers, e.g. Gowin GW1N-4.
//
//   mode   filter   AK4137 output   PCM1704    (clk = 24.576 MHz)
//   2'd0   none     384 kHz         384 kHz
//   2'd1   2x       384 kHz         768 kHz
//   2'd2   4x       192 kHz         768 kHz
//
// All calculations keep 32 bits. The only reduction to 24 bits is at the output,
// with TPDF dither and second order noise shaping: the rounding error becomes a
// constant, signal independent noise, most of it far above the audio band.
// Needs i2s_rx.v, pcm1704_tx.v and hq_coefs.vh.
`default_nettype none

module hq_os_pcm1704 #(
    parameter DITHER = 1,         // 0: round without dither (for bit exact tests)
    parameter SHAPE  = 1          // 0: no noise shaping
) (
    input  wire       clk,
    input  wire       rst_n,      // asynchronous, active low
    input  wire [1:0] mode,       // 0 = none, 1 = 2x, 2 = 4x, asynchronous
    output wire       i2s_bck,    // AK4137 OBICK, 64 fs
    output wire       i2s_lrck,   // AK4137 OLRCK, 0 = left
    input  wire       i2s_data,   // AK4137 SDTO
    output wire       dac_wclk,   // PCM1704 pin 7, both
    output wire       dac_data_l, // PCM1704 pin 1, left
    output wire       dac_data_r  // PCM1704 pin 1, right
);
    `include "hq_coefs.vh"

    // Mode: synchronised, held in reset until it was stable for some clocks
    reg [1:0] mode_a, mode_q;
    always @(posedge clk) begin
        mode_a <= mode;
        mode_q <= mode_a;
    end
    reg [3:0] rst_sync = 4'b0000;
    always @(posedge clk or negedge rst_n)
        if (!rst_n)                rst_sync <= 4'b0000;
        else if (mode_a != mode_q) rst_sync <= 4'b0000;
        else                       rst_sync <= {rst_sync[2:0], 1'b1};
    wire rst = ~rst_sync[3];
    wire x1  = (mode_q == 2'd0);
    wire x4  = (mode_q == 2'd2);

    // I2S clocks, 64 BCK per frame. LRCK changes and SDTO is sampled on the
    // falling edge of BCK, so SDTO has a whole BCK period for the round trip.
    reg [6:0] div;
    always @(posedge clk or posedge rst)
        if (rst) div <= 7'd0;
        else     div <= div + 7'd1;
    assign i2s_bck  = x4 ? div[0] : ~clk;
    assign i2s_lrck = x4 ? div[6] : div[5];
    wire   bck_en   = x4 ? div[0] : 1'b1;

    wire [31:0] rx_l, rx_r, s1_l, s1_r, s2_l, s2_r;
    wire        rx_v, s1_v, s2_v;
    i2s_rx #(.DW(32)) u_rx (
        .clk(clk), .rst(rst), .en(bck_en), .lrck(i2s_lrck), .sdata(i2s_data),
        .left(rx_l), .right(rx_r), .valid(rx_v));

    // 192 -> 384 kHz, only used for 4x
    hb2x_mac #(.K(HQ1_K), .COEF(HQ1_COEF), .PER(128)) u_hb1 (
        .clk(clk), .rst(rst), .in_valid(rx_v && x4), .in_l(rx_l), .in_r(rx_r),
        .out_valid(s1_v), .out_l(s1_l), .out_r(s1_r));

    // 384 -> 768 kHz
    hb2x_mac #(.K(HQ2_K), .COEF(HQ2_COEF), .PER(64)) u_hb2 (
        .clk(clk), .rst(rst), .in_valid(x4 ? s1_v : rx_v),
        .in_l(x4 ? s1_l : rx_l), .in_r(x4 ? s1_r : rx_r),
        .out_valid(s2_v), .out_l(s2_l), .out_r(s2_r));

    // Dither source: 64 bit LFSR, one step per clock. Output words are at least
    // 32 clocks apart, so the 32 bits used per word pair are always new ones.
    reg [63:0] lfsr = 64'h1;
    always @(posedge clk)
        lfsr <= {lfsr[62:0], lfsr[63] ^ lfsr[62] ^ lfsr[60] ^ lfsr[59]};

    wire        in_v = x1 ? rx_v : s2_v;
    wire        out_v;
    wire [23:0] out_l, out_r;
    shape_round #(.DITHER(DITHER), .SHAPE(SHAPE)) u_dl (
        .clk(clk), .rst(~rst_n), .in_valid(in_v), .x(x1 ? rx_l : s2_l),
        .r1(lfsr[7:0]), .r2(lfsr[15:8]), .out_valid(out_v), .y(out_l));
    shape_round #(.DITHER(DITHER), .SHAPE(SHAPE)) u_dr (
        .clk(clk), .rst(~rst_n), .in_valid(in_v), .x(x1 ? rx_r : s2_r),
        .r1(lfsr[23:16]), .r2(lfsr[31:24]), .out_valid(), .y(out_r));

    // Not reset by a change of mode: a word on its way to the DACs is completed
    pcm1704_tx u_tx (
        .clk(clk), .rst(~rst_n), .left(out_l), .right(out_r), .valid(out_v),
        .wclk(dac_wclk), .data_l(dac_data_l), .data_r(dac_data_r));
endmodule


// 32 -> 24 bits with TPDF dither and second order noise shaping.
//
//     v = x - 2 e[n-1] + e[n-2]     y = round(v + dither)     e = y - v
//
// so y = x + e[n] - 2 e[n-1] + e[n-2]: the error is filtered with (1 - z^-1)^2,
// which is zero at DC and small in the audio band. r1 + r2 - 255 is triangular,
// +/- 1 output LSB, with zero mean; 128 rounds to nearest. Saturates at full
// scale and then forgets the error, so clipping cannot wind up the loop.
// y is ready two clocks after in_valid.
module shape_round #(
    parameter DITHER = 1,
    parameter SHAPE  = 1
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        in_valid,
    input  wire [31:0] x,
    input  wire [7:0]  r1,
    input  wire [7:0]  r2,
    output reg         out_valid,
    output reg  [23:0] y
);
    reg                v_valid;
    reg  signed [33:0] v;           // in 1/256 output LSB, like x
    reg  signed [9:0]  e1;          // last error, -382 to 383
    reg  signed [12:0] fb;          // e[n-2] - 2 e[n-1]

    wire signed [9:0]  d = DITHER ? $signed({2'b00, r1}) + $signed({2'b00, r2}) - 10'sd127
                                  : 10'sd128;
    wire signed [33:0] s = v + d;
    wire               ovf = (s[33:31] != {3{s[33]}});
    // y - v: what was added minus what is cut off
    wire signed [9:0]  e = d - $signed({2'b00, s[7:0]});

    always @(posedge clk or posedge rst)
        if (rst) begin
            v_valid <= 1'b0;  out_valid <= 1'b0;
            v  <= 34'sd0;     y  <= 24'd0;
            e1 <= 10'sd0;     fb <= 13'sd0;
        end else begin
            v_valid   <= in_valid;
            out_valid <= v_valid;
            if (in_valid) v <= $signed(x) + fb;
            if (v_valid) begin
                y <= ovf ? {s[33], {23{~s[33]}}} : s[31:8];
                if (SHAPE && !ovf) begin
                    e1 <= e;
                    fb <= e1 - (e <<< 1);
                end else begin
                    e1 <= 10'sd0;
                    fb <= 13'sd0;
                end
            end
        end
endmodule


// Stereo half-band 2x interpolator with one multiplier, 32 bit data.
// FIR of length 4K-1 with K different coefficients (32 bit, Q31). Every second output is
// an unchanged input sample, the others are calculated, rounded and saturated.
// in_valid must come every PER clocks exactly, with PER/2 >= 2K + 6, 2K <= 64.
module hb2x_mac #(
    parameter K = 7,
    parameter [K*32-1:0] COEF = 0,  // coefficient k (outermost first) at 32*k
    parameter PER = 64
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        in_valid,
    input  wire [31:0] in_l,
    input  wire [31:0] in_r,
    output reg         out_valid,
    output reg  [31:0] out_l,
    output reg  [31:0] out_r
);
    // Delay line {left, right}, two copies for two read ports
    (* ram_style = "block" *) reg [63:0] mem_a [0:63] /* synthesis syn_ramstyle = "block_ram" */;
    (* ram_style = "block" *) reg [63:0] mem_b [0:63] /* synthesis syn_ramstyle = "block_ram" */;
    integer i;
    initial for (i = 0; i < 64; i = i + 1) begin mem_a[i] = 64'd0; mem_b[i] = 64'd0; end

    reg  [5:0] newest;              // address of the newest sample
    wire [5:0] wr_addr = newest + 6'd1;

    // Sequencer: K products left, K products right, then one plain read
    reg [7:0] cnt;                  // clocks since in_valid, saturates
    reg [5:0] k;
    reg       ch, run;
    always @(posedge clk or posedge rst)
        if (rst) begin
            newest <= 6'd0;
            cnt    <= 8'hff;
            k      <= 6'd0;
            ch     <= 1'b0;
            run    <= 1'b0;
        end else if (in_valid) begin
            newest <= wr_addr;
            cnt    <= 8'd0;
            k      <= 6'd0;
            ch     <= 1'b0;
            run    <= 1'b1;
        end else begin
            if (cnt != 8'hff) cnt <= cnt + 8'd1;
            if (run) begin
                if (k == K-1) begin
                    k   <= 6'd0;
                    ch  <= 1'b1;
                    run <= ~ch;
                end else
                    k <= k + 6'd1;
            end
        end
    wire rd_pass = (cnt == 2*K);

    wire [5:0] addr_a = rd_pass ? newest - (K-1) : newest - k;
    wire [5:0] addr_b = newest - (2*K-1) + k;

    reg [63:0] qa, qb;
    always @(posedge clk) begin
        if (in_valid) mem_a[wr_addr] <= {in_l, in_r};
        qa <= mem_a[addr_a];
    end
    always @(posedge clk) begin
        if (in_valid) mem_b[wr_addr] <= {in_l, in_r};
        qb <= mem_b[addr_b];
    end

    // Pre-adder, multiplier, accumulator
    reg signed [32:0] pre;
    reg signed [31:0] cf;
    reg signed [64:0] prod;
    reg signed [70:0] acc;
    reg  [5:0]  k1;
    reg         ch1, ch2, ch3, ch4, first1, first2, first3, last1, last2, last3;
    wire [31:0] qa_ch = ch1 ? qa[31:0] : qa[63:32];
    wire [31:0] qb_ch = ch1 ? qb[31:0] : qb[63:32];
    always @(posedge clk) begin
        k1 <= k;  ch1 <= ch;
        first1 <= run && (k == 6'd0);
        last1  <= run && (k == K-1);

        pre <= $signed(qa_ch) + $signed(qb_ch);
        cf  <= COEF[32*k1 +: 32];
        ch2 <= ch1;  first2 <= first1;  last2 <= last1;

        prod <= pre * cf;
        ch3  <= ch2;  first3 <= first2;  last3 <= last2;

        acc <= (first3 ? 71'sd0 : acc) + prod;
        ch4 <= ch3;
    end

    // Round to 32 bits and saturate
    wire signed [70:0] rnd = (acc + 71'sd1073741824) >>> 31;
    wire ovf = (rnd[70:31] != {40{rnd[70]}});
    wire [31:0] res = ovf ? {rnd[70], {31{~rnd[70]}}} : rnd[31:0];

    reg        last4, pass1;
    reg [31:0] mid_l, mid_r, pass_l, pass_r;
    always @(posedge clk or posedge rst)
        if (rst) begin
            last4 <= 1'b0;  pass1 <= 1'b0;
            mid_l <= 32'd0;  mid_r <= 32'd0;
            pass_l <= 32'd0; pass_r <= 32'd0;
            out_valid <= 1'b0;
            out_l <= 32'd0; out_r <= 32'd0;
        end else begin
            last4 <= last3;
            pass1 <= rd_pass;
            if (last4 && !ch4) mid_l <= res;
            if (last4 &&  ch4) mid_r <= res;
            if (pass1) {pass_l, pass_r} <= qa;

            out_valid <= 1'b0;
            if (in_valid) begin
                {out_l, out_r} <= {pass_l, pass_r};
                out_valid <= 1'b1;
            end else if (cnt == PER/2 - 1) begin
                {out_l, out_r} <= {mid_l, mid_r};
                out_valid <= 1'b1;
            end
        end
endmodule

`default_nettype wire

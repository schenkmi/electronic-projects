// AK4137 (I2S, 24 bit, slave output port) -> oversampling filter -> 2x PCM1704
// 24 bit version for FPGAs without multipliers, e.g. GW1NZ-1 (uses 4 BSRAMs).
// See hq_os_pcm1704.v for the 32 bit version.
//
//   mode   filter   AK4137 output   PCM1704    (clk = 24.576 MHz)
//   2'd0   none     384 kHz         384 kHz
//   2'd1   2x       384 kHz         768 kHz
//   2'd2   4x       192 kHz         768 kHz
//
// clk is a low jitter oscillator on a global clock pin. It is also the BCLK of
// both PCM1704. A change of mode resets the data path.
// Needs pcm1704_tx.v, hb_da1.hex and hb_da2.hex.
`default_nettype none

module gw1n_os_pcm1704 (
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
    wire rst  = ~rst_sync[3];
    wire x1   = (mode_q == 2'd0);
    wire x4   = (mode_q == 2'd2);

    // I2S clocks, 64 BCK per frame. LRCK changes and SDTO is sampled on the
    // falling edge of BCK, so SDTO has a whole BCK period for the round trip.
    reg [6:0] div;
    always @(posedge clk or posedge rst)
        if (rst) div <= 7'd0;
        else     div <= div + 7'd1;
    assign i2s_bck  = x4 ? div[0] : ~clk;
    assign i2s_lrck = x4 ? div[6] : div[5];
    wire   bck_en   = x4 ? div[0] : 1'b1;

    // I2S receiver. The position in the frame is known, the clocks are made here:
    // MSB at 1 (left) and 33 (right), LSB at 24 and 56. Left and right are handed
    // on one after the other, half a frame apart.
    wire [5:0]  pos = x4 ? div[6:1] : div[5:0];
    reg  [23:0] rx;
    wire        rx_v  = bck_en && !rst && (pos[4:0] == 5'd25);
    wire        rx_ch = pos[5];
    always @(posedge clk)
        if (bck_en && pos[4:0] != 5'd0 && pos[4:0] <= 5'd24)
            rx <= {rx[22:0], i2s_data};

    // 192 -> 384 kHz, 63 taps, only used for 4x
    wire [6:0]  cnt1, cnt2;
    wire [23:0] pass1_l, mid1_l, res1_r, pass2_l, mid2_l, res2_r;
    hb2x_da #(.K(16), .G(2), .PER(128), .ROM("hb_da1.hex")) u_hb1 (
        .clk(clk), .rst(rst), .in_valid(rx_v && x4), .in_ch(rx_ch), .in_data(rx),
        .cnt(cnt1), .pass_l(pass1_l), .mid_l(mid1_l), .res_r(res1_r));

    // Hand on one sample every 32 clocks: L pass, R pass, L mid, R mid
    // at cnt1 = 82, 114, 18, 50. They are stable at these times.
    wire        s1_v  = (cnt1[4:0] == 5'd18);
    wire        s1_ch = cnt1[5];
    wire [23:0] s1    = s1_ch ? res1_r : cnt1[6] ? pass1_l : mid1_l;

    // 384 -> 768 kHz, 27 taps
    hb2x_da #(.K(7), .G(1), .PER(64), .ROM("hb_da2.hex")) u_hb2 (
        .clk(clk), .rst(rst),
        .in_valid(x4 ? s1_v : rx_v), .in_ch(x4 ? s1_ch : rx_ch), .in_data(x4 ? s1 : rx),
        .cnt(cnt2), .pass_l(pass2_l), .mid_l(mid2_l), .res_r(res2_r));

    // Left and right together: unchanged samples at cnt2 = 58, the calculated
    // ones 32 clocks later at 26. Mode 0 uses only the unchanged samples.
    wire half = !cnt2[5];
    wire s2_v = (cnt2[4:0] == 5'd26) && !(x1 && half);
    wire [23:0] s2_l = half ? mid2_l : pass2_l;
    wire [23:0] s2_r = res2_r;

    // Not reset by a change of mode: a word on its way to the DACs is completed
    pcm1704_tx u_tx (
        .clk(clk), .rst(~rst_n),
        .left(s2_l), .right(s2_r), .valid(s2_v),
        .wclk(dac_wclk), .data_l(dac_data_l), .data_r(dac_data_r));
endmodule


// Stereo half-band 2x interpolator, distributed arithmetic, no multiplier.
//
// FIR of length 4K-1 with K different coefficients c[k]:
//     y = sum c[k] * (x[n-k] + x[n-(2K-1)+k])
// The samples are processed bit by bit, LSB first. K serial adders form the K
// sums; their bits address a ROM holding every possible sum of the c[k], and a
// shifting accumulator adds up the ROM values. With G = 2 the ROM has two
// halves, one for k = 0..K/2-1 and one for the rest, read one after the other.
// Low bits that are shifted out are exact: the result equals the full
// precision FIR, rounded to 24 bits and saturated.
//
// in_valid alternates between left (in_ch = 0) and right, exactly PER/2 clocks
// apart, with PER/2 > 25G + 1. cnt counts the clocks since the left sample.
// Per input sample there are two results, first "pass" = the unchanged input
// sample x[n-K], then "mid" = the calculated sample. Left has a register for
// each, right has one for both. They are stable at these values of cnt:
//     pass_l          25G            to  PER + 1
//     mid_l           25G + 3        to  PER + 25G + 2
//     res_r = pass    PER/2 + 25G    to  PER/2 + 25G + 2
//     res_r = mid     PER/2 + 25G + 3  to  PER/2 + PER + 1
module hb2x_da #(
    parameter K     = 7,            // at most 16 and a multiple of G
    parameter G     = 1,            // clocks per bit, 1 or 2
    parameter PER   = 64,           // 64 or 128
    parameter ROM   = "hb_da2.hex"
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        in_valid,
    input  wire        in_ch,
    input  wire [23:0] in_data,
    output reg  [6:0]  cnt,
    output reg  [23:0] pass_l,
    output reg  [23:0] mid_l,
    output reg  [23:0] res_r
);
    localparam T  = 2*K;            // samples in the delay line
    localparam KG = K/G;            // ROM address bits per half
    localparam AW = KG + G - 1;

    // Sequencer: 25 bits per sample (bit 24 = sign extension)
    reg       run, ch, g;
    reg [4:0] b;
    wire      step = (G == 1) || g; // last clock of a bit
    always @(posedge clk or posedge rst)
        if (rst) begin
            cnt <= PER-1;  run <= 1'b0;  ch <= 1'b0;  b <= 5'd0;  g <= 1'b0;
        end else begin
            if (in_valid && !in_ch) cnt <= 7'd0;
            else if (cnt != PER-1)  cnt <= cnt + 7'd1;

            if (in_valid) begin
                run <= 1'b1;  ch <= in_ch;  b <= 5'd0;  g <= 1'b0;
            end else if (run) begin
                g <= (G == 2) && !g;
                if (step) begin
                    b <= b + 5'd1;
                    if (b == 5'd24) run <= 1'b0;
                end
            end
        end

    // Input sample, LSB first
    reg [23:0] si;
    always @(posedge clk)
        if (in_valid)                       si <= in_data;
        else if (run && step && b != 5'd23) si <= {1'b0, si[23:1]};

    // Delay line, bit sliced: word {ch, b} holds bit b of the last T samples.
    // The sign extension (b = 24) needs bit 23 again: it is read a second time
    // and written back only then, so both reads give the same old word.
    (* ram_style = "block" *)
    reg [T-1:0] dly [0:63] /* synthesis syn_ramstyle = "block_ram" */;
    integer i;
    initial for (i = 0; i < 64; i = i + 1) dly[i] = {T{1'b0}};

    // Stage 1: shift the new bit in, write back, serial adders
    reg  [T-1:0] q;
    reg          run1, ch1, g1, step1, din1, lsb1, sgn1;
    reg  [4:0]   b1;                // address in the delay line
    reg          wr1;
    wire [4:0]   ba = (b == 5'd24) ? 5'd23 : b;
    wire [T-1:0] w = {q[T-2:0], din1};
    always @(posedge clk) begin
        q <= dly[{ch, ba}];
        if (run1 && wr1) dly[{ch1, b1}] <= w;
    end
    always @(posedge clk) begin
        ch1   <= ch;
        b1    <= ba;
        wr1   <= step && (b != 5'd23);
        g1    <= g;
        step1 <= step;
        din1  <= si[0];
        lsb1  <= (b == 5'd0);
        sgn1  <= (b == 5'd24);
    end

    wire [K-1:0] u = w[K-1:0];      // x[n-k]
    wire [K-1:0] v;                 // x[n-(2K-1)+k]
    genvar j;
    generate
        for (j = 0; j < K; j = j + 1) begin : g_v
            assign v[j] = w[T-1-j];
        end
    endgenerate
    reg  [K-1:0] carry;
    wire [K-1:0] ci = lsb1 ? {K{1'b0}} : carry;
    wire [K-1:0] s  = u ^ v ^ ci;
    always @(posedge clk)
        if (step1) carry <= (u & v) | (u & ci) | (v & ci);

    // Stage 2: ROM, entry a = sum of c[k] over the bits set in a (Q23)
    wire [AW-1:0] addr;
    generate
        if (G == 2) begin : g_a2
            assign addr = {g1, g1 ? s[K-1:KG] : s[KG-1:0]};
        end else begin : g_a1
            assign addr = s;
        end
    endgenerate
    (* rom_style = "block" *)
    reg [24:0] rom [0:(1<<AW)-1] /* synthesis syn_romstyle = "block_rom" */;
    initial $readmemh(ROM, rom);
    reg signed [24:0] romq;
    reg run2, ch2, step2, sgn2, rnd2;
    always @(posedge clk) romq <= rom[addr];
    always @(posedge clk) begin
        ch2 <= ch1;  step2 <= step1;  sgn2 <= sgn1;
        rnd2 <= step1 && (b1 == 5'd22);
    end

    // Stage 3: add the ROM values of one bit, then halve. The sign bit has
    // negative weight. The extra bit at the bottom carries the rounding constant
    // (half an output LSB) into bit 22. low = the last two bits shifted out =
    // result bits 1 and 0. acc is cleared in the gap between two samples.
    reg  signed [25:0] acc;
    wire signed [26:0] sumx = sgn2 ? $signed({acc, 1'b1}) - $signed({romq, 1'b0})
                                   : $signed({acc, 1'b1}) + $signed({romq, rnd2});
    wire signed [25:0] sum = sumx[26:1];
    reg [1:0] low;
    reg       last3, ch3;
    always @(posedge clk) begin
        if (!run2 && !last3) acc <= 26'sd0;
        else                 acc <= step2 ? {sum[25], sum[25:1]} : sum;
        if (step2) low <= {sum[0], low[1]};
        ch3 <= ch2;
    end
    always @(posedge clk or posedge rst)
        if (rst) {run1, run2, last3} <= 3'b000;
        else     {run1, run2, last3} <= {run, run1, run2 && sgn2 && step2};

    // Stage 4: saturate to 24 bits
    wire signed [27:0] rnd = {acc, low};
    wire        ovf = (rnd[27:23] != {5{rnd[27]}});
    wire [23:0] res = ovf ? {rnd[27], {23{~rnd[27]}}} : rnd[23:0];

    initial {pass_l, mid_l, res_r} = 72'd0;
    wire       shift = run1 && step1 && !sgn1;
    always @(posedge clk) begin
        if (last3 && !ch3) mid_l <= res;
        // centre tap x[n-K], serial
        if (shift && !ch1) pass_l <= {w[K], pass_l[23:1]};
        if (last3 && ch3)       res_r <= res;
        else if (shift && ch1)  res_r <= {w[K], res_r[23:1]};
    end
endmodule

`default_nettype wire

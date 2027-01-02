// Testbench for i2s_rx: random words, slot lengths 16 to 40 bits, clock enable
`timescale 1ns/1ps
module tb_i2s_rx;
    reg clk = 0, rst = 1, lrck = 1, sd = 0, en = 0;
    wire [31:0] left, right; wire valid;
    i2s_rx #(.DW(32)) dut (.clk(clk), .rst(rst), .en(en), .lrck(lrck), .sdata(sd),
                .left(left), .right(right), .valid(valid));
    always #5 clk = ~clk;
    reg [63:0] q [0:1023];
    integer wr = 0, rd = 0, errors = 0, total = 0;
    always @(posedge clk) if (valid) begin
        if (rd >= wr || {left, right} !== q[rd]) errors = errors + 1;
        rd = rd + 1;
    end
    reg carry = 0;                  // one bit delay of I2S
    integer gap = 0;                // idle clocks between two bits
    task put(input ws, input d);
        begin
            @(negedge clk); lrck = ws; sd = d; en = 1;
            if (gap > 0) begin @(negedge clk); en = 0; sd = ~d; repeat (gap-1) @(negedge clk); end
        end
    endtask
    task run(input integer slot, input integer g);
        integer k, i, e0; reg [39:0] l, r; reg [31:0] mask;
        begin
            e0 = errors; rd = 0; wr = 0; gap = g; carry = 0;
            mask = slot >= 32 ? 32'hffffffff : ~(32'hffffffff >> slot);
            rst = 1; en = 0; repeat (3) @(negedge clk); rst = 0;
            for (k = 0; k < 7; k = k+1) put(1, k[0]);       // partial frame
            for (k = 0; k < 300; k = k+1) begin
                l = {$random, $random}; r = {$random, $random};
                q[wr] = {l[39:8] & mask, r[39:8] & mask}; wr = wr + 1;
                for (i = 0; i < slot; i = i+1) begin put(0, carry); carry = l[39-i]; end
                for (i = 0; i < slot; i = i+1) begin put(1, carry); carry = r[39-i]; end
            end
            put(0, carry); @(negedge clk); en = 0; repeat (4) @(negedge clk);
            if (rd != 300) errors = errors + 1;
            $display("i2s_rx, slot %0d bit, %0d clocks per bit: %0d pairs, %0d errors", slot, g+1, rd, errors-e0);
        end
    endtask
    initial begin
        run(16, 0); run(20, 0); run(24, 0); run(25, 0); run(32, 0); run(32, 1); run(40, 2);
        if (errors == 0) $display("RX OK"); else $display("RX FAILED");
        $finish(0);
    end
endmodule

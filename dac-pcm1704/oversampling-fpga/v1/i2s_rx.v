`default_nettype none

// Generic I2S receiver.
//
// Finds the words from the LRCK edges, so the slots can have any length (tested
// with 16 to 40 bits). Words shorter than DW bits are zero padded at the bottom,
// longer ones are cut to DW bits. The first, possibly partial, frame is skipped.
// valid is high for one clock when a left/right pair is complete; left and
// right then stay stable until the next pair.
module i2s_rx #(
    parameter DW = 32               // output word length, at most 32
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          en,        // sample lrck and sdata in this clock
    input  wire          lrck,      // 0 = left
    input  wire          sdata,
    output reg  [DW-1:0] left,
    output reg  [DW-1:0] right,
    output reg           valid
);
    reg           lrck_q;
    reg           locked;           // set at the first start of a left word
    reg  [DW-1:0] bitpos;           // one-hot position of the next bit, 0 = full
    reg  [DW-1:0] sr;
    reg  [DW-1:0] left_hold;

    // Current word including the bit being sampled now
    wire [DW-1:0] word = sr | (bitpos & {DW{sdata}});
    localparam [DW-1:0] MSB = {1'b1, {(DW-1){1'b0}}};

    always @(posedge clk or posedge rst)
        if (rst) begin
            lrck_q    <= 1'b0;
            locked    <= 1'b0;
            bitpos    <= MSB;
            sr        <= {DW{1'b0}};
            left_hold <= {DW{1'b0}};
            left      <= {DW{1'b0}};
            right     <= {DW{1'b0}};
            valid     <= 1'b0;
        end else begin
            valid <= 1'b0;
            if (en) lrck_q <= lrck;
            if (en && lrck != lrck_q) begin
                // I2S one bit delay: this bit still belongs to the old word
                bitpos <= MSB;
                sr     <= {DW{1'b0}};
                if (!lrck_q)
                    left_hold <= word;
                else begin
                    left   <= left_hold;
                    right  <= word;
                    valid  <= locked;
                    locked <= 1'b1;
                end
            end else if (en) begin
                sr     <= word;
                bitpos <= bitpos >> 1;
            end
        end
endmodule

`default_nettype wire

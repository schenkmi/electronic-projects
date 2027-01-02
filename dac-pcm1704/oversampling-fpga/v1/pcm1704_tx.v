`default_nettype none

// PCM1704 transmitter: 24 bits per word, valid at least 26 clk apart.
module pcm1704_tx (
    input  wire        clk,
    input  wire        rst,
    input  wire [23:0] left,
    input  wire [23:0] right,
    input  wire        valid,
    output reg         wclk,
    output reg         data_l,
    output reg         data_r
);
    reg [23:0] sl, sr;
    reg [4:0]  cnt;         // bits left to send

    always @(posedge clk or posedge rst)
        if (rst) begin
            sl  <= 24'd0;
            sr  <= 24'd0;
            cnt <= 5'd0;
        end else if (valid) begin
            sl  <= left;
            sr  <= right;
            cnt <= 5'd24;
        end else if (cnt != 5'd0) begin
            sl  <= {sl[22:0], 1'b0};
            sr  <= {sr[22:0], 1'b0};
            cnt <= cnt - 5'd1;
        end

    // Output registers on the falling edge (place them in the I/O cells).
    // WCLK is high for bits 12..1 and falls half a clock after the LSB.
    always @(negedge clk or posedge rst)
        if (rst) begin
            wclk   <= 1'b0;
            data_l <= 1'b0;
            data_r <= 1'b0;
        end else begin
            wclk   <= (cnt != 5'd0) && (cnt <= 5'd12);
            data_l <= sl[23];
            data_r <= sr[23];
        end
endmodule

`default_nettype wire

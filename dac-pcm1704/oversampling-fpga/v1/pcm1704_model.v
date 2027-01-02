`timescale 1ns/1ps

// Behavioural PCM1704 serial port with datasheet timing checks
module pcm1704_model (input bclk, input wclk, input data,
                      output reg [23:0] out, output reg upd);
    reg [23:0] sh = 0, latch = 0;
    integer n = 9, errors = 0;
    realtime t_r = 0, t_f = 0, t_d = 0, t_wf = 0, t_wr = 0;
    initial begin out = 0; upd = 0; end
    task chk(input ok, input [8*8-1:0] name);
        if (!ok && $realtime > 2000) begin
            errors = errors + 1;
            $display("%0t %m: %0s violated", $realtime, name);
        end
    endtask
    always @(posedge bclk) begin
        chk($realtime - t_r  >= 40, "tBCY");
        chk($realtime - t_f  >= 14, "tBCL");
        chk($realtime - t_d  >= 10, "tDS");
        chk($realtime - t_wf >= 10, "tWS");
        t_r = $realtime;
        sh = {sh[22:0], data};
        if (n < 9) n = n + 1;
        if (n == 2) begin out = latch; upd = ~upd; end // 2nd BCLK after WCLK low
    end
    always @(negedge bclk) begin chk($realtime - t_r >= 14, "tBCH"); t_f = $realtime; end
    always @(data)         begin chk($realtime - t_r >= 10, "tDH");  t_d = $realtime; end
    always @(posedge wclk) begin chk($realtime - t_wf > 40, "tWCL"); t_wr = $realtime; end
    always @(negedge wclk) if (t_wr > 0) begin // skip power-up x->0
        chk($realtime - t_r >= 10, "tWH");
        chk($realtime - t_wr > 40, "tWCH");
        t_wf = $realtime; latch = sh; n = 0;
    end
endmodule

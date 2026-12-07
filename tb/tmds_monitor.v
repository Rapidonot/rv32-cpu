// tmds_monitor.v - testbench part: a DVI receiver, as far as a simulation
// needs one. It looks only at the four wire pairs of the HDMI connector.
//
// It samples the three data pairs on every edge of the testbench's fast
// clock (ten samples per pixel), finds the word boundary the way a real
// receiver does (the four control codes only occur between pixels: twelve
// of them in a row at the same position fix the boundary), and decodes
// each ten-bit word back into eight bits of colour or two control bits,
// with the decode rule of the DVI 1.0 specification (section 3.3.3), which
// is not the encoder's algorithm run backwards but its own, much simpler
// one. The decoded picture leaves on a recovered pixel clock, in the form
// tb/video_capture.v records.
//
// It also checks what a decoder does not need but a cable does:
//   - each pair is differential (n is always the opposite of p);
//   - the clock pair carries one cycle per word, five bit times high and
//     five low, at a constant position relative to the words;
//   - the three channels agree on where the picture is;
//   - channels 1 and 2 send control code 00 between pixels;
//   - every word within the picture is a legal code (the one choice of
//     xor or xnor chaining that the encode rule allows for its byte);
//   - no channel's surplus of ones over zeros leaves +-16 (DC balance).
// A violation ends the simulation with RESULT ERROR.
`default_nettype none

module tmds_monitor (
    input  wire       fast,         // 5 x the pixel clock; bits change on both edges
    input  wire       clk_p,
    input  wire       clk_n,
    input  wire [2:0] d_p,
    input  wire [2:0] d_n,
    output reg        pclk,         // recovered pixel clock
    output reg        locked,
    output reg        de,
    output reg        hsync,
    output reg        vsync,
    output reg  [7:0] r,
    output reg  [7:0] g,
    output reg  [7:0] b
);
    function is_ctl(input [9:0] w);
        is_ctl = w == 10'b1101010100 || w == 10'b0010101011 ||
                 w == 10'b0101010100 || w == 10'b1010101011;
    endfunction

    function [1:0] ctl(input [9:0] w);      // {c1, c0}
        ctl = (w == 10'b1101010100) ? 2'b00 :
              (w == 10'b0010101011) ? 2'b01 :
              (w == 10'b0101010100) ? 2'b10 : 2'b11;
    endfunction

    // DVI 1.0, figure 3-6: undo the inversion, then the xor or xnor chain.
    function [7:0] data(input [9:0] w);
        reg [7:0] m;
        begin
            m = w[9] ? ~w[7:0] : w[7:0];
            data[0] = m[0];
            data[7:1] = w[8] ? (m[7:1] ^ m[6:0]) : ~(m[7:1] ^ m[6:0]);
        end
    endfunction

    // Is w one of the codes an encoder may send for a pixel? Each byte has
    // exactly one legal choice between xor and xnor chaining (DVI 1.0,
    // figure 3-5: xnor if the byte has more than four ones, or exactly four
    // and bit 0 clear), so bit 8 must agree with the decoded byte. A
    // receiver does not need this; a wrong choice still decodes, but is not
    // the code with the fewest transitions.
    function legal(input [9:0] w);
        reg [7:0] d;
        reg [3:0] n;
        integer   k;
        begin
            d = data(w);
            n = 4'd0;
            for (k = 0; k < 8; k = k + 1)
                n = n + {3'd0, d[k]};
            legal = w[8] == !(n > 4'd4 || (n == 4'd4 && !d[0]));
        end
    endfunction

    function [4:0] ones(input [9:0] w);
        integer k;
        begin
            ones = 5'd0;
            for (k = 0; k < 10; k = k + 1)
                ones = ones + {4'd0, w[k]};
        end
    endfunction

    reg [9:0] sh0, sh1, sh2, shc;   // the last ten bits of each pair, oldest in bit 0
    reg [3:0] phase;                // 9: the shift registers hold a whole word
    reg [4:0] run;                  // control codes in a row at the boundary
    reg [9:0] clk_word;
    reg       clk_word_set;
    reg signed [7:0] bias0, bias1, bias2;
    reg       started;              // something other than zeros has been seen
    integer   words;

    wire [9:0] w0 = {d_p[0], sh0[9:1]};
    wire [9:0] w1 = {d_p[1], sh1[9:1]};
    wire [9:0] w2 = {d_p[2], sh2[9:1]};
    wire [9:0] wc = {clk_p,  shc[9:1]};
    wire [1:0] c0 = ctl(w0);        // {vsync, hsync} if w0 is a control code

    initial begin
        sh0 = 0; sh1 = 0; sh2 = 0; shc = 0;
        phase = 0; run = 0; locked = 0; pclk = 0;
        de = 0; hsync = 1; vsync = 1; r = 0; g = 0; b = 0;
        clk_word_set = 0; bias0 = 0; bias1 = 0; bias2 = 0;
        started = 0; words = 0;
    end

    task fail(input [8*64-1:0] what);
        begin
            $display("\nRESULT ERROR DVI output: %0s (word %0d)", what, words);
            $finish;
        end
    endtask

    always @(posedge fast or negedge fast) begin
        sh0 <= w0;
        sh1 <= w1;
        sh2 <= w2;
        shc <= wc;
        if (d_p != 3'b000 || clk_p)
            started <= 1'b1;
        if (started && (d_n != ~d_p || clk_n != !clk_p))
            fail("a pair is not differential");

        if (phase == 4'd4)
            pclk <= 1'b0;

        if (!locked) begin
            // Searching: a control code on channel 0 that is not at the
            // assumed boundary moves the boundary here.
            if (is_ctl(w0)) begin
                if (phase == 4'd9) begin
                    run   <= run + 5'd1;
                    phase <= 4'd0;
                    if (run == 5'd11) begin
                        locked <= 1'b1;
                        hsync  <= c0[0];
                        vsync  <= c0[1];
                    end
                end else begin
                    run   <= 5'd1;
                    phase <= 4'd0;
                end
            end else begin
                if (phase == 4'd9) begin
                    run   <= 5'd0;
                    phase <= 4'd0;
                end else begin
                    phase <= phase + 4'd1;
                end
            end
        end else if (phase != 4'd9) begin
            phase <= phase + 4'd1;
        end else begin
            // A whole word on each channel.
            phase <= 4'd0;
            pclk  <= 1'b1;
            words = words + 1;
            if (is_ctl(w0) != is_ctl(w1) || is_ctl(w0) != is_ctl(w2))
                fail("the channels disagree about data enable");
            if (is_ctl(w0)) begin
                de    <= 1'b0;
                hsync <= c0[0];
                vsync <= c0[1];
                if (ctl(w1) != 2'b00 || ctl(w2) != 2'b00)
                    fail("channel 1 or 2 sends a control code other than 00");
                bias0 <= 8'sd0;
                bias1 <= 8'sd0;
                bias2 <= 8'sd0;
            end else begin
                if (!legal(w0) || !legal(w1) || !legal(w2))
                    fail("a word is not a legal code for any byte");
                de <= 1'b1;
                b  <= data(w0);
                g  <= data(w1);
                r  <= data(w2);
                bias0 <= bias0 + $signed({2'b00, ones(w0), 1'b0}) - 8'sd10;
                bias1 <= bias1 + $signed({2'b00, ones(w1), 1'b0}) - 8'sd10;
                bias2 <= bias2 + $signed({2'b00, ones(w2), 1'b0}) - 8'sd10;
            end
            if (bias0 > 8'sd16 || bias0 < -8'sd16 || bias1 > 8'sd16 || bias1 < -8'sd16 ||
                bias2 > 8'sd16 || bias2 < -8'sd16)
                fail("a channel is not DC balanced");
            // The clock pair: the same word every time, five ones in a row.
            if (!clk_word_set) begin
                clk_word     <= wc;
                clk_word_set <= 1'b1;
                if (ones(wc) != 5'd5 ||
                    !(wc == 10'b0000011111 || wc == 10'b0000111110 || wc == 10'b0001111100 ||
                      wc == 10'b0011111000 || wc == 10'b0111110000 || wc == 10'b1111100000 ||
                      wc == 10'b1111000001 || wc == 10'b1110000011 || wc == 10'b1100000111 ||
                      wc == 10'b1000001111))
                    fail("the clock pair is not five bits high, five low");
            end else if (wc != clk_word) begin
                fail("the clock pair moved against the data");
            end
        end
    end
endmodule

`default_nettype wire

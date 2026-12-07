// tmds_encoder.v - one channel of DVI: 8 bits of colour, or 2 control bits
// outside the picture, to the 10-bit code that goes down the wire.
//
// Written from the encode algorithm of the DVI 1.0 specification (section
// 3.2.2, figure 3-5). Two stages: the first picks XOR or XNOR chaining so
// that the code has few transitions; the second inverts the code or not so
// that, over time, as many ones as zeros are sent (`bias` is the running
// surplus of ones). The output is registered: one clock cycle of delay.
`default_nettype none

module tmds_encoder (
    input  wire       clk,
    input  wire       rst,
    input  wire       de,       // 1: send d; 0: send the control bits
    input  wire [7:0] d,
    input  wire [1:0] c,        // {c1, c0}
    output reg  [9:0] q         // bit 0 is sent first
);
    // Stage 1.
    wire [3:0] ones_d = {3'd0, d[0]} + {3'd0, d[1]} + {3'd0, d[2]} + {3'd0, d[3]} +
                        {3'd0, d[4]} + {3'd0, d[5]} + {3'd0, d[6]} + {3'd0, d[7]};
    wire       use_xnor = ones_d > 4'd4 || (ones_d == 4'd4 && !d[0]);

    // m[i] = m[i-1] xor d[i], or xnor: the xor of d[i:0], inverted for odd i
    // when chaining by xnor. (Written out so that no bit depends on m.)
    wire [8:0] m;
    assign m[0] = d[0];
    assign m[1] = ^d[1:0] ^ use_xnor;
    assign m[2] = ^d[2:0];
    assign m[3] = ^d[3:0] ^ use_xnor;
    assign m[4] = ^d[4:0];
    assign m[5] = ^d[5:0] ^ use_xnor;
    assign m[6] = ^d[6:0];
    assign m[7] = ^d[7:0] ^ use_xnor;
    assign m[8] = !use_xnor;

    // Stage 2. diff = ones minus zeros among m[7:0], -8 to 8.
    wire [3:0] ones_m = {3'd0, m[0]} + {3'd0, m[1]} + {3'd0, m[2]} + {3'd0, m[3]} +
                        {3'd0, m[4]} + {3'd0, m[5]} + {3'd0, m[6]} + {3'd0, m[7]};
    wire signed [5:0] diff   = $signed({1'b0, ones_m, 1'b0}) - 6'sd8;
    wire signed [5:0] two_m8 = m[8] ? 6'sd2 : 6'sd0;
    wire signed [5:0] two_n8 = m[8] ? 6'sd0 : 6'sd2;

    reg  signed [5:0] bias;     // ones sent minus zeros sent so far
    wire              balanced = bias == 6'sd0 || diff == 6'sd0;
    wire              invert   = balanced ? !m[8]
                                          : (bias > 6'sd0) == (diff > 6'sd0);

    always @(posedge clk) begin
        if (rst) begin
            q    <= 10'b1101010100;
            bias <= 6'sd0;
        end else if (!de) begin
            case (c)
                2'b00: q <= 10'b1101010100;
                2'b01: q <= 10'b0010101011;
                2'b10: q <= 10'b0101010100;
                2'b11: q <= 10'b1010101011;
            endcase
            bias <= 6'sd0;
        end else begin
            q <= {invert, m[8], invert ? ~m[7:0] : m[7:0]};
            if (balanced)
                bias <= bias + (m[8] ? diff : -diff);
            else if (invert)
                bias <= bias + two_m8 - diff;
            else
                bias <= bias - two_n8 + diff;
        end
    end
endmodule

`default_nettype wire

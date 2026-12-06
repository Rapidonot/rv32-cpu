// rv32_alu.v - the RV32I arithmetic/logic unit, selected directly by funct3.
`default_nettype none

module rv32_alu (
    input  wire [31:0] a,
    input  wire [31:0] b,
    input  wire [2:0]  funct3,
    input  wire        alt,       // SUB instead of ADD, SRA instead of SRL
    output reg  [31:0] y
);
    wire [4:0]  shamt = b[4:0];
    wire [31:0] sum   = alt ? (a - b) : (a + b);
    wire        lt    = $signed(a) < $signed(b);
    wire        ltu   = a < b;
    wire [31:0] sra   = $signed(a) >>> shamt;
    wire [31:0] srl   = a >> shamt;

    always @* begin
        case (funct3)
            3'b000:  y = sum;
            3'b001:  y = a << shamt;
            3'b010:  y = {31'd0, lt};
            3'b011:  y = {31'd0, ltu};
            3'b100:  y = a ^ b;
            3'b101:  y = alt ? sra : srl;
            3'b110:  y = a | b;
            default: y = a & b;
        endcase
    end
endmodule

`default_nettype wire

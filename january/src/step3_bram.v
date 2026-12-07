// step3_bram.v - ladder step 3: block RAM, tested by a small state machine
// that needs no processor, and reported over the UART.
//
// It contains the SoC's own memories, so that synthesis builds exactly the
// block RAM configurations the processor design depends on:
//
//   RAM   soc/soc_ram.v, 32 KiB: 16 dual-port blocks of 8192 x 2 bits
//   FB    a copy of the framebuffer memory of soc/soc_video.v, 19200 x 4
//         bits: 5 dual-port blocks of 4096 x 4
//   ROM   soc/soc_bootrom.v with the bootloader in it: 2 blocks of 256 x 16
//         (in the 18-bit type), contents fixed in the bitstream
//
// One pass:
//   RAM  A  write every word (a pattern of the address and the pass number)
//        B  read every word back on both ports (the data port and the
//           instruction port) and compare
//        C  write one byte lane of every word with the opposite bits, a
//           different lane from word to word (the write data of the other
//           three lanes is the opposite of what they hold, too, but their
//           write enables are off)
//        D  read back on both ports: that lane must have changed and the
//           other three must not
//   FB   E  write every pixel;  F  read back on both ports
//   ROM  G  add up all 256 words and compare with ROM_SUM, which the build
//           computes from the same hex files the ROM is filled from
// then one line on the UART (115200 baud), always of the same form:
//
//   step3 NNNN RAM=ok   p=- a=0000 g=00000000 w=00000000 FB=ok   p=- a=0000 g=0 w=0 ROM=ok   g=XXXXXXXX w=XXXXXXXX
//
// NNNN is the pass number (hex). After "FAIL" instead of "ok  ", p is the
// phase letter of the first failure in this pass, with a capital for the
// data port and a small letter for the instruction (or picture) port, a its
// address, g what was read and w what was expected. For the ROM, g is the
// sum found and w the sum expected, in every line.
//
// LEDs (lit = 1 below): 0 changes every 4 passes; 1, 2, 3 are lit while RAM,
// FB and ROM have passed every pass so far; 5 is lit once anything failed.
//
// What it proves beyond step 2: block RAM as the open tools build it, in
// the three configurations the SoC uses, holds what is written and returns
// it a cycle later, on both ports; byte lanes are separate; initial
// contents arrive from the bitstream. docs/FPGA.md, "Block RAM", says why
// each of these is in doubt until a board has shown it.
`default_nettype none

module step3_bram #(
    parameter        DIV        = 234,      // 27 MHz / 115200
    parameter        RAM_WORDS  = 8192,
    parameter        RAM_AW     = 13,
    parameter        FB_PIXELS  = 19200,
    parameter        FB_AW      = 15,
    parameter        BOOT_AW    = 8,
    parameter        BOOT_LO    = "build/boot/boot_lo.hex",
    parameter        BOOT_HI    = "build/boot/boot_hi.hex",
    parameter [31:0] ROM_SUM    = 32'd0,    // sum of the ROM's 2**BOOT_AW words
    parameter        PAUSE_BITS = 23        // 2**PAUSE_BITS cycles between passes (0.3 s)
) (
    input  wire       clk,
    output wire       uart_tx,
    output wire [5:0] led_n
);
    // ------------------------------------------------------------ memories
    reg  [15:0] addr;               // word or pixel under test
    reg  [3:0]  ram_wstrb;
    reg  [31:0] ram_wdata;
    reg         ram_en;
    wire [31:0] ram_a, ram_b;

    // The second port of each memory gets an address of its own: the same
    // as the first port's while reading back, another one while the first
    // port writes. With one address on both ports yosys makes a single
    // read port of the two, and the memory is then no longer the
    // dual-port block RAM this step is here to test (it becomes LUT RAM).
    reg         writing;            // a write phase
    wire [14:0] addr2 = writing ? ~addr[14:0] : addr[14:0];

    soc_ram #(.WORDS(RAM_WORDS), .AW(RAM_AW)) ram (
        .clk     (clk),
        .a_addr  (addr2[RAM_AW-1:0]),
        .a_rdata (ram_a),
        .b_en    (ram_en),
        .b_addr  (addr[RAM_AW-1:0]),
        .b_wstrb (ram_wstrb),
        .b_wdata (ram_wdata),
        .b_rdata (ram_b)
    );

    // The framebuffer memory, written as in soc/soc_video.v: one port
    // writes or reads ("no change" on a write), the other only reads.
    (* no_rw_check *) reg [3:0] fb [0:FB_PIXELS-1];
    reg        fb_we;
    reg  [3:0] fb_wdata, fb_cpu, fb_vid;
    always @(posedge clk) begin
        if (fb_we) fb[addr[FB_AW-1:0]] <= fb_wdata;
        else       fb_cpu              <= fb[addr[FB_AW-1:0]];
    end
    always @(posedge clk)
        fb_vid <= fb[addr2[FB_AW-1:0]];

    wire [31:0] rom_q;
    soc_bootrom #(.AW(BOOT_AW), .HEX_LO(BOOT_LO), .HEX_HI(BOOT_HI)) rom (
        .clk   (clk),
        .addr  (addr[BOOT_AW-1:0]),
        .rdata (rom_q)
    );

    // ------------------------------------------------------------ patterns
    reg  [15:0] pass;
    wire [15:0] mix   = addr + {pass[7:0], 8'd0};
    wire [31:0] word  = {mix ^ 16'h5aa5, ~mix[7:0], mix[15:8] ^ mix[7:0]};
    wire [1:0]  lane  = addr[1:0] + pass[1:0];
    wire [31:0] flip  = 32'h0000_00ff << {lane, 3'b000};
    wire [3:0]  pixel = addr[3:0] ^ addr[7:4] ^ addr[11:8] ^ pass[3:0];

    // -------------------------------------------------------------- phases
    localparam [3:0] P_RAM_W = 4'd0, P_RAM_R = 4'd1, P_LANE_W = 4'd2, P_LANE_R = 4'd3,
                     P_FB_W  = 4'd4, P_FB_R  = 4'd5, P_ROM    = 4'd6, P_REPORT = 4'd7,
                     P_PAUSE = 4'd8;
    reg  [3:0]  phase;
    reg         step;               // 0: present the address; 1: look at the data
    reg  [31:0] rom_sum;
    reg  [PAUSE_BITS:0] pause;

    // First failure of this pass, per memory.
    reg         ram_bad, fb_bad, rom_bad;
    reg  [7:0]  ram_ph, fb_ph;
    reg  [15:0] ram_at, fb_at;
    reg  [31:0] ram_got, ram_want;
    reg  [3:0]  fb_got, fb_want;
    // Ever, for the LEDs.
    reg         ram_ever, fb_ever, rom_ever;

    wire [15:0] last = (phase == P_FB_W || phase == P_FB_R) ? FB_PIXELS - 1 :
                       (phase == P_ROM)                     ? (1 << BOOT_AW) - 1 : RAM_WORDS - 1;
    wire        at_end = addr == last;

    always @*
        writing = phase == P_RAM_W || phase == P_LANE_W || phase == P_FB_W;

    // What the RAM must hold in the phase being read.
    wire [31:0] ram_expect = (phase == P_LANE_R) ? word ^ flip : word;

    reg         line_start;         // one cycle: send the report
    wire        line_done;

    initial begin
        addr = 16'd0; pass = 16'd0; phase = P_RAM_W; step = 1'b0;
        ram_en = 1'b0; ram_wstrb = 4'd0; ram_wdata = 32'd0;
        fb_we = 1'b0; fb_wdata = 4'd0;
        rom_sum = 32'd0; pause = 0;
        ram_bad = 1'b0; fb_bad = 1'b0; rom_bad = 1'b0;
        ram_ph = "-"; fb_ph = "-"; ram_at = 16'd0; fb_at = 16'd0;
        ram_got = 32'd0; ram_want = 32'd0; fb_got = 4'd0; fb_want = 4'd0;
        ram_ever = 1'b0; fb_ever = 1'b0; rom_ever = 1'b0;
        line_start = 1'b0;
    end

    task ram_fail(input [7:0] letter, input [31:0] got);
        begin
            if (!ram_bad) begin
                ram_bad  <= 1'b1;
                ram_ph   <= letter;
                ram_at   <= addr;
                ram_got  <= got;
                ram_want <= ram_expect;
            end
            ram_ever <= 1'b1;
        end
    endtask

    task fb_fail(input [7:0] letter, input [3:0] got);
        begin
            if (!fb_bad) begin
                fb_bad  <= 1'b1;
                fb_ph   <= letter;
                fb_at   <= addr;
                fb_got  <= got;
                fb_want <= pixel;
            end
            fb_ever <= 1'b1;
        end
    endtask

    always @(posedge clk) begin
        ram_en     <= 1'b0;
        fb_we      <= 1'b0;
        line_start <= 1'b0;
        case (phase)
            // Writes: the address and data are registered here and reach
            // the memory in the next cycle, when `addr` still holds; then
            // the address moves on.
            P_RAM_W, P_LANE_W, P_FB_W: begin
                if (!step) begin
                    ram_en    <= phase != P_FB_W;
                    ram_wstrb <= (phase == P_RAM_W) ? 4'b1111 : (4'b0001 << lane);
                    // In the lane phase the other three lanes carry the
                    // opposite of what they hold: if they were written
                    // too, phase D would see it.
                    ram_wdata <= (phase == P_RAM_W) ? word : ~word;
                    fb_we     <= phase == P_FB_W;
                    fb_wdata  <= pixel;
                    step      <= 1'b1;
                end else begin
                    step <= 1'b0;
                    addr <= at_end ? 16'd0 : addr + 16'd1;
                    if (at_end)
                        phase <= phase + 4'd1;
                end
            end
            // Reads: the memories read `addr` in every cycle, so one cycle
            // after it changed their outputs belong to it.
            P_RAM_R, P_LANE_R, P_FB_R, P_ROM: begin
                if (!step) begin
                    step <= 1'b1;
                end else begin
                    step <= 1'b0;
                    // Written as "equal, else fail" so that in simulation
                    // an unknown value (a word that was never written)
                    // fails too.
                    if (phase == P_RAM_R || phase == P_LANE_R) begin
                        if (ram_b == ram_expect) begin
                            if (ram_a == ram_expect) begin
                            end else
                                ram_fail(phase == P_RAM_R ? "b" : "d", ram_a);
                        end else
                            ram_fail(phase == P_RAM_R ? "B" : "D", ram_b);
                    end else if (phase == P_FB_R) begin
                        if (fb_cpu == pixel) begin
                            if (fb_vid == pixel) begin
                            end else
                                fb_fail("f", fb_vid);
                        end else
                            fb_fail("F", fb_cpu);
                    end else begin
                        rom_sum <= rom_sum + rom_q;
                    end
                    addr <= at_end ? 16'd0 : addr + 16'd1;
                    if (at_end)
                        phase <= phase + 4'd1;
                end
            end
            P_REPORT: begin
                if (!step) begin
                    if (rom_sum != ROM_SUM) begin
                        rom_bad  <= 1'b1;
                        rom_ever <= 1'b1;
                    end
                    line_start <= 1'b1;
                    step       <= 1'b1;
                end else if (line_done && !line_start) begin
                    step  <= 1'b0;
                    phase <= P_PAUSE;
                    pause <= 0;
                end
            end
            default: begin              // P_PAUSE, then the next pass
                pause <= pause + 1'b1;
                if (pause[PAUSE_BITS]) begin
                    phase   <= P_RAM_W;
                    pass    <= pass + 16'd1;
                    rom_sum <= 32'd0;
                    ram_bad <= 1'b0;
                    fb_bad  <= 1'b0;
                    rom_bad <= 1'b0;
                    ram_ph  <= "-";
                    fb_ph   <= "-";
                    ram_at  <= 16'd0;
                    fb_at   <= 16'd0;
                    ram_got <= 32'd0;  ram_want <= 32'd0;
                    fb_got  <= 4'd0;   fb_want  <= 4'd0;
                end
            end
        endcase
    end

    // -------------------------------------------------------------- report
    function [7:0] hex(input [3:0] n);
        hex = (n < 4'd10) ? 8'h30 + {4'd0, n} : 8'h57 + {4'd0, n};
    endfunction
    function [31:0] hex4(input [15:0] v);
        hex4 = {hex(v[15:12]), hex(v[11:8]), hex(v[7:4]), hex(v[3:0])};
    endfunction
    function [63:0] hex8(input [31:0] v);
        hex8 = {hex4(v[31:16]), hex4(v[15:0])};
    endfunction

    localparam LEN = 112;
    wire [8*LEN-1:0] line = {
        "step3 ", hex4(pass),
        " RAM=", ram_bad ? "FAIL" : "ok  ", " p=", ram_ph, " a=", hex4(ram_at),
        " g=", hex8(ram_got), " w=", hex8(ram_want),
        " FB=", fb_bad ? "FAIL" : "ok  ", " p=", fb_ph, " a=", hex4(fb_at),
        " g=", hex(fb_got), " w=", hex(fb_want),
        " ROM=", rom_bad ? "FAIL" : "ok  ", " g=", hex8(rom_sum), " w=", hex8(ROM_SUM),
        8'h0d, 8'h0a
    };

    reg  [6:0] pos;                 // next character; LEN: none
    reg        tx_send;
    reg  [7:0] tx_data;
    wire       tx_busy;
    initial begin
        pos = LEN; tx_send = 1'b0; tx_data = 8'd0;
    end
    assign line_done = pos == LEN && !tx_busy && !tx_send;

    always @(posedge clk) begin
        tx_send <= 1'b0;
        if (line_start) begin
            pos <= 7'd0;
        end else if (pos != LEN && !tx_busy && !tx_send) begin
            tx_send <= 1'b1;
            tx_data <= line[8*(LEN-1-pos) +: 8];
            pos     <= pos + 7'd1;
        end
    end

    kit_uart_tx #(.DIV(DIV)) u_tx (.clk(clk), .send(tx_send), .data(tx_data), .busy(tx_busy),
                                   .tx(uart_tx));

    assign led_n = ~{ram_ever || fb_ever || rom_ever, 1'b0, !rom_ever, !fb_ever, !ram_ever, pass[2]};
endmodule

`default_nettype wire

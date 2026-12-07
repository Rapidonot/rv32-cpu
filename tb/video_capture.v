// video_capture.v - testbench part: what a monitor on the SoC's video output
// would see, written to text files that scripts/video.py reads.
//
// It watches the picture signals as a display does, knowing nothing about
// the framebuffer. A frame runs from one falling edge of vsync to the next.
// When `arm` has been pulsed, the next whole frame is written to
//     <prefix>NNNN.txt       (+frames=<prefix>; NNNN counts from 0000)
// as one line per event, with the clock cycle since the frame's start:
//     h0 <c> / h1 <c>   hsync fell / rose
//     v0 <c> / v1 <c>   vsync fell / rose
//     d1 <c>            data enable rose
//     p <n>:<rrggbb> ...   the pixels of the line, as runs of n equal pixels
//     d0 <c>            data enable fell
//     end <c>           the next frame starts
// So the files hold the timing as well as the picture, and the script
// checks both. Without +frames nothing is written. `busy` lets the testbench
// keep the simulation running until a frame that was asked for is complete.
`default_nettype none

module video_capture (
    input wire       clk,
    input wire       rst,
    input wire       arm,
    input wire       de,
    input wire       hsync,
    input wire       vsync,
    input wire [7:0] r,
    input wire [7:0] g,
    input wire [7:0] b,
    output wire      busy       // a frame is awaited or being written
);
    reg [8191:0] prefix;
    reg [8191:0] name;
    reg          enabled;
    integer      fd, count;
    reg          armed, capturing;
    reg          de_q, hsync_q, vsync_q;
    reg [31:0]   cyc;                   // cycles since the frame started
    reg [23:0]   run_rgb;
    reg [31:0]   run_len;

    assign busy = armed || capturing;

    initial begin
        enabled   = 0;
        fd        = 0;
        count     = 0;
        armed     = 0;
        capturing = 0;
        if ($value$plusargs("frames=%s", prefix))
            enabled = 1;
    end

    always @(posedge clk) begin
        de_q    <= de;
        hsync_q <= hsync;
        vsync_q <= vsync;
        if (rst) begin
            armed     <= 1'b0;
            capturing <= 1'b0;
            cyc       <= 32'd0;
            run_len   <= 32'd0;
        end else begin
            cyc <= cyc + 32'd1;
            if (arm && enabled)
                armed <= 1'b1;

            if (capturing && de && !de_q)
                $fwrite(fd, "d1 %0d\np", cyc);

            // The pixels of a line, as runs.
            if (capturing && de) begin
                if (run_len != 32'd0 && run_rgb == {r, g, b}) begin
                    run_len <= run_len + 32'd1;
                end else begin
                    if (run_len != 32'd0)
                        $fwrite(fd, " %0d:%06x", run_len, run_rgb);
                    run_rgb <= {r, g, b};
                    run_len <= 32'd1;
                end
            end

            if (capturing) begin
                if (!de && de_q) begin
                    if (run_len != 32'd0)
                        $fwrite(fd, " %0d:%06x", run_len, run_rgb);
                    $fwrite(fd, "\nd0 %0d\n", cyc);
                    run_len <= 32'd0;
                end
                if (hsync != hsync_q)
                    $fwrite(fd, "h%0d %0d\n", hsync, cyc);
                if (vsync && !vsync_q)
                    $fwrite(fd, "v1 %0d\n", cyc);
            end

            // A frame boundary.
            if (!vsync && vsync_q) begin
                cyc <= 32'd1;
                if (capturing) begin
                    $fwrite(fd, "end %0d\n", cyc);
                    $fclose(fd);
                    capturing <= 1'b0;
                    count = count + 1;
                end
                if (armed || (arm && enabled)) begin
                    $sformat(name, "%0s%04d.txt", prefix, count);
                    fd = $fopen(name, "w");
                    $fwrite(fd, "v0 0\n");
                    if (!hsync && hsync_q)
                        $fwrite(fd, "h0 0\n");
                    capturing <= 1'b1;
                    armed     <= 1'b0;
                    run_len   <= 32'd0;
                end
            end
        end
    end
endmodule

`default_nettype wire

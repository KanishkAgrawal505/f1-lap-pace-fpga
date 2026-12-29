`timescale 1ns / 1ps
// tb_mlp_serial.v
// Feeds every vector in x_test.hex to the DUT and compares against
// h_expected.hex (hidden layer) and y_expected.hex (final output).
// Goal: 0 mismatches.
//
// Run from the folder that contains the .hex files (or give absolute paths).

module tb_mlp_serial;

    parameter integer NV = 200;   // n_test_vectors in config.json

    reg         clk = 0;
    reg         rst_n = 0;
    reg         start = 0;
    reg  [47:0] x_flat = 0;
    wire        done;
    wire signed [31:0] y_out;

    mlp_serial dut (.clk(clk), .rst_n(rst_n), .start(start),
                    .x_flat(x_flat), .done(done), .y_out(y_out));

    always #5 clk = ~clk;   // 100 MHz

    reg        [7:0]  x_mem [0:6*NV-1];
    reg signed [7:0]  h_mem [0:4*NV-1];
    reg signed [31:0] y_mem [0:NV-1];

    integer v, j, cycles, y_err, h_err, first_fail;

    initial begin
        $readmemh("x_test.hex", x_mem);
        $readmemh("h_expected.hex", h_mem);
        $readmemh("y_expected.hex", y_mem);
        y_err = 0; h_err = 0; first_fail = -1;

        repeat (4) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        for (v = 0; v < NV; v = v + 1) begin
            for (j = 0; j < 6; j = j + 1)
                x_flat[8*j +: 8] = x_mem[6*v + j];
            start = 1;
            @(posedge clk);
            start = 0;

            cycles = 1;
            while (!done && cycles < 200) begin
                @(posedge clk);
                cycles = cycles + 1;
            end
            if (cycles >= 200) begin
                $display("TIMEOUT on vector %0d", v);
                $finish;
            end

            for (j = 0; j < 4; j = j + 1)
                if (dut.h_reg[j] !== h_mem[4*v + j]) begin
                    h_err = h_err + 1;
                    if (first_fail < 0) first_fail = v;
                    if (h_err <= 5)
                        $display("H MISMATCH vec %0d neuron %0d: got %0d expected %0d",
                                 v, j, dut.h_reg[j], h_mem[4*v + j]);
                end

            if (y_out !== y_mem[v]) begin
                y_err = y_err + 1;
                if (first_fail < 0) first_fail = v;
                if (y_err <= 5)
                    $display("Y MISMATCH vec %0d: got %0d expected %0d",
                             v, y_out, y_mem[v]);
            end
            @(posedge clk);   // let done fall before the next start
        end

        $display("--------------------------------------------");
        $display("Vectors: %0d | hidden mismatches: %0d | output mismatches: %0d",
                 NV, h_err, y_err);
        $display("Cycles from start to done: %0d", cycles);
        if (h_err == 0 && y_err == 0) $display("PASS");
        else                          $display("FAIL (first bad vector: %0d)", first_fail);
        $finish;
    end

endmodule

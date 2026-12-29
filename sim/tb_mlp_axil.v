`timescale 1ns / 1ps
// Drives mlp_axil through AXI4-Lite exactly as the ARM would, and compares the
// result of every vector in x_test.hex against y_expected.hex.
module tb_mlp_axil;
    parameter integer NV = 200;

    reg clk = 0, rstn = 0;
    reg  [4:0]  awaddr = 0; reg awvalid = 0; wire awready;
    reg  [31:0] wdata = 0;  reg [3:0] wstrb = 4'hF; reg wvalid = 0; wire wready;
    wire [1:0]  bresp; wire bvalid; reg bready = 0;
    reg  [4:0]  araddr = 0; reg arvalid = 0; wire arready;
    wire [31:0] rdata; wire [1:0] rresp; wire rvalid; reg rready = 0;

    mlp_axil dut (
        .s_axi_aclk(clk), .s_axi_aresetn(rstn),
        .s_axi_awaddr(awaddr), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready));

    always #5 clk = ~clk;

    task axi_write(input [4:0] a, input [31:0] d);
        begin
            @(posedge clk); #1; awaddr = a; awvalid = 1; wdata = d; wvalid = 1; bready = 1;
            @(posedge clk);
            while (!(awready && wready)) @(posedge clk);
            #1; awvalid = 0; wvalid = 0;
            @(posedge clk);
            while (!bvalid) @(posedge clk);
            #1; bready = 0;
        end
    endtask

    task axi_read(input [4:0] a, output [31:0] d);
        begin
            @(posedge clk); #1; araddr = a; arvalid = 1; rready = 1;
            @(posedge clk);
            while (!(arready && arvalid)) @(posedge clk);
            #1; arvalid = 0;
            @(posedge clk);
            while (!rvalid) @(posedge clk);
            d = rdata;
            #1; rready = 0;
        end
    endtask

    reg        [7:0]  x_mem [0:6*NV-1];
    reg signed [31:0] y_mem [0:NV-1];
    reg [31:0] st, yv, xl;
    integer v, polls, err, total_polls;

    initial begin
        $readmemh("x_test.hex", x_mem);
        $readmemh("y_expected.hex", y_mem);
        err = 0; total_polls = 0;
        repeat (5) @(posedge clk);
        rstn = 1;
        repeat (3) @(posedge clk);

        // register read-back sanity check
        axi_write(5'h08, 32'hA1B2C3D4);
        axi_read (5'h08, xl);
        if (xl !== 32'hA1B2C3D4) begin err = err + 1; $display("X_LO read-back failed: %h", xl); end
        axi_read (5'h04, st);
        if (st !== 32'd0) begin err = err + 1; $display("STATUS after reset should be 0, got %h", st); end

        for (v = 0; v < NV; v = v + 1) begin
            axi_write(5'h08, {x_mem[6*v+3], x_mem[6*v+2], x_mem[6*v+1], x_mem[6*v+0]});
            axi_write(5'h0C, {16'd0, x_mem[6*v+5], x_mem[6*v+4]});
            axi_write(5'h00, 32'd1);                         // start
            polls = 0;
            st = 0;
            while (!st[0] && polls < 200) begin
                axi_read(5'h04, st);
                polls = polls + 1;
            end
            total_polls = total_polls + polls;
            if (!st[0]) begin $display("TIMEOUT on vector %0d", v); $finish; end
            axi_read(5'h10, yv);
            if (yv !== y_mem[v]) begin
                err = err + 1;
                if (err <= 5) $display("MISMATCH vec %0d: got %0d expected %0d", v, $signed(yv), y_mem[v]);
            end
        end

        axi_read(5'h04, st);
        if (st[1] !== 1'b0 || st[0] !== 1'b1) begin err = err + 1; $display("final STATUS should be done, not busy: %h", st); end

        $display("--------------------------------------------");
        $display("AXI-Lite test: %0d vectors, %0d errors, avg %0d status polls per prediction",
                 NV, err, total_polls / NV);
        if (err == 0) $display("PASS"); else $display("FAIL");
        $finish;
    end
endmodule

// mlp_axil.v  -  AXI4-Lite slave wrapper around mlp_serial (v3)
//
// Register map (32-bit, byte offsets):
//   0x00 CTRL    W   bit0 = 1 -> start a prediction (self-clearing; ignored if busy)
//   0x04 STATUS  R   bit0 = done (stays 1 until the next start), bit1 = busy
//   0x08 X_LO    R/W {x3, x2, x1, x0}   (x0 in bits [7:0])
//   0x0C X_HI    R/W {16'b0, x5, x4}
//   0x10 Y       R   signed int32 result (raw; divide by output_to_seconds_divisor)
//
// Feature order: x0..x5 = TyreLife, race_progress, past_slope, SOFT, MEDIUM, HARD
// Usage: write X_LO, X_HI, then CTRL=1, poll STATUS bit0, read Y.

module mlp_axil (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 s_axi_aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF S_AXI, ASSOCIATED_RESET s_axi_aresetn" *)
    input  wire        s_axi_aclk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 s_axi_aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire        s_axi_aresetn,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWADDR" *)  input  wire [4:0]  s_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWVALID" *) input  wire        s_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWREADY" *) output reg         s_axi_awready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WDATA" *)   input  wire [31:0] s_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WSTRB" *)   input  wire [3:0]  s_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WVALID" *)  input  wire        s_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WREADY" *)  output reg         s_axi_wready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BRESP" *)   output wire [1:0]  s_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BVALID" *)  output reg         s_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BREADY" *)  input  wire        s_axi_bready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARADDR" *)  input  wire [4:0]  s_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARVALID" *) input  wire        s_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARREADY" *) output reg         s_axi_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RDATA" *)   output reg  [31:0] s_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RRESP" *)   output wire [1:0]  s_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RVALID" *)  output reg         s_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RREADY" *)  input  wire        s_axi_rready
);

    assign s_axi_bresp = 2'b00;   // OKAY
    assign s_axi_rresp = 2'b00;   // OKAY

    reg  [31:0] x_lo;
    reg  [15:0] x_hi;
    reg         start_r;
    reg         done_s;
    reg         busy;

    wire        core_done;
    wire signed [31:0] core_y;

    mlp_serial core (
        .clk   (s_axi_aclk),
        .rst_n (s_axi_aresetn),
        .start (start_r),
        .x_flat({x_hi, x_lo}),
        .done  (core_done),
        .y_out (core_y)
    );

    // ---------------- write channel ----------------
    wire wr_fire = s_axi_awready && s_axi_awvalid && s_axi_wready && s_axi_wvalid;

    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            s_axi_awready <= 1'b0;
            s_axi_wready  <= 1'b0;
            s_axi_bvalid  <= 1'b0;
            x_lo    <= 32'd0;
            x_hi    <= 16'd0;
            start_r <= 1'b0;
        end else begin
            start_r <= 1'b0;

            if (!s_axi_awready && !s_axi_wready && s_axi_awvalid && s_axi_wvalid && !s_axi_bvalid) begin
                s_axi_awready <= 1'b1;
                s_axi_wready  <= 1'b1;
            end else begin
                s_axi_awready <= 1'b0;
                s_axi_wready  <= 1'b0;
            end

            if (wr_fire) begin
                s_axi_bvalid <= 1'b1;
                case (s_axi_awaddr[4:2])
                    3'd0: start_r <= s_axi_wdata[0] & ~busy;
                    3'd2: x_lo <= s_axi_wdata;
                    3'd3: x_hi <= s_axi_wdata[15:0];
                    default: ;
                endcase
            end else if (s_axi_bready && s_axi_bvalid) begin
                s_axi_bvalid <= 1'b0;
            end
        end
    end

    // ---------------- status ----------------
    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            done_s <= 1'b0;
            busy   <= 1'b0;
        end else if (start_r) begin
            done_s <= 1'b0;
            busy   <= 1'b1;
        end else if (core_done) begin
            done_s <= 1'b1;
            busy   <= 1'b0;
        end
    end

    // ---------------- read channel ----------------
    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            s_axi_arready <= 1'b0;
            s_axi_rvalid  <= 1'b0;
            s_axi_rdata   <= 32'd0;
        end else begin
            if (!s_axi_arready && s_axi_arvalid && !s_axi_rvalid) s_axi_arready <= 1'b1;
            else                                                  s_axi_arready <= 1'b0;

            if (s_axi_arready && s_axi_arvalid) begin
                s_axi_rvalid <= 1'b1;
                case (s_axi_araddr[4:2])
                    3'd0:    s_axi_rdata <= 32'd0;
                    3'd1:    s_axi_rdata <= {30'd0, busy, done_s};
                    3'd2:    s_axi_rdata <= x_lo;
                    3'd3:    s_axi_rdata <= {16'd0, x_hi};
                    3'd4:    s_axi_rdata <= core_y;
                    default: s_axi_rdata <= 32'd0;
                endcase
            end else if (s_axi_rvalid && s_axi_rready) begin
                s_axi_rvalid <= 1'b0;
            end
        end
    end

endmodule

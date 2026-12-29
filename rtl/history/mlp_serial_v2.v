// mlp_serial.v
// int8 MLP, 6 inputs -> 4 hidden (ReLU) -> 1 output, ONE shared MAC.
// Bit-exact with the Python int_predict() golden model.
//
// Latency: 4*(6+3) + (4+1) + 1 = 42 cycles from the start pulse to done.
// (Timing fix: the rescale step is split over 3 cycles A/B/C so it meets 100 MHz.)
//
// Input order (x[0] .. x[5]):
//   TyreLife, race_progress, past_slope, SOFT, MEDIUM, HARD
// x_flat packs x[0] in bits [7:0], x[1] in [15:8], ... x[5] in [47:40].
//
// Weight files (one hex value per line, from the Colab export):
//   w1.hex 24 lines, neuron-major: neuron 0's 6 weights, then neuron 1's, ...
//   w2.hex 4 lines, b1.hex 4 lines (32-bit), b2.hex 1 line (32-bit)

module mlp_serial #(
    parameter integer M_INT = 6998,   // from config.json
    parameter integer SHIFT = 20,     // from config.json
    parameter W1_FILE = "w1.hex",
    parameter W2_FILE = "w2.hex",
    parameter B1_FILE = "b1.hex",
    parameter B2_FILE = "b2.hex"
) (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               start,    // 1-cycle pulse; x_flat is latched on it
    input  wire        [47:0] x_flat,
    output wire               done,     // high for 1 cycle when y_out is valid
    output reg  signed [31:0] y_out     // raw int32 (divide by s_h*s_w2 for seconds)
);

    // ---------------- parameters (ROMs, filled from hex files) ----------------
    reg signed  [7:0] w1_mem [0:23];
    reg signed  [7:0] w2_mem [0:3];
    reg signed [31:0] b1_mem [0:3];
    reg signed [31:0] b2_mem [0:0];

    initial begin
        $readmemh(W1_FILE, w1_mem);
        $readmemh(W2_FILE, w2_mem);
        $readmemh(B1_FILE, b1_mem);
        $readmemh(B2_FILE, b2_mem);
    end

    // ---------------- state ----------------
    localparam [2:0] S_IDLE   = 3'd0,
                     S_L1     = 3'd1,   // layer-1 MACs
                     S_L1_A   = 3'd2,   // bias + ReLU            -> relu_r
                     S_L1_B   = 3'd3,   // multiply by M_INT      -> prod_r
                     S_L1_C   = 3'd4,   // round, shift, clip     -> h[n]
                     S_L2     = 3'd5,   // layer-2 MACs
                     S_L2_FIN = 3'd6,   // + b2
                     S_DONE   = 3'd7;

    reg [2:0] state;
    reg [2:0] n;          // neuron index
    reg [2:0] i;          // input index
    reg signed [7:0]  x_reg [0:5];
    reg signed [7:0]  h_reg [0:3];
    reg signed [31:0] acc;

    assign done = (state == S_DONE);

    // ---------------- the single MAC ----------------
    wire [4:0] w1_idx = ({2'b00, n} * 5'd6) + {2'b00, i};
    wire signed [7:0] mac_a = (state == S_L1) ? x_reg[i]        : h_reg[i];
    wire signed [7:0] mac_b = (state == S_L1) ? w1_mem[w1_idx]  : w2_mem[i[1:0]];
    wire signed [15:0] mac_prod = mac_a * mac_b;                 // int8 x int8 -> int16

    // ---------------- rescale, pipelined over states A, B, C ----------------
    // relu_r is 18 bits unsigned: for this model max(acc1) is about 39,000 (< 2^18 = 262,144).
    // Check this again if you change the weights.
    localparam [17:0] M_U = M_INT;

    wire signed [31:0] pre_act = acc + b1_mem[n[1:0]];       // state A
    reg  [17:0] relu_r;
    (* use_dsp = "yes" *) reg [35:0] prod_r;                  // state B (asks Vivado for a DSP)

    wire [35:0] rsum = prod_r + (36'd1 << (SHIFT - 1));       // state C
    wire [35:0] rsh  = rsum >> SHIFT;
    wire signed [7:0] h_new = (rsh > 36'd127) ? 8'sd127 : $signed({1'b0, rsh[6:0]});

    // simulation-only check that relu_r cannot overflow
    // synthesis translate_off
    always @(posedge clk)
        if (state == S_L1_A && !pre_act[31] && pre_act >= 32'sd262144)
            $display("WARNING: acc1 = %0d does not fit in 18 bits", pre_act);
    // synthesis translate_on

    integer k;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE;
            n <= 3'd0;
            i <= 3'd0;
            acc <= 32'sd0;
            y_out <= 32'sd0;
            relu_r <= 18'd0;
            prod_r <= 36'd0;
            for (k = 0; k < 6; k = k + 1) x_reg[k] <= 8'sd0;
            for (k = 0; k < 4; k = k + 1) h_reg[k] <= 8'sd0;
        end else begin
            case (state)
                S_IDLE: begin
                    if (start) begin
                        for (k = 0; k < 6; k = k + 1) x_reg[k] <= x_flat[8*k +: 8];
                        n <= 3'd0;
                        i <= 3'd0;
                        acc <= 32'sd0;
                        state <= S_L1;
                    end
                end

                S_L1: begin
                    acc <= acc + mac_prod;
                    if (i == 3'd5) state <= S_L1_A;
                    else           i <= i + 3'd1;
                end

                S_L1_A: begin
                    relu_r <= pre_act[31] ? 18'd0 : pre_act[17:0];
                    state <= S_L1_B;
                end

                S_L1_B: begin
                    prod_r <= relu_r * M_U;
                    state <= S_L1_C;
                end

                S_L1_C: begin
                    h_reg[n[1:0]] <= h_new;
                    acc <= 32'sd0;
                    i <= 3'd0;
                    if (n == 3'd3) begin
                        n <= 3'd0;
                        state <= S_L2;
                    end else begin
                        n <= n + 3'd1;
                        state <= S_L1;
                    end
                end

                S_L2: begin
                    acc <= acc + mac_prod;
                    if (i == 3'd3) state <= S_L2_FIN;
                    else           i <= i + 3'd1;
                end

                S_L2_FIN: begin
                    y_out <= acc + b2_mem[0];
                    state <= S_DONE;
                end

                S_DONE: begin
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule

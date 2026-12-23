// C65 on Chameleon96. Only ram1 is used here. Video stays on vbuf.
// reset is the C65 reset, asserted throughout a system ROM download.
// It must neither discard the download nor abort an Avalon transaction.
module ch96_memory (
	input             clk, reset,
	input             rom_write, drv_write,
	input      [26:0] ioctl_addr,
	input       [7:0] ioctl_data,
	output            ioctl_wait,
	output reg        rom_valid = 0, drv_valid = 0,

	input             drv_req,
	input      [13:0] drv_addr,
	output reg        drv_ack = 0,
	output      [7:0] drv_q,

	input             rrom_req,
	input      [16:0] rrom_addr,
	output reg        rrom_ack = 0,
	output reg  [7:0] rrom_q,

	input             xram_req, xram_we,
	input      [23:0] xram_addr,
	input       [7:0] xram_din,
	output reg        xram_ack = 0,
	output reg  [7:0] xram_dout,

	input       [1:0] core_req,
	input      [28:0] eth_addr,
	input             eth_rd, eth_we,
	input      [63:0] eth_din,
	input       [7:0] eth_be,
	output            eth_busy, eth_ready,

	output reg [28:0] ddr_addr,
	output            ddr_rd, ddr_we,
	output reg [63:0] ddr_din,
	output reg  [7:0] ddr_be,
	input             ddr_busy,
	input      [63:0] ddr_dout,
	input             ddr_ready
);

// The 1541 CPU needs its byte before the next falling phase (~1 us).
// A local synchronous ROM avoids a hard latency requirement on the HPS.
// Split the ROM to leave enough M10Ks for the multi-port chip memories.
// During a download the drive is held in reset, so reads can be ignored.
(* ramstyle = "MLAB, no_rw_check" *) reg [7:0] dos_lo [0:8191];
(* ramstyle = "M10K, no_rw_check" *) reg [7:0] dos_hi [0:8191];
reg [7:0] lo_q, hi_q;
reg bank_q;
assign drv_q = bank_q ? hi_q : lo_q;
always @(posedge clk) begin
	if (drv_write && ioctl_addr[26:14] == 0) begin
		if (ioctl_addr[13]) dos_hi[ioctl_addr[12:0]] <= ioctl_data;
		else                dos_lo[ioctl_addr[12:0]] <= ioctl_data;
		drv_valid <= &ioctl_addr[13:0];
	end
	lo_q <= dos_lo[drv_addr[12:0]];
	hi_q <= dos_hi[drv_addr[12:0]];
	bank_q <= drv_addr[13];
	drv_ack <= drv_req && !drv_ack;
end

// Byte bases in the no-map reservation. The port counts 64-bit words.
// Limit each client to its own slice, including the original Ethernet
// controller, whose MiSTer address would otherwise wrap into the scaler.
localparam [31:0] XRAM = 32'h18000000, ROM = 32'h19000000;
localparam [31:0] NET  = 32'h19100000, SWITCH = 32'h191FF800;

localparam [1:0] IDLE = 0, ISSUE = 1, RESPONSE = 2;
localparam [2:0] SAVE = 0, RESTORE = 1, EXPAND = 2, ETHERNET = 3, GO = 4;
reg [1:0] state = IDLE;
reg [2:0] owner;
reg       write_op;
reg       cancelled = 0;
reg [2:0] lane;

reg        pending = 0;
reg [16:0] save_addr;
reg  [7:0] save_data;
reg        switch_pending = 0;
reg  [7:0] target, seq = 0;

assign ioctl_wait = pending || rom_write;
assign ddr_rd = state == ISSUE && !write_op;
assign ddr_we = state == ISSUE &&  write_op;
wire accepted = state == ISSUE && !ddr_busy;
wire returned = ddr_ready && (state == RESPONSE || (accepted && !write_op));
wire [7:0] byte_q = ddr_dout[{lane, 3'b000} +: 8];

// Ethernet is accepted into the command register. It can drop rd/we
// on that edge. Delay any read response until the controller is waiting.
assign eth_busy = state != IDLE || reset || pending || switch_pending;
assign eth_ready = returned && owner == ETHERNET && !reset && !cancelled;

always @(posedge clk) begin
	// Drain a pre-reset transaction even if its response arrives after
	// reset is released. Do not acknowledge it to the restarted client.
	if (state == IDLE) cancelled <= 0;
	else if (reset) cancelled <= 1;
	xram_ack <= 0;
	rrom_ack <= 0;
	if (rom_write) begin
		save_addr <= ioctl_addr[16:0];
		save_data <= ioctl_data;
		pending <= 1;
		rom_valid <= 0;
	end

	if (core_req != 0 && !switch_pending && !reset) begin
		target <= core_req == 1 ? 8'd64 : 8'd128;
		seq <= seq + 1'd1;
		switch_pending <= 1;
	end

	// One outstanding command. Keep address, enables and data registered
	// until accepted. Never reuse the port before a read has returned.
	if (state == IDLE) begin
		if (pending) begin
			owner <= SAVE;
			ddr_addr <= {ROM[31:17], save_addr[16:3]};
			ddr_din <= {8{save_data}};
			ddr_be <= 8'h01 << save_addr[2:0];
			write_op <= 1;
			state <= ISSUE;
		end else if (switch_pending) begin
			owner <= GO;
			ddr_addr <= SWITCH[31:3];
			ddr_din <= {8'h00, seq, target, "O", "G", "5", "6", "C"};
			ddr_be <= 8'hFF;
			write_op <= 1;
			state <= ISSUE;
		end else if (!reset && (eth_rd || eth_we)) begin
			owner <= ETHERNET;
			ddr_addr <= {NET[31:14], eth_addr[10:0]};
			ddr_din <= eth_din;
			ddr_be <= eth_we ? eth_be : 8'hFF;
			write_op <= eth_we;
			state <= ISSUE;
		end else if (!reset && rrom_req && !rrom_ack) begin
			owner <= RESTORE;
			ddr_addr <= {ROM[31:17], rrom_addr[16:3]};
			lane <= rrom_addr[2:0];
			ddr_be <= 8'hFF;
			write_op <= 0;
			state <= ISSUE;
		end else if (!reset && xram_req && !xram_ack) begin
			owner <= EXPAND;
			ddr_addr <= {XRAM[31:24], xram_addr[23:3]};
			lane <= xram_addr[2:0];
			ddr_din <= {8{xram_din}};
			ddr_be <= xram_we ? (8'h01 << xram_addr[2:0]) : 8'hFF;
			write_op <= xram_we;
			state <= ISSUE;
		end
	end

	if (accepted && !write_op) state <= RESPONSE;
	if (returned || (accepted && write_op)) begin
		state <= IDLE;
		case (owner)
			SAVE: begin pending <= 0; rom_valid <= &save_addr; end
			GO: switch_pending <= 0;
			RESTORE: begin rrom_q <= byte_q; rrom_ack <= !reset && !cancelled; end
			EXPAND: begin xram_dout <= byte_q; xram_ack <= !reset && !cancelled; end
			default: ; // Ethernet observes eth_ready directly
		endcase
	end
end

endmodule

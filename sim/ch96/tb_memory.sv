// Run from the project root using the commands in CH96.md.
`timescale 1ns/1ps
module tb_memory;
reg clk = 0, reset = 1;
always #5 clk = ~clk;
reg rom_write = 0, drv_write = 0;
reg [26:0] ioctl_addr;
reg [7:0] ioctl_data;
wire ioctl_wait, rom_valid, drv_valid;
reg drv_req = 0, rrom_req = 0, xram_req = 0, xram_we = 0;
reg [13:0] drv_addr;
reg [16:0] rrom_addr;
reg [23:0] xram_addr;
reg [7:0] xram_din;
wire drv_ack, rrom_ack, xram_ack;
wire [7:0] drv_q, rrom_q, xram_dout;
reg [1:0] core_req = 0;
reg [28:0] eth_addr;
reg eth_rd = 0, eth_we = 0;
reg [63:0] eth_din;
reg [7:0] eth_be;
wire eth_busy, eth_ready;
wire [28:0] ddr_addr;
wire ddr_rd, ddr_we;
wire [63:0] ddr_din;
wire [7:0] ddr_be;
reg ddr_busy = 1, ddr_ready = 0;
reg [63:0] ddr_dout;

ch96_memory dut (.*);
task automatic tick;
	begin @(posedge clk); #1; end
endtask

// Check every cycle a command is stalled, then accept it. ready may
// accompany acceptance or arrive later while the port is busy again.
task automatic command(input [31:0] addr, input wr, input [7:0] be,
                       input [63:0] data, input integer latency);
	begin
		while (!ddr_rd && !ddr_we) tick();
		repeat (1 + addr[3:2]) begin
			if ({ddr_rd,ddr_we,ddr_addr,ddr_be} !== {~wr,wr,addr[31:3],be})
				$fatal(1, "bad command for %h, got %h be=%h", addr, {ddr_addr,3'd0}, ddr_be);
			if (wr && ddr_din !== data) $fatal(1, "write data at %h", addr);
			if (xram_ack || rrom_ack || eth_ready) $fatal(1, "early ack");
			tick();
		end
		ddr_busy = 0;
		ddr_dout = data;
		ddr_ready = !wr && latency == 0;
		tick();
		ddr_busy = 1;
		if (ddr_rd || ddr_we) $fatal(1, "command repeated");
		if (!wr && latency != 0) begin
			repeat (latency) begin
				if (xram_ack || rrom_ack || ddr_rd || ddr_we || eth_ready) $fatal(1, "read owner lost");
				tick();
			end
			ddr_ready = 1;
			#1;
			if (eth_ready !== (addr[31:16] == 16'h1910)) $fatal(1, "wrong Ethernet response");
			tick();
		end
		ddr_ready = 0;
	end
endtask

task automatic expansion(input [23:0] a);
	begin
		xram_req = 1;
		xram_addr = a;
		xram_din = 8'hB3;
		xram_we = 1;
		command({8'h18,a}, 1, 8'h01 << a[2:0], {8{8'hB3}}, 0);
		if (!xram_ack) $fatal(1, "missing write ack");
		xram_req = 0;
		tick();
		xram_req = 1;
		xram_we = 0;
		command({8'h18,a}, 0, 8'hFF, 64'h1716151413121110, a[2:0]);
		if (!xram_ack || xram_dout !== (8'h10 + a[2:0])) $fatal(1, "wrong byte %h", a);
		xram_req = 0;
		tick();
	end
endtask

function automatic [7:0] drive_byte(input [13:0] a);
	drive_byte = a[7:0] ^ {a[13:8], 2'b00};
endfunction

integer i;
initial begin
	repeat (3) tick();
	// The system ROM loads while the emulated computer is in reset.
	for (i = 0; i < 8; i = i+1) begin
		ioctl_addr = 27'h1FFF8 + i;
		ioctl_data = i;
		rom_write = 1;
		tick();
		rom_write = 0;
		if (!ioctl_wait || rom_valid) $fatal(1, "bad ROM backpressure");
		command(32'h1901FFF8+i, 1, 8'h01 << i, {8{i[7:0]}}, 0);
		if (ioctl_wait || rom_valid != (i == 7)) $fatal(1, "ROM completion");
	end
	drv_write = 1;
	for (i = 0; i < 16384; i = i+1) begin
		ioctl_addr = i;
		ioctl_data = drive_byte(i);
		tick();
		if (ioctl_wait || drv_valid !== (i == 16383)) $fatal(1, "drive load at %h", i);
	end
	// An oversized file must not overwrite the start of the ROM.
	ioctl_addr = 27'h4000;
	ioctl_data = 8'hFF;
	tick();
	drv_write = 0;
	if (!drv_valid) $fatal(1, "missing drive ROM");
	reset = 0;
	for (i = 0; i < 16384; i = i+1) begin
		drv_addr = i;
		drv_req = 1;
		tick();
		if (!drv_ack || drv_q !== drive_byte(i)) $fatal(1, "drive fetch at %h", i);
		drv_req = 0;
		tick();
		if (drv_ack) $fatal(1, "late drive ack");
	end
	for (i = 0; i < 8; i = i+1) expansion(24'h060000+i);
	expansion(24'h0FFFFF);
	expansion(24'h400000);
	expansion(24'h7FFFFF);
	expansion(24'h800000);
	expansion(24'hFFFFFF);

	// Overlap a drive fetch, GO128 and an Ethernet write with a ROM restore.
	rrom_req = 1;
	rrom_addr = 17'h1FFFD;
	tick();
	drv_req = 1;
	drv_addr = 14'h3FFF;
	core_req = 2;
	eth_we = 1;
	eth_addr = 29'h7FE01FF;
	eth_be = 8'h80;
	eth_din = 64'hF000000000000000;
	tick();
	if (!drv_ack || drv_q !== drive_byte(14'h3FFF) || !eth_busy) $fatal(1, "drive or arbitration");
	drv_req = 0;
	core_req = 0;
	command(32'h1901FFFD, 0, 8'hFF, 64'h0102030405060708, 41);
	if (!rrom_ack || rrom_q !== 3 || !eth_busy) $fatal(1, "restore");
	rrom_req = 0;
	command(32'h191FF800, 1, 8'hFF, 64'h0001804F47353643, 0);
	if (eth_busy) $fatal(1, "Ethernet not granted");
	tick();
	eth_we = 0;
	command(32'h19100FF8, 1, 8'h80, eth_din, 0);
	eth_rd = 1;
	eth_addr = 29'h7FE05FF;
	tick();
	eth_rd = 0;
	command(32'h19102FF8, 0, 8'hFF, 64'd1, 5);

	// Reset while waiting for a read. Drain it before accepting a new byte.
	xram_req = 1;
	xram_addr = 24'h400009;
	tick();
	reset = 1;
	xram_req = 0;
	tick();
	reset = 0;
	command(32'h18400009, 0, 8'hFF, 64'hDEADBEEF, 9);
	if (xram_ack || rrom_ack || eth_ready) $fatal(1, "stale response");
	expansion(24'h40000A);
	$display("PASS C65 Chameleon96 DDR arbitration, reset, byte lanes and all 16384 drive ROM bytes");
	$finish;
end
initial #1000000 $fatal(1, "timeout");
endmodule

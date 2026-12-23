`timescale 1ns/1ps
// Fixed PLL ratios for simulation. CPU clk_sys = half the mixer clock.
module pll(input refclk,rst,output outclk_0,outclk_1,output reg outclk_2=0,output locked,input [63:0] reconfig_to_pll,output [63:0] reconfig_from_pll);
assign locked=1'b1;
assign outclk_1=refclk;
assign outclk_0=1'b0;
assign reconfig_from_pll=0;
always @(posedge refclk) outclk_2<=~outclk_2;
endmodule
module pll_cfg(input mgmt_clk,mgmt_reset,mgmt_read,mgmt_write,input [5:0] mgmt_address,input [31:0] mgmt_writedata,output [31:0] mgmt_readdata,output mgmt_waitrequest,output [63:0] reconfig_to_pll,input [63:0] reconfig_from_pll);
assign mgmt_waitrequest=1'b0;
assign reconfig_to_pll=0;
assign mgmt_readdata=0;
endmodule
// Idle IEC bus. The mixed-language 1541 is outside this boot test.
module c1541_sdrom (
	input         clk,
	input         reset,
	input         ce,

	input         gcr_mode,         // the mounted image is a G64
	input         img_mounted,
	input         img_readonly,
	input  [31:0] img_size,

	input   [1:0] drive_num,        // device 8 + drive_num
	output        led,

	input         iec_atn_i,        // from the computer, 1 = released
	input         iec_data_i,
	input         iec_clk_i,
	output        iec_data_o,       // to the computer, 1 = released
	output        iec_clk_o,

	// ROM in external memory
	output reg        rom_req,      // held until rom_ack
	output reg [13:0] rom_addr,
	input             rom_ack,
	input       [7:0] rom_q,

	output [31:0] sd_lba,
	output  [5:0] sd_blk_cnt,
	output        sd_rd,
	output        sd_wr,
	input         sd_ack,
	input  [13:0] sd_buff_addr,
	input   [7:0] sd_buff_dout,
	output  [7:0] sd_buff_din,
	input         sd_buff_wr
);
assign iec_clk_o=1;
assign iec_data_o=1;
assign rom_req=0;
assign rom_addr=0;
assign sd_lba=0;
assign sd_blk_cnt=0;
assign sd_rd=0;
assign sd_wr=0;
assign sd_buff_din=0;
assign led=0;
endmodule
module tb_boot;
reg clk=0;
always #5 clk=~clk;
tri [45:0] hps;
reg strobe=0,fp=0,uio=0;
reg [15:0] data=0;
assign hps[35:33]={fp,uio,strobe};
assign hps[31:16]=data;
assign hps[45:38]=0;
wire [28:0] daddr;
wire [63:0] din;
wire [7:0] be,bc;
wire rd,we;
reg [63:0] dout=0;
reg ready=0,busy=0;
reg reset=1;
emu dut(.CLK_50M(clk),.RESET(reset),.HPS_BUS(hps),.UART_RXD(1'b1),.DDRAM_BUSY(busy),.DDRAM_DOUT(dout),.DDRAM_DOUT_READY(ready),.DDRAM_ADDR(daddr),.DDRAM_BURSTCNT(bc),.DDRAM_WE(we),.DDRAM_RD(rd),.DDRAM_DIN(din),.DDRAM_BE(be));
wire [31:0] addr={daddr,3'b000};
integer restored=0;
integer count=0, comm=0, reads=0, writes=0, pulses=0, frames=0, active=0, colored=0;
reg last_hs=0,last_vs=0;
reg [7:0] xbyte=0;
reg [3:0] delay_count=0;
reg [31:0] cycle=0;
reg marker=0;
reg [7:0] rom[0:131071];
always @(posedge dut.clk_sys) begin
	cycle<=cycle+1;
	busy<=cycle[3:0]<6 || cycle[6:0]<15;
	ready<=delay_count==1;
	if (delay_count!=0) delay_count<=delay_count-1;
	if (rd && we) $fatal(1,"collision");
	if ((rd || we) && !busy) begin
		if (bc!=1 || delay_count!=0) $fatal(1,"DDR transaction overlap");
		if (addr>=32'h19000000 && addr<32'h19020000) begin
			if (we) begin
				if (count>=131072 || addr!=(32'h19000000+(count&32'hfffffff8)) ||
				    be!=(8'b1<<count[2:0]) || din!={8{rom[count]}})
					$fatal(1,"ROM mismatch count=%x addr=%x be=%x din=%x",count,addr,be,din);
				count<=count+1;
			end else begin
				if (count!=131072 || restored>=131072 || addr!=(32'h19000000+(restored&32'hfffffff8)) || be!=8'hff)
					$fatal(1,"ROM restore mismatch count=%x addr=%x",restored,addr);
				for (int b=0;b<8;b++) dout[b*8+:8]<=rom[{addr[16:3],b[2:0]}];
				delay_count<=4;
				restored<=restored+1;
			end
		end else if (addr==32'h18060000) begin
			if (we) begin
				if (be!=8'h80 || din[7:0]!=8'h06) $fatal(1,"bad MAP write");
				xbyte<=din[7:0];
				writes<=writes+1;
			end else begin
				reads<=reads+1;
				dout<={xbyte,56'h0};
				delay_count<=12;
			end
		end else if (addr>=32'h19100000 && addr<32'h19103000) begin
			comm<=comm+1;
			if (rd) begin dout<=0;delay_count<=7;end
		end else $fatal(1,"unexpected access %h",addr);
	end
	if (dut.core.rs_wr && dut.core.rs_data!==rom[dut.core.rrom_addr])
		$fatal(1,"wrong byte restored at %h",dut.core.rrom_addr);
	if (dut.core.bus_ce && dut.core.bus_we && dut.core.mem_addr=='h2fe && dut.core.bus_dout==8'h06) marker<=1;
end
always @(posedge dut.CLK_VIDEO) if (dut.CE_PIXEL && !dut.reset && frames<5) begin
	if (dut.VGA_HS && !last_hs) pulses<=pulses+1;
	if (dut.VGA_VS && !last_vs) begin
		$display("frame %0d, lines %0d, active pixels %0d, colored %0d",frames,pulses,active,colored);
		if (frames!=0 && frames!=3 && (pulses!=(dut.ntsc?263:312) || active!=832*(dut.ntsc?242:284) || colored==0)) $fatal(1,"video");
		pulses<=0; active<=0; colored<=0;frames<=frames+1;
	end
	last_hs<=dut.VGA_HS; last_vs<=dut.VGA_VS;
	if (dut.VGA_DE) begin
		active<=active+1;
		if (|{dut.VGA_R,dut.VGA_G,dut.VGA_B}) colored<=colored+1;
	end
end

task automatic tick;
	@(negedge dut.clk_sys);
endtask
task automatic send(input [15:0] value);
	data=value; strobe=1;tick();
	strobe=0;tick();
	while(hps[37]) tick();
	tick();
endtask
task automatic control(input [7:0] cmd, input [15:0] value);
	fp=1;send(cmd);send(value);fp=0;tick();tick();
endtask
// Video frame boundaries and the CPU use different clocks. Always
// start a host command on a falling system edge, including after wait().
task automatic set_status(input [31:0] value);
	tick();
	uio=1;
	send(16'h1e);
	send(value[15:0]);
	send(value[31:16]);
	uio=0;
	tick();
	if (dut.status[31:0]!==value) $fatal(1,"status %h, expected %h",dut.status[31:0],value);
endtask
// Small synthetic 4510 program. No external ROM is required.
integer message_pixels=0;
always @(posedge dut.CLK_VIDEO)
	if (dut.norom && dut.CE_PIXEL && dut.VGA_DE && {dut.VGA_R,dut.VGA_G,dut.VGA_B}==24'hffffff)
		message_pixels<=message_pixels+1;
integer pc;
task automatic emit(input [7:0] value);
	rom[pc]=value;
	pc=pc+1;
endtask
task automatic write_io(input [15:0] address, input [7:0] value);
	emit('ha9); emit(value);                     // LDA #value
	emit('h8d); emit(address); emit(address>>8); // STA address
endtask
task automatic make_rom;
	for (int i=0;i<131072;i++) rom[i]=8'hea;
	rom['hfffc]=0;rom['hfffd]='he0;
	pc='he000;
	// Map $2000-$3fff to bank 6, write and read $60007.
	emit('ha9); emit('he0);
	emit('ha2); emit('h25);
	emit('h5c); emit('hea); // MAP, EOM
	write_io('h2007,'h06);
	emit('ha9); emit(0);
	emit('had); emit('h07); emit('h20);
	emit('h8d); emit('hfe); emit('h02); // marker
	emit('h8d); emit('h20); emit('hd0); // border colour

	// Unlock MEGA65 I/O, select bitplane bank 1 and write to ROM
	// through DAT. With extensions off the write leaves the ROM intact.
	write_io('hd02f,'h47);
	write_io('hd02f,'h53);
	write_io('hd07c,1);
	write_io('hd040,1);

	// Unlock VIC-III and read D81 track 1, sector 2, side 0.
	write_io('hd02f,'ha5);
	write_io('hd02f,'h96);
	write_io('hd084,1);
	write_io('hd085,2);
	write_io('hd081,'h41);
	emit('had); emit('h82); emit('hd0); // wait for F011 busy to clear
	emit('h30); emit('hfb);
	emit('ha0); emit(2); // two blocks of 256 bytes
	emit('ha2); emit(0);
	emit('had); emit('h87); emit('hd0); // LDA $D087
	emit('h8d); emit('hfd); emit('h02); // STA $02FD
	emit('hca); emit('hd0); emit('hf7); // DEX, BNE
	emit('h88); emit('hd0); emit('hf4); // DEY, BNE
	emit('h4c); emit(pc-1); emit('he0); // JMP here
endtask

function automatic [7:0] disk_byte(input [8:0] offset);
	disk_byte = offset[7:0] ^ (offset[8] ? 8'hc3 : 8'h5a);
endfunction
integer disk_bytes=0;
always @(posedge dut.clk_sys) begin
	if (dut.core.bus_ce && dut.core.bus_we && dut.core.mem_addr=='h2fd) begin
		if (dut.core.bus_dout!==disk_byte(disk_bytes))
			$fatal(1,"D81 mismatch at %d, got %h",disk_bytes,dut.core.bus_dout);
		disk_bytes<=disk_bytes+1;
	end
end

task automatic mount_disk;
	// 819200 bytes, read-only on slot 0.
	uio=1;send('h1d);send('h8000);send('h000c);send(0);send(0);uio=0;tick();
	uio=1;send('h1c);send('h81);uio=0;tick();
endtask
task automatic send_sector;
	wait(dut.sd_rd[0]);
	tick();
	if (dut.sd_lba[0]!=42 || dut.sd_blk_cnt[0]!=1 || dut.sd_wr!=0)
		$fatal(1,"D81 request LBA=%d blocks-1=%d",dut.sd_lba[0],dut.sd_blk_cnt[0]);
	uio=1;
	send('h17);
	for (int i=0;i<512;i++) send(disk_byte(i));
	uio=0;
	tick();
	wait(disk_bytes==512);
	$display("D81 sector read through HPS and F011, %0d bytes verified by CPU stores",disk_bytes);
endtask

integer i;
initial begin
	make_rom();
	repeat(8) tick();
	reset=0;
	// Skip the three-second delay, keeping the real message generator
	// and VIC running. The CPU must remain in reset.
	force dut.norom_cnt=27'd100_000_000;
	repeat(2) tick();
	release dut.norom_cnt;
	repeat(250000)tick();
	if (!dut.norom || !dut.reset || !message_pixels) $fatal(1,"no-ROM display");
	$display("Missing-ROM display produced %0d foreground pixels",message_pixels);
	mount_disk();
	control('h55,0);
	control('h53,'hff);
	for(i=0;i<131072;i=i+1)begin
		if ((i%512)==0) begin fp=1;send('h54);end
		send(rom[i]);
		if ((i%512)==511) begin fp=0;tick();tick();end
	end
	control('h53,0);
	$display("ROM written %d bytes, backup=%d loaded=%d",count,dut.c65_rom_ok,dut.rom_loaded);
	if(count!=131072 || !dut.c65_rom_ok || !dut.rom_loaded || !dut.reset)$fatal(1,"boot protocol");
	send_sector();
	repeat(2000)tick();
	$display("PC=%x mem W=%d R=%d ETH commands=%d marker=%d",dut.core.dbg_pc,writes,reads,comm,marker);
	if(dut.reset || !marker || reads!=1 || writes!=1 || comm==0)$fatal(1,"CPU or DDR");
	wait(frames==3);
	set_status(32'h4);
	if (!dut.ntsc || dut.core.rom_dirty) $fatal(1,"NTSC status or ROM protection");
	wait(frames==5);
	// Change the extensions setting twice. The second restart must copy
	// all 128 KiB back from DDR before executing the reset vector again.
	set_status(32'h20004);
	repeat(1060000)tick();
	if (!dut.core.rom_dirty)
		$fatal(1,"MEGA65 write PC=%x GS=%d bank=%d writes=%d",dut.core.dbg_pc,dut.core.gs_mode,dut.core.dat_bank,writes);
	if (writes!=2 || reads!=2) $fatal(1,"MEGA65 boot");
	set_status(32'h4);
	wait(dut.core.rom_restoring);
	$display("Restoring modified ROM on reset");
	wait(!dut.core.rom_restoring);
	repeat(5000)tick();
	$display("ROM restored %d bytes, PC=%x, MAP writes=%d reads=%d",restored,dut.core.dbg_pc,writes,reads);
	if (restored!=131072 || dut.core.rom_dirty || writes!=3 || reads!=3) $fatal(1,"ROM restore or reboot");
	$display("PASS C65 no-ROM video, HPS transfer, 4510, MAP RAM, D81, PAL/NTSC and MEGA65 ROM restore");
	$finish;
end
initial begin repeat(14500000)tick();
	$fatal(1,"timeout PC=%x restores=%d D81=%d read=%b",dut.core.dbg_pc,restored,disk_bytes,dut.sd_rd);end
endmodule

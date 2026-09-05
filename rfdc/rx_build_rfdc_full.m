function rx_build_rfdc_full()
%RX_BUILD_RFDC_FULL  Rebuild rx_frontend_rfdc.slx as the single-block RF Data
%   Converter receiver. Removes all six float Chzr_* channelizers and
%   the old 1x1 RFDC3 scaffolding, then adds ONE RF Data Converter block (8x8
%   interface) that models all four ADC tiles of the XCZU48DR:
%
%     Block tile (label / mask)  Rate      Ch0            Ch1
%     T0 / Tile1 (adc1x)         2.4 GSPS  BFSK  -0.87    CPFSK -0.18
%     T1 / Tile2 (adc2x)         2.4 GSPS  DQPSK -0.575   DPSK  -0.27
%     T2 / Tile3 (adc3x)         2.4 GSPS  GMSK  -0.975   (unused)
%     T3 / Tile4 (adc4x)         3.84 GSPS 16QAM -1.16    (unused)
%
%   Each used channel: Fine NCO = -(fold - hop/2) GHz, dec 4 / spc 4. All four
%   tiles are fed their RF_ChainN ADC stream (dual-band tiles feed both channels
%   the same stream). ADC I/Q/Valid outputs logged as rfdc_<band>_I/_Q/_V.
%   The single block is the ONLY front-end DDC (no polyphase channelizer).
%
%   Prereqs: rx_integrate_rfdc.m has created the copy; rx_plan_c.m supplies the
%   2.4 GSPS rates (InitFcn = "rx_setup; rx_plan_c;").

warning('off','all');
% rfdc/ subfolder holds this script + the model; shared deps are in the project root.
here=fileparts(mfilename('fullpath')); prj=fileparts(here);
cd(prj); addpath(here);
nm='rx_frontend_rfdc'; mp=fullfile(here,[nm '.slx']);
assert(isfile(mp),'Run rx_integrate_rfdc.m first (creates the copy).');
if ~bdIsLoaded(nm), load_system(mp); end
set_param(nm,'HardwareBoard','Xilinx Zynq UltraScale+ RFSoC ZCU208 Evaluation Kit');
set_param(nm,'PreLoadFcn','rx_setup; rx_plan_c;','InitFcn','rx_setup; rx_plan_c;');

rmblk=@(b) rmblk_(nm,b);
% ---- 0) remove any artifacts from a previous run of this script (idempotent) ----
prev=find_system(nm,'SearchDepth',1,'Regexp','on','Name','^(RFDC$|RFDCbuf_|dD[IQV]_|tDac_|t[IQV]_|tw[IQV]_)');
for i=1:numel(prev), rmblk_(nm,get_param(prev{i},'Name')); end
% ---- 1) remove all float channelizers ----
for ch={'Chzr_BFSK','Chzr_CPFSK','Chzr_DQPSK','Chzr_DPSK','Chzr_GMSK','Chzr_16QAM'}, rmblk(ch{1}); end
% ---- 2) remove the old 1x1 RFDC3 scaffolding ----
for n={'RFDC3','RFDC_Buf','RFDC_dD','RFDC_dDQ','RFDC_dDV','RFDC_tDac','RFDC_twI','RFDC_twQ','RFDC_twV'}, rmblk(n{1}); end

A=@(t,n,p) add_block(t,[nm '/' n],'Position',p,'MakeNameUnique','off');
L=@(s,d) add_line(nm,s,d,'autorouting','on');

% ---- 3) the single RF Data Converter block (8x8) ----
b=[nm '/RFDC'];
A('xilinxrfsoclib/RF Data Converter','RFDC',[900 200 1080 900]);
set_param(b,'RFInterface','ADC & DAC 8x8 RF Interface','RFDCSim','Behavioral', ...
  'digitalInterface','I/Q','matchADCParam','off','matchDACParam','off');
% uniform dec 4 / spc 4 (global -> sets ADC Vin & DAC frame widths = dec*spc = 16 / spc = 4)
% global rates must be a valid CE subrate too (default 1000 MHz breaks the DAC Coarse 'Fs/2' LO)
set_param(b,'adcSampleRate','2400','dacSampleRate','2400', ...
  'decimationMode','4','adcSamplesPerCycle','4','interpolationMode','4','dacSamplesPerCycle','4');
set_param(b,'adcTile1SampleRate','2400','adcTile2SampleRate','2400','adcTile3SampleRate','2400','adcTile4SampleRate','3840');
set_param(b,'dacTile1SampleRate','2400','dacTile2SampleRate','2400','dacTile3SampleRate','2400','dacTile4SampleRate','3840');

% channel spec: {portTile, portCh, band('' = unused), ncoGHz, tileRateMHz, srcChain}
C = {
 0,0,'BFSK', -0.87,  2400,'RF_Chain0_BFSK_CPFSK';
 0,1,'CPFSK',-0.18,  2400,'RF_Chain0_BFSK_CPFSK';
 1,0,'DQPSK',-0.575, 2400,'RF_Chain1_DQPSK_DPSK';
 1,1,'DPSK', -0.27,  2400,'RF_Chain1_DQPSK_DPSK';
 2,0,'GMSK', -0.975, 2400,'RF_Chain2_GMSK';
 2,1,'',      0,     2400,'RF_Chain2_GMSK';
 3,0,'16QAM',-1.16,  3840,'RF_Chain3_16QAM';
 3,1,'',      0,     3840,'RF_Chain3_16QAM';
};
dec=4; spc=4; frame=dec*spc;

% The 8x8 instantiates all 4 tiles x 4 ch internally; ANY ADC or DAC channel
% left on the default *Coarse* mixer breaks compile via its 'Fs/2'
% Signal-From-Workspace LO (the unused/DAC channels are the culprits, not the
% wired ones). Fix: set EVERY ADC and DAC channel's mixer to Fine (NCO-based, no
% Fs/2 LO); unused channels sit at NCO 0.
for t=1:4, for c=1:4
  ap=sprintf('adc%d%d',t,c); dp=sprintf('dac%d%d',t,c);
  set_param(b,[ap 'MixerType'],'Fine',[ap 'MixerMode'],'Real->I/Q', ...
    [ap 'NCOFrequency'],'0',[ap 'DecimationMode'],num2str(dec),[ap 'SamplesPerCycle'],num2str(spc));
  set_param(b,[dp 'MixerType'],'Fine',[dp 'MixerMode'],'I/Q->Real', ...
    [dp 'NCOFrequency'],'0',[dp 'InterpolationMode'],num2str(dec),[dp 'SamplesPerCycle'],num2str(spc));
end, end
% the six real channels: Fine NCO = fold - hop/2 (GHz)
for k=1:size(C,1)
  if ~isempty(C{k,3})
    ap=sprintf('adc%d%d',C{k,1}+1,C{k,2}+1);
    set_param(b,[ap 'NCOFrequency'],num2str(C{k,4}));
  end
end

% ---- 4) one Buffer per tile ADC stream (frame 16-wide) ----
bufOf=containers.Map();
srcs=unique(C(:,6),'stable');
yb=250;
for i=1:numel(srcs)
  bn=['RFDCbuf_' num2str(i)];
  A('dspbuff3/Buffer',bn,[650 yb 700 yb+30]); set_param([nm '/' bn],'N',num2str(frame),'V','0');
  L([srcs{i} '/1'],[bn '/1']);
  bufOf(srcs{i})=bn; yb=yb+120;
end

% ---- 5) per-channel wiring: DAC dummies in, ADC Vin in, outputs logged/terminated ----
% 8x8 port map:  IN  1..24 = DAC(I,Q,V)x8 ; 25..32 = ADC Vin x8
%                OUT 1..8   = DAC out x8   ; 9..32   = ADC(I,Q,V)x8
for k=1:size(C,1)
  t=C{k,1}; c=C{k,2}; band=C{k,3}; rateM=C{k,5}; src=C{k,6};
  kk=k-1;                              % 0-based channel index (port order T0Ch0..T3Ch1)
  y=200+kk*70;
  strTs=sprintf('1/%de6', round(rateM/frame));   % stream rate (150 or 240 MHz)
  tag=sprintf('T%dC%d',t,c);

  % DAC dummy inputs -> IN 3kk+1..+3
  A('simulink/Sources/Constant',['dDI_' tag],[500 y 540 y+15]);   set_param([nm '/dDI_' tag],'Value',['zeros(' num2str(spc) ',1)'],'SampleTime',strTs);
  A('simulink/Sources/Constant',['dDQ_' tag],[500 y+20 540 y+35]);set_param([nm '/dDQ_' tag],'Value',['zeros(' num2str(spc) ',1)'],'SampleTime',strTs);
  A('simulink/Sources/Constant',['dDV_' tag],[500 y+40 540 y+55]);set_param([nm '/dDV_' tag],'Value','false','OutDataTypeStr','boolean','SampleTime',strTs);
  L(['dDI_' tag '/1'],sprintf('RFDC/%d',3*kk+1));
  L(['dDQ_' tag '/1'],sprintf('RFDC/%d',3*kk+2));
  L(['dDV_' tag '/1'],sprintf('RFDC/%d',3*kk+3));

  % ADC Vin -> IN 25+kk  (from the tile buffer)
  L([bufOf(src) '/1'],sprintf('RFDC/%d',25+kk));

  % DAC output -> Terminator (OUT 1+kk)
  A('simulink/Sinks/Terminator',['tDac_' tag],[1150 y 1170 y+12]);
  L(sprintf('RFDC/%d',1+kk),['tDac_' tag '/1']);

  % ADC I/Q/V outputs OUT 9+3kk .. +2
  oI=9+3*kk; oQ=10+3*kk; oV=11+3*kk;
  if isempty(band)
    A('simulink/Sinks/Terminator',['tI_' tag],[1150 y+20 1170 y+32]); L(sprintf('RFDC/%d',oI),['tI_' tag '/1']);
    A('simulink/Sinks/Terminator',['tQ_' tag],[1150 y+36 1170 y+48]); L(sprintf('RFDC/%d',oQ),['tQ_' tag '/1']);
    A('simulink/Sinks/Terminator',['tV_' tag],[1150 y+52 1170 y+64]); L(sprintf('RFDC/%d',oV),['tV_' tag '/1']);
  else
    A('simulink/Sinks/To Workspace',['twI_' band],[1150 y+20 1220 y+38]);  set_param([nm '/twI_' band],'VariableName',['rfdc_' band '_I'],'SaveFormat','Array');
    A('simulink/Sinks/To Workspace',['twQ_' band],[1150 y+44 1220 y+62]);  set_param([nm '/twQ_' band],'VariableName',['rfdc_' band '_Q'],'SaveFormat','Array');
    A('simulink/Sinks/To Workspace',['twV_' band],[1150 y+68 1220 y+86]);  set_param([nm '/twV_' band],'VariableName',['rfdc_' band '_V'],'SaveFormat','Array');
    L(sprintf('RFDC/%d',oI),['twI_' band '/1']);
    L(sprintf('RFDC/%d',oQ),['twQ_' band '/1']);
    L(sprintf('RFDC/%d',oV),['twV_' band '/1']);
  end
  fprintf('  ch %-4s %-6s nco %+6g  <- %s\n', tag, band, nco_or0(C{k,4}), src);
end
save_system(nm);

% ---- 6) compile check ----
try
  set_param(nm,'SimulationCommand','update'); set_param(nm,'SimulationCommand','stop');
  fprintf('\nBUILT + COMPILES OK: %s.slx (single 8x8 RF Data Converter, 6 comm DDCs)\n', nm);
catch e
  fprintf('\nCOMPILE ERR: %s\n', regexprep(e.message,'\s+',' '));
  if ~isempty(e.cause), for i=1:numel(e.cause), fprintf('  cause: %s\n', regexprep(e.cause{i}.message,'\s+',' ')); end; end
end
end

function rmblk_(nm,b)
  h=getSimulinkBlockHandle([nm '/' b]);
  if h>0
    lh=get_param(h,'LineHandles');
    for f={'Inport','Outport'}, hs=lh.(f{1}); for k=1:numel(hs), if hs(k)>0, try, delete_line(hs(k)); catch, end; end; end; end
    delete_block(h);
  end
end
function v=nco_or0(x), v=x; end

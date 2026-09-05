function rx_integrate_rfdc_c()
%RX_INTEGRATE_RFDC_C  Add RFSoC hardened RF Data Converter DDCs for the five
%   remaining comm systems (BFSK, CPFSK, DQPSK, DPSK, GMSK) into the copy model
%   rx_frontend_rfdc.slx, ALONGSIDE the existing float Chzr_* and the tile-3
%   RFDC3 (16-QAM). Mirrors rx_integrate_rfdc.m (the tile-3 precedent) under the
%   2.4 GSPS frequency plan (tiles 0/1/2 @ 2.4 GSPS; see rx_plan_c.m).
%
%   Dual-band tiles 0 and 1 get TWO 1x1 RF Data Converter instances each (one
%   per band), both fed the same tile ADC stream via one shared Buffer -> two
%   independent basebands from the one physical ADC. (A single 2x2 dual-band
%   block is the hardware-exact alternative but needs matchADCParam='off' +
%   per-channel NCO tuning; deferred as a refinement.) Tile 2 (GMSK, single
%   band) gets one 1x1 instance, like RFDC3.
%
%   Each block: 2.4 GSPS, Behavioral, I/Q, Fine mixer Real->I/Q, dec 4 / spc 4
%   -> 600 MHz baseband, Fine NCO = -(fold - hop/2) GHz. Outputs logged as
%   rfdc<band>_I / _Q / _V.  Run rx_integrate_rfdc.m FIRST (tile 3 + copy).

warning('off','all');
% SUPERSEDED (only one RF Data Converter block is allowed per model; see
% rx_build_rfdc_full.m for the single-block approach). Kept for reference.
here=fileparts(mfilename('fullpath')); prj=fileparts(here);
cd(prj); addpath(here);
nm='rx_frontend_rfdc'; mp=fullfile(here,[nm '.slx']);
assert(isfile(mp), 'Run rx_integrate_rfdc.m first (creates the copy + RFDC3).');
if ~bdIsLoaded(nm), load_system(mp); end
set_param(nm,'HardwareBoard','Xilinx Zynq UltraScale+ RFSoC ZCU208 Evaluation Kit');

dec=4; spc=4; frame=dec*spc;            % 16 ADC samples/cycle -> 600 MHz I/Q
FsG=2.4;                                % tiles 0/1/2 ADC rate (GSPS)
strTs=sprintf('1/%de6', round(FsG*1e3/frame));   % stream sample time (150 MHz)

% Per-instance spec: {tag, tile-ADC source block, NCO GHz (=-(fold-hop/2)), y-origin}
S = {
  'BFSK',  'RF_Chain0_BFSK_CPFSK', -0.87,   60;    % tile0 band a
  'CPFSK', 'RF_Chain0_BFSK_CPFSK', -0.18,  260;    % tile0 band b (shares tile0 buffer)
  'DQPSK', 'RF_Chain1_DQPSK_DPSK', -0.575, 460;    % tile1 band a
  'DPSK',  'RF_Chain1_DQPSK_DPSK', -0.27,  660;    % tile1 band b (shares tile1 buffer)
  'GMSK',  'RF_Chain2_GMSK',       -0.975, 860;    % tile2 single band
};

A=@(t,n,p) add_block(t,[nm '/' n],'Position',p,'MakeNameUnique','on');
L=@(s,d) add_line(nm,s,d,'autorouting','on');

% One shared Buffer per distinct tile source (dual-band tiles reuse it)
bufMap = containers.Map();
for i=1:size(S,1)
  tag=S{i,1}; srcBlk=S{i,2}; nco=S{i,3}; y=S{i,4};
  x0=1400;

  % --- shared per-tile Buffer (frame the 2.4 GSPS ADC stream 16-wide) ---
  if ~isKey(bufMap, srcBlk)
    bn=['RFDCc_Buf_' srcBlk];
    A('dspbuff3/Buffer', bn, [x0 y+10 x0+50 y+50]);
    set_param([nm '/' bn],'N',num2str(frame),'V','0');
    L([srcBlk '/1'],[bn '/1']);            % branch the tile ADC line
    bufMap(srcBlk)=bn;
  end
  bn=bufMap(srcBlk);

  % --- RF Data Converter (1x1 hardened DDC) ---
  rn=['RFDCc_' tag];
  A('xilinxrfsoclib/RF Data Converter', rn, [x0+120 y x0+240 y+140]);
  set_param([nm '/' rn], ...
    'RFInterface','ADC & DAC 1x1 RF Interface','RFDCSim','Behavioral', ...
    'digitalInterface','I/Q','matchADCParam','on','matchDACParam','on', ...
    'adcSampleRate',num2str(FsG*1000),'decimationMode',num2str(dec), ...
    'adcSamplesPerCycle',num2str(spc),'adcMixerType','Fine', ...
    'adcMixerMode','Real->I/Q','adcNCOFrequency',num2str(nco), ...
    'dacSampleRate',num2str(FsG*1000),'interpolationMode',num2str(dec), ...
    'dacSamplesPerCycle',num2str(spc));

  % --- DAC inputs (unused) ---
  A('simulink/Sources/Constant',['RFDCc_dD_' tag], [x0+40 y-70 x0+90 y-52]);
  set_param([nm '/RFDCc_dD_' tag],'Value','zeros(4,1)','SampleTime',strTs);
  A('simulink/Sources/Constant',['RFDCc_dDQ_' tag],[x0+40 y-45 x0+90 y-27]);
  set_param([nm '/RFDCc_dDQ_' tag],'Value','zeros(4,1)','SampleTime',strTs);
  A('simulink/Sources/Constant',['RFDCc_dDV_' tag],[x0+40 y-20 x0+90 y-2]);
  set_param([nm '/RFDCc_dDV_' tag],'Value','false','OutDataTypeStr','boolean','SampleTime',strTs);

  % --- sinks ---
  A('simulink/Sinks/Terminator',['RFDCc_tDac_' tag],[x0+280 y   x0+300 y+15]);
  A('simulink/Sinks/To Workspace',['RFDCc_twI_' tag],[x0+280 y+30 x0+350 y+50]);
  set_param([nm '/RFDCc_twI_' tag],'VariableName',['rfdc_' tag '_I'],'SaveFormat','Array');
  A('simulink/Sinks/To Workspace',['RFDCc_twQ_' tag],[x0+280 y+60 x0+350 y+80]);
  set_param([nm '/RFDCc_twQ_' tag],'VariableName',['rfdc_' tag '_Q'],'SaveFormat','Array');
  A('simulink/Sinks/To Workspace',['RFDCc_twV_' tag],[x0+280 y+90 x0+350 y+110]);
  set_param([nm '/RFDCc_twV_' tag],'VariableName',['rfdc_' tag '_V'],'SaveFormat','Array');

  % --- wire ---
  L([bn '/1'],[rn '/4']);                      % ADC Vin (frame of 16)
  L(['RFDCc_dD_'  tag '/1'],[rn '/1']);
  L(['RFDCc_dDQ_' tag '/1'],[rn '/2']);
  L(['RFDCc_dDV_' tag '/1'],[rn '/3']);
  L([rn '/1'],['RFDCc_tDac_' tag '/1']);       % DAC Vout -> terminator
  L([rn '/2'],['RFDCc_twI_' tag '/1']);        % ADC I
  L([rn '/3'],['RFDCc_twQ_' tag '/1']);        % ADC Q
  L([rn '/4'],['RFDCc_twV_' tag '/1']);        % ADC Valid
  fprintf('added RFDC DDC: %-6s (src %s, NCO %+g GHz)\n', tag, srcBlk, nco);
end
save_system(nm);

% --- compile check (not full sim; CE run is multi-hour) ---
try
  set_param(nm,'SimulationCommand','update'); set_param(nm,'SimulationCommand','stop');
  fprintf('\nINTEGRATED + COMPILES OK: %s.slx (6 RFDC DDCs total, all comm systems)\n', nm);
catch e
  fprintf('\nCOMPILE ERR: %s\n', regexprep(e.message,'\s+',' '));
  if ~isempty(e.cause), fprintf('cause: %s\n', regexprep(e.cause{1}.message,'\s+',' ')); end
end
end

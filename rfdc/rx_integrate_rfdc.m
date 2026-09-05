function rx_integrate_rfdc()
%RX_INTEGRATE_RFDC  Integrate the RFSoC hardened DDC (SoC Blockset RF Data
%   Converter, tile-3 16-QAM config from rx_rfdc_tile3) into a copy of the main
%   receiver model rx_frontend, ALONGSIDE the existing floating-point Chzr_16QAM.
%   The tile-3 ADC line (RF_Chain3 -> Chzr_16QAM) is branched into a Buffer that
%   frames it 16-wide, then into the RF Data Converter (Fine NCO -> I/Q, x4 ->
%   960 MHz). Output logged as rfdc3_I / rfdc3_Q / rfdc3_V.
%
%   Works on rx_frontend_rfdc.slx (a copy) — the golden rx_frontend.slx is left
%   untouched until validated.

warning('off','all');
% This script lives in the rfdc/ subfolder; the golden model + shared deps
% (rx_setup, waveforms/, sparams/, rx_results.mat) live in the project root.
here=fileparts(mfilename('fullpath')); prj=fileparts(here);
cd(prj); addpath(here);                         % deps resolve from root; model saved into rfdc/
src='rx_frontend'; nm='rx_frontend_rfdc'; mp=fullfile(here,[nm '.slx']);
if bdIsLoaded(nm), close_system(nm,0); end
if exist(mp,'file'), delete(mp); end
if ~bdIsLoaded(src), load_system(src); end
save_system(src,mp); load_system(nm);
set_param(nm,'HardwareBoard','Xilinx Zynq UltraScale+ RFSoC ZCU208 Evaluation Kit');

dec=4; spc=4; frame=dec*spc;   % 16 ADC samples/cycle -> 960 MHz I/Q
A=@(t,n,p) add_block(t,[nm '/' n],'Position',p);

% --- Buffer: frame the 3.84 GSPS tile-3 ADC stream 16-wide (-> 240 MHz) ---
A('dspbuff3/Buffer','RFDC_Buf',[560 620 610 650]);
set_param([nm '/RFDC_Buf'],'N',num2str(frame),'V','0');
% --- RF Data Converter (tile-3 hardened DDC) ---
A('xilinxrfsoclib/RF Data Converter','RFDC3',[680 560 800 700]);
set_param([nm '/RFDC3'],'RFInterface','ADC & DAC 1x1 RF Interface','RFDCSim','Behavioral',...
  'digitalInterface','I/Q','matchADCParam','on','matchDACParam','on',...
  'adcSampleRate','3840','decimationMode',num2str(dec),'adcSamplesPerCycle',num2str(spc),...
  'adcMixerType','Fine','adcMixerMode','Real->I/Q','adcNCOFrequency','-1.16',...
  'dacSampleRate','3840','interpolationMode',num2str(dec),'dacSamplesPerCycle',num2str(spc));
% --- DAC inputs (unused) ---
A('simulink/Sources/Constant','RFDC_dD', [560 520 610 540]); set_param([nm '/RFDC_dD'], 'Value','zeros(4,1)','SampleTime','1/240e6');
A('simulink/Sources/Constant','RFDC_dDQ',[560 555 610 575]); set_param([nm '/RFDC_dDQ'],'Value','zeros(4,1)','SampleTime','1/240e6');
A('simulink/Sources/Constant','RFDC_dDV',[560 585 610 605]); set_param([nm '/RFDC_dDV'],'Value','false','OutDataTypeStr','boolean','SampleTime','1/240e6');
% --- sinks ---
A('simulink/Sinks/Terminator','RFDC_tDac',[860 560 880 575]);
A('simulink/Sinks/To Workspace','RFDC_twI',[860 610 930 630]); set_param([nm '/RFDC_twI'],'VariableName','rfdc3_I','SaveFormat','Array');
A('simulink/Sinks/To Workspace','RFDC_twQ',[860 650 930 670]); set_param([nm '/RFDC_twQ'],'VariableName','rfdc3_Q','SaveFormat','Array');
A('simulink/Sinks/To Workspace','RFDC_twV',[860 690 930 710]); set_param([nm '/RFDC_twV'],'VariableName','rfdc3_V','SaveFormat','Array');

% --- wire (branch the tile-3 ADC line into the Buffer) ---
L=@(s,d) add_line(nm,s,d,'autorouting','on');
L('RF_Chain3_16QAM/1','RFDC_Buf/1');       % branch of RF_Chain3 -> Chzr_16QAM
L('RFDC_Buf/1','RFDC3/4');
L('RFDC_dD/1','RFDC3/1'); L('RFDC_dDQ/1','RFDC3/2'); L('RFDC_dDV/1','RFDC3/3');
L('RFDC3/1','RFDC_tDac/1'); L('RFDC3/2','RFDC_twI/1'); L('RFDC3/3','RFDC_twQ/1'); L('RFDC3/4','RFDC_twV/1');
save_system(nm);

% --- compile check (not full sim; CE run is multi-hour) ---
try
  set_param(nm,'SimulationCommand','update'); set_param(nm,'SimulationCommand','stop');
  fprintf('INTEGRATED + COMPILES OK: %s.slx (RFDC tile-3 alongside Chzr_16QAM)\n', nm);
catch e
  fprintf('COMPILE ERR: %s\n', regexprep(e.message,'\s+',' '));
  if ~isempty(e.cause), fprintf('cause: %s\n', regexprep(e.cause{1}.message,'\s+',' ')); end
end
end

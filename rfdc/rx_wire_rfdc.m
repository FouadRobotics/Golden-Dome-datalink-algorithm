function rx_wire_rfdc()
%RX_WIRE_RFDC  Finish the single-block RF Data Converter receiver after the
%   Customize interface has been set up in the GUI (6 ADC channels enabled:
%   adc11/12/21/22/31/41, all DAC off). This sets the per-channel numeric
%   parameters, adds one Buffer per tile ADC stream, wires the RF_ChainN ADC
%   outputs to the ADC Vin ports, logs the I/Q/Valid outputs, and compiles.
%
%   Does NOT touch RFInterface or the channel Enable flags (preserves the GUI
%   Customize selection). Idempotent: removes its own buffers/sinks first.
%
%   Customize port map (6 in / 18 out):
%     in : 1 adcT0Ch0  2 adcT0Ch1  3 adcT1Ch0  4 adcT1Ch1  5 adcT2Ch0  6 adcT3Ch0
%     out: (I,Q,Valid) x6 in the same channel order, ports 1..18

warning('off','all');
here=fileparts(mfilename('fullpath')); prj=fileparts(here);
cd(prj); addpath(here);
nm='rx_frontend_rfdc'; mp=fullfile(here,[nm '.slx']);
if ~bdIsLoaded(nm), load_system(mp); end
b=[nm '/RFDC'];
assert(strcmp(get_param(b,'RFInterface'),'Customize'), ...
  'RFDC is not in Customize mode -- do the GUI channel setup first.');

% The block requires ALL enabled ADCs to share one stream clock = rate/(dec*spc),
% with spc <= 12. dec 4 everywhere; spc 5 on the 2.4 GSPS tiles, spc 8 on the
% 3.84 GSPS tile -> stream = 2400/20 = 3840/32 = 120 MHz for every channel.
% Baseband = rate/dec = 600 MHz (2.4 tiles) / 960 MHz (16-QAM).
%
% NOTE on the dual-band tiles (0: BFSK+CPFSK, 1: DQPSK+DPSK): each ADC's DDC is
% centred on its own band's fold, but the 600 MHz baseband also carries the
% tile-mate band (they share one physical ADC). Fully isolating them would need
% dec 8 on tile 1, which the "all ADCs same stream, spc<=12" rule forbids while
% 16-QAM stays at dec 4. That tile-mate energy is out-of-band for this band's
% channels and is rejected by the downstream matched-filter bank, so it is left
% in rather than re-planning frequencies or splitting 16-QAM to its own model.
% spec: {vinPort,[I Q V]out, band, ncoGHz, adcTag, tileParam, tileRateMHz, dec, spc, srcChain}
C = {
 1,[1 2 3],  'BFSK', -0.87,  'adc11','adcTile1SampleRate',2400,4, 5,'RF_Chain0_BFSK_CPFSK';
 2,[4 5 6],  'CPFSK',-0.18,  'adc12','adcTile1SampleRate',2400,4, 5,'RF_Chain0_BFSK_CPFSK';
 3,[7 8 9],  'DQPSK',-0.575, 'adc21','adcTile2SampleRate',2400,4, 5,'RF_Chain1_DQPSK_DPSK';
 4,[10 11 12],'DPSK', -0.27,  'adc22','adcTile2SampleRate',2400,4, 5,'RF_Chain1_DQPSK_DPSK';
 5,[13 14 15],'GMSK', -0.975, 'adc31','adcTile3SampleRate',2400,4, 5,'RF_Chain2_GMSK';
 6,[16 17 18],'16QAM',-1.16,  'adc41','adcTile4SampleRate',3840,4, 8,'RF_Chain3_16QAM';
};

% ---- 0) idempotent: remove prior buffers/sinks from this script ----
prev=find_system(nm,'SearchDepth',1,'Regexp','on','Name','^(RFDCbuf_|tw[IQV]_)');
for i=1:numel(prev)
  h=getSimulinkBlockHandle(prev{i});
  if h>0, lh=get_param(h,'LineHandles'); for f={'Inport','Outport'}, hs=lh.(f{1}); for j=1:numel(hs), if hs(j)>0, try,delete_line(hs(j));catch,end; end; end; end; delete_block(h); end
end

% ---- 1) params in ONE atomic set_param (mask checks "all ADC streams equal"
%         and "stream <= 500" on every set, so intermediate states must be
%         avoided -> set everything at once) ----
args = {'matchADCParam','off','adcSampleRate','2400','decimationMode','4','adcSamplesPerCycle','5'};
tilesDone=containers.Map();
for k=1:size(C,1)
  ap=C{k,5};
  args=[args, {[ap 'DecimationMode'],num2str(C{k,8}),[ap 'SamplesPerCycle'],num2str(C{k,9}), ...
    [ap 'MixerType'],'Fine',[ap 'MixerMode'],'Real->I/Q',[ap 'NCOFrequency'],num2str(C{k,4})}];
  if ~isKey(tilesDone,C{k,6}), args=[args,{C{k,6},num2str(C{k,7})}]; tilesDone(C{k,6})=1; end
end
set_param(b,args{:});

% ---- 2) one Buffer per tile ADC stream, wire Vin + log outputs ----
A=@(t,n,p) add_block(t,[nm '/' n],'Position',p);
L=@(s,d) add_line(nm,s,d,'autorouting','on');
% one Buffer per src chain, N = dec*spc (ADC Vin frame width) for that tile
bufOf=containers.Map(); srcs=unique(C(:,10),'stable'); yb=250;
for i=1:numel(srcs)
  idx=find(strcmp(C(:,10),srcs{i}),1); N=C{idx,8}*C{idx,9};   % Vin frame = dec*spc
  bn=['RFDCbuf_' num2str(i)];
  A('dspbuff3/Buffer',bn,[650 yb 700 yb+30]); set_param([nm '/' bn],'N',num2str(N),'V','0');
  L([srcs{i} '/1'],[bn '/1']); bufOf(srcs{i})=bn; yb=yb+130;
end
for k=1:size(C,1)
  band=C{k,3}; vin=C{k,1}; op=C{k,2}; y=200+(k-1)*80;
  L([bufOf(C{k,10}) '/1'],sprintf('RFDC/%d',vin));            % ADC Vin
  tg={'I','Q','V'};
  for j=1:3
    tw=['tw' tg{j} '_' band]; A('simulink/Sinks/To Workspace',tw,[1250 y+(j-1)*24 1320 y+18+(j-1)*24]);
    set_param([nm '/' tw],'VariableName',['rfdc_' band '_' tg{j}],'SaveFormat','Array');
    L(sprintf('RFDC/%d',op(j)),[tw '/1']);
  end
  fprintf('  %-6s: Vin in%-2d  dec%d spc%-2d  NCO %+6g  <- %s\n', band, vin, C{k,8}, C{k,9}, C{k,4}, C{k,10});
end
save_system(nm);

% ---- 3) compile check ----
try
  set_param(nm,'SimulationCommand','update'); set_param(nm,'SimulationCommand','stop');
  fprintf('\nBUILT + COMPILES OK: %s.slx (single RF Data Converter, all 6 comm DDCs)\n', nm);
catch e
  fprintf('\nCOMPILE ERR: %s\n', regexprep(e.message,'\s+',' '));
  if ~isempty(e.cause), for i=1:min(6,numel(e.cause)), fprintf('  cause: %s\n', regexprep(e.cause{i}.message,'\s+',' ')); end; end
end
end

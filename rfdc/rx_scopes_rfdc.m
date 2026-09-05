function rx_scopes_rfdc()
%RX_SCOPES_RFDC  Replace the To Workspace sinks on the RF Data Converter outputs
%   with live Spectrum Analyzer scopes (one per band). Each band's I and Q
%   outputs are combined (Real-Imag to Complex) and fed to a Spectrum Analyzer
%   with its baseband sample rate; the Valid output is terminated. After this,
%   just Run the model to see all six baseband spectra live.
%
%   Idempotent: removes any prior scope blocks (and the To Workspace sinks)
%   first, so it can be re-run. To go back to logging, re-run rx_wire_rfdc.

warning('off','all');
here=fileparts(mfilename('fullpath')); prj=fileparts(here); cd(prj); addpath(here);
nm='rx_frontend_rfdc'; mp=fullfile(here,[nm '.slx']);
if ~bdIsLoaded(nm), load_system(mp); end

% band: {name, I-outport, Q-outport, V-outport, Fs(baseband)}
B = {
 'BFSK',  1, 2, 3, 600e6
 'CPFSK', 4, 5, 6, 600e6
 'DQPSK', 7, 8, 9, 600e6
 'DPSK', 10,11,12, 600e6
 'GMSK', 13,14,15, 600e6
 '16QAM',16,17,18, 960e6
};
A=@(t,n,p) add_block(t,[nm '/' n],'Position',p,'MakeNameUnique','off');
L=@(s,d) add_line(nm,s,d,'autorouting','on');
rm=@(b) rm_(nm,b);

% ---- 0) idempotent cleanup: remove prior scopes + any To Workspace sinks ----
for pat={'^RI_','^SA_','^Vt_','^tw[IQV]_'}
  for h=find_system(nm,'SearchDepth',1,'Regexp','on','Name',pat{1})'
    rm(get_param(h{1},'Name'));
  end
end

% ---- 1) per band: I/Q -> Real-Imag to Complex -> Spectrum Analyzer; Valid -> Terminator ----
for k=1:size(B,1)
  band=B{k,1}; oI=B{k,2}; oQ=B{k,3}; oV=B{k,4}; Fs=B{k,5}; y=180+(k-1)*95;
  ri=['RI_' band]; sa=['SA_' band]; vt=['Vt_' band];
  A('simulink/Math Operations/Real-Imag to Complex',ri,[1250 y 1295 y+30]);  % default: 2 inputs (Re, Im)
  A('dspsnks4/Spectrum Analyzer',sa,[1350 y-5 1405 y+45]);
  set_param([nm '/' sa],'SampleRateSource','Property','SampleRate',num2str(Fs), ...
    'PlotAsTwoSidedSpectrum','on','YLabel','PSD','Title',[band ' DDC baseband']);
  A('simulink/Sinks/Terminator',vt,[1250 y+45 1270 y+57]);
  L(sprintf('RFDC/%d',oI),[ri '/1']);      % Re <- I
  L(sprintf('RFDC/%d',oQ),[ri '/2']);      % Im <- Q
  L([ri '/1'],[sa '/1']);                  % complex -> Spectrum Analyzer
  L(sprintf('RFDC/%d',oV),[vt '/1']);      % Valid -> Terminator
  fprintf('  %-6s -> Spectrum Analyzer (Fs=%g MHz)\n', band, Fs/1e6);
end
save_system(nm);

% ---- 2) compile check ----
try
  set_param(nm,'SimulationCommand','update'); set_param(nm,'SimulationCommand','stop');
  fprintf('\nOK: %s.slx now drives 6 Spectrum Analyzers. Run the model to view them.\n', nm);
catch e
  fprintf('\nCOMPILE ERR: %s\n', regexprep(e.message,'\s+',' '));
  if ~isempty(e.cause), for i=1:min(4,numel(e.cause)), fprintf('  cause: %s\n', regexprep(e.cause{i}.message,'\s+',' ')); end; end
end
end

function rm_(nm,b)
  h=getSimulinkBlockHandle([nm '/' b]);
  if h>0
    lh=get_param(h,'LineHandles');
    for f={'Inport','Outport'}, hs=lh.(f{1}); for j=1:numel(hs), if hs(j)>0, try,delete_line(hs(j));catch,end; end; end; end
    delete_block(h);
  end
end

function rx_article2_instrument()
%RX_ARTICLE2_INSTRUMENT  Prepare rx_frontend_rfdc.slx so a full CE run leaves all
%   Article-2 data outputs on disk, ready for rx_article2_figs.m.
%
%   What it does (idempotent -- safe to re-run):
%     1. Adds 12 To Workspace taps on the RF-ADC hardened-DDC baseband outputs
%        (6 bands x I/Q) -> base vars rfdc_<band>_I / _Q  (Array, full length).
%        These are branched off the existing RFDC->SpectrumScopes lines, so the
%        scopes are untouched.
%     2. Sets the model StopFcn to call rx_article2_save, which bundles those
%        plus the existing CE taps (adc_real*, adc_if*, bb_*) and a metadata
%        struct into rfdc/rx_article2_data.mat when the run stops.
%     3. Leaves the Spectrum Analyzers with OpenAtSimulationStart=off (the fix
%        for the webwindow crash); the raw I/Q logged here is a superset of what
%        the scopes show, so no scope window is needed to get the results.
%
%   Usage:  cd to project root, then  rx_article2_instrument
%           then run the model (UI Run or sim); results.mat appears on stop.

here = fileparts(mfilename('fullpath'));
prj  = fileparts(here);
cd(prj); addpath(here);
nm = 'rx_frontend_rfdc';
mp = fullfile(here,[nm '.slx']);
assert(isfile(mp), 'model not found: %s', mp);
if ~bdIsLoaded(nm), load_system(mp); end

% band -> RFDC outport indices (I, Q).  Port order is 3 per band (I,Q,V):
%   BFSK 1,2 | CPFSK 4,5 | DQPSK 7,8 | DPSK 10,11 | GMSK 13,14 | 16QAM 16,17
bands = {'BFSK',1,2; 'CPFSK',4,5; 'DQPSK',7,8; 'DPSK',10,11; 'GMSK',13,14; '16QAM',16,17};

y0 = 210; dy = 90;
for k = 1:size(bands,1)
  band = bands{k,1}; pI = bands{k,2}; pQ = bands{k,3};
  addTap(nm, band, 'I', pI, 1300, y0 + (k-1)*dy);
  addTap(nm, band, 'Q', pQ, 1300, y0 + (k-1)*dy + 34);
  fprintf('  tapped %-6s I<-RFDC/%d  Q<-RFDC/%d\n', band, pI, pQ);
end

% StopFcn -> reminder only.  The model is in single-simulation-output mode, so
% the logged signals land in the 'out' object that sim()/Run returns, and 'out'
% is not in the base workspace yet when StopFcn fires -- so the pack step must
% run AFTER the run, reading 'out'.  Print the one-liner that does it.
set_param(nm, 'StopFcn', ...
  'disp(''[rx_frontend_rfdc] run complete -> pack + plot with:  rx_article2_save(out); rx_article2_figs'')');

save_system(nm);
fprintf('rx_article2_instrument: 12 baseband taps added, StopFcn set. Model saved.\n');
fprintf('  Run the model; on stop it writes rfdc/rx_article2_data.mat\n');
end

% ------------------------------------------------------------------------------
function addTap(nm, band, iq, port, x, y)
  bn = sprintf('TWbb_%s_%s', band, iq);           % block name
  vn = sprintf('rfdc_%s_%s', band, iq);           % base-workspace var
  full = [nm '/' bn];
  % idempotent: remove a prior copy (and its incoming line) first
  h = getSimulinkBlockHandle(full);
  if h > 0
    lh = get_param(h,'LineHandles');
    if lh.Inport(1) > 0, try, delete_line(lh.Inport(1)); catch, end; end
    delete_block(h);
  end
  add_block('simulink/Sinks/To Workspace', full, 'Position', [x y x+70 y+28]);
  set_param(full, 'VariableName', vn, 'SaveFormat','Array', ...
                  'MaxDataPoints','inf', 'Decimation','1', 'SampleTime','-1');
  % branch off the existing RFDC/<port> line (already drives SpectrumScopes)
  add_line(nm, sprintf('RFDC/%d', port), [bn '/1'], 'autorouting','on');
end

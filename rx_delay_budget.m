function T = rx_delay_budget(chain)
%RX_DELAY_BUDGET  Group-delay / latency budget for one receiver chain, from the
%   measured S-parameters (analog stages) and the digital filter designs
%   (DDC decimation FIR + polyphase channelizer). Returns a table and prints it.
%
%   chain struct fields:
%     name, preselFile, ifFile (''=none), lnaFile ('' = flat), fc_presel, fc_if,
%     FsAdc, FsDdc, Dec, M, NumTapsPerBand, halfPoly (CE Outport)

gd = @(file,fc) local_sparam_gd(file,fc);

rows = {}; add = @(stage,ns) 0; %#ok
names = {}; delays = [];

% --- analog: preselect ---
names{end+1}='Preselect BPF (S-param)';      delays(end+1)=gd(chain.preselFile, chain.fc_presel);
% --- analog: LNA ---
if ~isempty(chain.lnaFile)
    names{end+1}='LNA (S-param)';            delays(end+1)=gd(chain.lnaFile, chain.fc_presel);
else
    names{end+1}='LNA (flat, no file)';      delays(end+1)=0;
end
% --- analog: mixer (ideal CE) ---
names{end+1}='Mixer (ideal)';                delays(end+1)=0;
% --- analog: IF filter ---
if ~isempty(chain.ifFile)
    names{end+1}='IF BPF (S-param)';         delays(end+1)=gd(chain.ifFile, chain.fc_if);
end
% --- CE Outport polyphase reconstruction ---
names{end+1}='CE Outport polyphase';         delays(end+1)=chain.halfPoly/chain.FsAdc;
% --- digital: DDC decimation FIR ---
hdec = designMultirateFIR(1, chain.Dec);     Ld=numel(hdec);
names{end+1}=sprintf('DDC FIR decim (D=%d, %d taps)',chain.Dec,Ld);
delays(end+1)=(Ld-1)/2/chain.FsAdc;
% --- digital: polyphase channelizer ---
Lp = chain.NumTapsPerBand*chain.M;
names{end+1}=sprintf('Channelizer polyphase (%d taps)',Lp);
delays(end+1)=(Lp-1)/2/chain.FsDdc;

total = sum(delays);
T = table(names(:), (delays(:))*1e9, 'VariableNames',{'Stage','GroupDelay_ns'});
fprintf('\n=== %s delay budget ===\n', chain.name);
for i=1:numel(names); fprintf('  %-34s %8.2f ns\n', names{i}, delays(i)*1e9); end
fprintf('  %-34s %8.2f ns  (%.1f samples @ %.2f GHz ADC)\n', 'TOTAL', total*1e9, ...
    total*chain.FsAdc, chain.FsAdc/1e9);
end

function g = local_sparam_gd(file, fc)
%LOCAL_SPARAM_GD  Group delay [s] of S21 at frequency fc, from a Touchstone file.
    if isempty(file); g = 0; return; end
    S  = sparameters(file);
    f  = S.Frequencies(:);  s21 = rfparam(S,2,1);
    ph = unwrap(angle(s21));
    gdv = -gradient(ph)./gradient(2*pi*f);          % group delay vs frequency
    g  = interp1(f, gdv, fc, 'linear', 'extrap');
end

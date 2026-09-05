function rx_article2_figs(datafile)
%RX_ARTICLE2_FIGS  Generate the Article-2 (rev) figures from a completed run of
%   rx_frontend_rfdc.slx, packed by rx_article2_save into rx_article2_data.mat.
%
%   Reflects the CURRENT model: 2.4 GSPS (tiles 0/1/2) + 3.84 GSPS
%   (tile 3), the single hardened RF-ADC DDC (NCO + decimate-by-4, in silicon),
%   and NO polyphase channelizer. The "recovered baseband" is the RF-ADC DDC I/Q
%   output itself (600 / 960 MS/s), which replaces the old channelizer-output figs.
%
%   Figures written to rfdc/article2_figs/:
%     A) rx_adcout<tile>.png        ADC output spectrum per tile (at its Fs)
%     B) rx_bb_<band>.png           recovered baseband: spectrum + I/Q time snippet
%     C) rx_ddc_<band>.png          DDC before/after: ADC output near the band,
%                                   and the same band after the DDC at baseband
%   Also prints a verification table (baseband occupied BW, peak offset).
%
%   Usage:  rx_article2_figs            % uses rfdc/rx_article2_data.mat
%           rx_article2_figs(file)      % explicit .mat

here = fileparts(mfilename('fullpath'));
if nargin < 1 || isempty(datafile)
    datafile = fullfile(here,'rx_article2_data.mat');
end
assert(isfile(datafile), 'data file not found: %s (run the model, then rx_article2_save(out))', datafile);
S = load(datafile);
assert(isfield(S,'meta'), 'meta missing from %s', datafile);
meta = S.meta;

figdir = fullfile(here,'article2_figs');
if ~exist(figdir,'dir'), mkdir(figdir); end

CONJ_FOR_DISPLAY = true;   % even Nyquist zones invert; conjugate so baseband reads upright

% ================= (A) ADC output spectrum per tile =================
tiles = struct( ...
  'var',   {'adc_real0','adc_real1','adc_real2','adc_real3'}, ...
  'Fs',    {2.40e9, 2.40e9, 2.40e9, 3.84e9}, ...
  'title', {'ADC 0  |  BFSK + CPFSK  |  2.4 GS/s (NZ2 folded)', ...
            'ADC 1  |  DQPSK + DPSK  |  2.4 GS/s (NZ3 / NZ4)', ...
            'ADC 2  |  GMSK  |  2.4 GS/s (IF 1.0 GHz, NZ1)', ...
            'ADC 3  |  16-QAM  |  3.84 GS/s (IF 1.2 GHz, NZ1)'});
for t = 1:numel(tiles)
    if ~isfield(S, tiles(t).var), fprintf('skip ADC%d (no %s)\n', t-1, tiles(t).var); continue; end
    [x,Fs] = tap_stream(S.(tiles(t).var), tiles(t).Fs);
    [P,f]  = welchpsd(x, Fs, 16384);
    fig = figure('Color','w','Position',[80 80 820 380],'Visible','off');
    plot(f/1e9, P, 'LineWidth',0.8); grid on; ylim([-90 5]);
    xlabel('GHz'); ylabel('dB (norm)'); title(tiles(t).title);
    fn = fullfile(figdir, sprintf('rx_adcout%d.png', t-1));
    exportgraphics(fig, fn, 'Resolution',130); close(fig);
    fprintf('saved %s\n', fn);
end

% ================= per-band baseband + DDC composite =================
fprintf('\n%-7s %-8s %-9s %-11s %-10s\n','band','FsBB','peak off','occBW-3dB','conj');
for k = 1:numel(meta.band)
    b = meta.band(k);
    if ~isfield(S,b.varI) || ~isfield(S,b.varQ)
        fprintf('skip %-6s (no baseband taps)\n', b.name); continue;
    end
    I = frame_stream(S.(b.varI));
    Q = frame_stream(S.(b.varQ));
    n = min(numel(I), numel(Q));
    z = complex(I(1:n), Q(1:n));
    z = z - mean(z);
    zc = z; if CONJ_FOR_DISPLAY && b.evenZoneConj, zc = conj(zc); end
    Fs = b.FsBaseband;

    % ---- (B) recovered baseband: spectrum + I/Q time snippet ----
    [Pb,fb] = welchpsd(zc, Fs, 4096);
    fig = figure('Color','w','Position',[70 70 1000 380],'Visible','off');
    tl = tiledlayout(1,2,'TileSpacing','compact','Padding','compact');
    nexttile;
    plot(fb/1e6, Pb, 'LineWidth',1.0); grid on; ylim([-90 5]); xlim([-Fs/2/1e6 Fs/2/1e6]);
    xline(0,'--'); xlabel('MHz (baseband)'); ylabel('dB (norm)');
    title(sprintf('%s recovered baseband spectrum  (%.0f MS/s)', b.name, Fs/1e6));
    nexttile;
    ns = min(n, round(Fs/1e6*2));                 % ~2 us snippet worth (capped)
    ns = min(ns, 1200);
    tt = (0:ns-1)/Fs*1e9;                          % ns
    zz = zc(1:ns); zz = zz / max(abs(zz)+eps);
    plot(tt, real(zz),'LineWidth',0.9); hold on; plot(tt, imag(zz),'LineWidth',0.9);
    grid on; ylim([-1.1 1.1]); xlabel('ns'); ylabel('norm amplitude');
    legend('I','Q','Location','northeast'); title(sprintf('%s baseband I/Q (time)', b.name));
    title(tl, sprintf('%s  |  RF-ADC hardened DDC output  |  NCO %+.3f GHz, decimate-by-%d', ...
        b.name, b.ncoGHz, b.dec));
    fn = fullfile(figdir, sprintf('rx_bb_%s.png', b.name));
    exportgraphics(fig, fn, 'Resolution',130); close(fig);
    fprintf('saved %s\n', fn);

    % ---- (C) DDC before/after composite ----
    adcvar = b.adcTap;
    if isfield(S, adcvar)
        [a,Fa] = tap_stream(S.(adcvar), b.FsAdc);
        [Pa,fa] = welchpsd(a, Fa, 16384);
        foldC = fold_centre(b.RFcarrier, b.LO, b.FsAdc);   % where the band sits at ADC output
        fig = figure('Color','w','Position',[70 70 1000 380],'Visible','off');
        tl2 = tiledlayout(1,2,'TileSpacing','compact','Padding','compact');
        nexttile;
        plot(fa/1e6, Pa, 'LineWidth',0.8); grid on; ylim([-90 5]);
        lo = max(0,(foldC-0.25*b.FsAdc)/1e6); hi = (foldC+0.25*b.FsAdc)/1e6; xlim([lo hi]);
        xline(foldC/1e6,'--',sprintf('%.0f MHz', foldC/1e6),'LabelHorizontalAlignment','center');
        xlabel('MHz'); ylabel('dB (norm)');
        title(sprintf('%s at ADC output (band at %.0f MHz)', b.name, foldC/1e6));
        nexttile;
        plot(fb/1e6, Pb, 'LineWidth',1.0); grid on; ylim([-90 5]); xlim([-Fs/2/1e6 Fs/2/1e6]);
        xline(0,'--'); xlabel('MHz (baseband)'); ylabel('dB (norm)');
        title(sprintf('after DDC: baseband (%.0f MS/s)', Fs/1e6));
        title(tl2, sprintf('%s DDC  |  in-silicon NCO down-convert by %.3f GHz, decimate by %d', ...
            b.name, abs(b.ncoGHz), b.dec));
        fn = fullfile(figdir, sprintf('rx_ddc_%s.png', b.name));
        exportgraphics(fig, fn, 'Resolution',130); close(fig);
        fprintf('saved %s\n', fn);
    end

    % ---- verification line ----
    [pk, occ] = bb_metrics(zc, Fs);
    fprintf('%-7s %-8.0f %-9.1f %-11.1f %-10d\n', b.name, Fs/1e6, pk/1e6, occ/1e6, b.evenZoneConj);
end
fprintf('\nDONE -> %s\n', figdir);
end

% ============================ helpers ============================
function [x,Fs] = tap_stream(v, FsDefault)
% CE tap -> real (or complex) column vector + sample rate.
if isa(v,'timeseries')
    d = squeeze(v.Data); t = v.Time;
    if isduration(t), t = seconds(t); end
    if numel(t) >= 2, Fs = 1/median(diff(t)); else, Fs = FsDefault; end
elseif isstruct(v) && isfield(v,'Data')          % struct-with-time format
    d = squeeze(v.Data); Fs = FsDefault;
    if isfield(v,'Time') && numel(v.Time)>=2, Fs = 1/median(diff(v.Time)); end
else
    d = squeeze(v); Fs = FsDefault;
end
if ~isvector(d)                                   % pick strongest column if multi
    if size(d,1) < size(d,2), d = d.'; end
    e = sqrt(mean(abs(double(d)).^2,1)); [~,c] = max(e); d = d(:,c);
end
x = double(d(:));
end

function s = frame_stream(v)
% RF-ADC DDC frame array [SPC x 1 x Nframes] (int16) -> serial column stream.
if isa(v,'timeseries'), v = v.Data; end
v = double(v);
v = squeeze(v);                 % [SPC x Nframes]  (or [SPC x 1] if one frame)
if isvector(v), s = v(:); else, s = reshape(v, [], 1); end   % column-major = time order
end

function fc = fold_centre(RF, LO, Fs)
% Where a carrier lands at the ADC output after any mix and Nyquist folding.
if LO > 0, f = RF - LO; else, f = RF; end       % IF (or RF for direct)
fc = abs(f);
half = Fs/2;
fc = mod(fc, Fs); if fc > half, fc = Fs - fc; end   % fold into [0, Fs/2]
end

function [PdB,f] = welchpsd(x, Fs, Nfft)
x = double(x(:)); x = x - mean(x);
cplx = ~isreal(x);
N = min(Nfft, 2^floor(log2(max(numel(x),64))));
if N < 64, PdB=[]; f=[]; return; end
w = 0.5 - 0.5*cos(2*pi*(0:N-1).'/(N-1)); step = floor(N/2);
ns = max(1, 1 + floor((numel(x)-N)/step)); P = zeros(N,1);
for s = 1:ns
    seg = x((s-1)*step + (1:N)) .* w;
    P = P + abs(fft(seg,N)).^2;
end
P = P/(ns*sum(w.^2));
if cplx, P = fftshift(P); f = (-N/2:N/2-1).'*(Fs/N);
else,    P = P(1:N/2);    f = (0:N/2-1).'*(Fs/N); end
PdB = 10*log10(P + 1e-20); PdB = PdB - max(PdB);
end

function [pk, occ] = bb_metrics(z, Fs)
% peak-offset frequency and -3 dB occupied bandwidth of a complex baseband.
[P,f] = welchpsd(z, Fs, 4096);
if isempty(P), pk=NaN; occ=NaN; return; end
[~,i] = max(P); pk = f(i);
above = f(P >= -3);
if isempty(above), occ = NaN; else, occ = max(above) - min(above); end
end

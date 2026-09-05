function rx_setup()
%RX_SETUP  Load the per-band CE baseband export and define all parameters the
%   rx_frontend Simulink model references. Called from the model PreLoadFcn /
%   InitFcn, and can be run manually before simulating.
%
%   Signal chain per ADC tile (see the agreed clock/channelizer plan):
%     tile  Fs_adc   bands            NZ / mix
%     0     4.8 GHz  BFSK,CPFSK       NZ1 direct
%     1     4.8 GHz  DQPSK,DPSK       NZ2 direct (conjugate)
%     2     4.8 GHz  GMSK             mix LO 5.3 -> IF 1.2, NZ1
%     3     3.84 GHz 16-QAM           mix LO 8.8 -> IF 1.2, NZ1

% --- make Touchstone files resolvable by bare filename ------------
if exist(fullfile(pwd,'sparams'),'dir'); addpath(fullfile(pwd,'sparams')); end

% --- locate newest per-band baseband export -----------------------
d = dir(fullfile('waveforms','*_rxsrc.mat'));
assert(~isempty(d), 'No *_rxsrc.mat in waveforms/. Run multiband_tx.m first.');
[~,i] = max([d.datenum]);
R = load(fullfile('waveforms', d(i).name));  rx = R.rxsrc;

% --- per-band source timeseries (complex baseband, ref fc0) -------
% index order from multiband_tx: 1 BFSK 2 CPFSK 3 DQPSK 4 DPSK 5 GMSK 6 16QAM
nm = {rx.band.name};
% --- input drive (compression toggle) -----------------------------
% RX_DRIVE (linear) scales the source into the front end. =1 -> linear
% operating point; >1 pushes the LNAs/mixers toward P1dB (compression).
% Set RX_DRIVE in the base workspace before simulating (rx_run_compare does
% this); default 1 when unset so rx_run_all stays linear.
Drive = 1;
if evalin('base','exist(''RX_DRIVE'',''var'')'); Drive = evalin('base','RX_DRIVE'); end
% RX_TRIM (fast demo): drop each band's leading dead time so activity starts at
% t=0, allowing a short StopTime to capture all bands (used by rx_run_compare).
Trim = false;
if evalin('base','exist(''RX_TRIM'',''var'')'); Trim = evalin('base','RX_TRIM'); end
% Nonlinearity OFF by default -> linear receiver (unconditionally stable in CE).
% rx_run_compare sets RX_NL=true to enable LNA/mixer compression for studies.
NL = false;
if evalin('base','exist(''RX_NL'',''var'')'); NL = evalin('base','RX_NL'); end
src = struct();
for k = 1:numel(rx.band)
    b   = rx.band(k);
    bbk = b.bb(:);
    if Trim
        on = find(abs(bbk) > 0.05*max(abs(bbk)), 1, 'first');
        if ~isempty(on); bbk = bbk(on:end); end
    end
    t  = (0:numel(bbk)-1)'/b.fs_bb;
    ts = timeseries(bbk*Drive, t);          % complex baseband, scaled by drive
    src.(matlab.lang.makeValidName(b.name)) = ts;
end
assignin('base','src_BFSK',  src.BFSK);
assignin('base','src_CPFSK', src.CPFSK);
assignin('base','src_DQPSK', src.DQPSK);
assignin('base','src_DPSK',  src.DPSK);
assignin('base','src_GMSK',  src.GMSK);
assignin('base','src_16QAM', src.x16QAM);   % makeValidName -> x16QAM

% --- helper to publish a scalar to the base workspace -------------
put = @(n,v) assignin('base', n, v);

% ===== Chain 3 : 16-QAM (mix LO 8.8 -> IF 1.2, 3.84 GSPS, NZ1) =====
q = rx.band(6);
put('FsAdc_3', 3.84e9);
put('StepCE_3', 1/3.84e9);                  % CE step = ADC sample period
put('LO_3',    8.8e9);
put('IF_3',    q.fc0 - 8.8e9);              % 1.2 GHz
put('hop_3',   q.hopSpacing);               % 80 MHz
put('M_3',     16);                         % channelizer bands
put('Dec_3',   3);                          % DDC decimation
put('FsDdc_3', 3.84e9/3);                   % 1.28 GHz
put('Nco_3',   (q.fc0-8.8e9) - q.hopSpacing/2);   % IF - hop/2 -> channels on bins
% Mixer: HMC220B (5-12 GHz). Conversion loss/NF always; intercepts only when NL.
put('MixLoss_3', -9);   put('MixNF_3', 9);
if NL, put('MixIP3_3',20); put('MixP1_3',9.5); put('MixIP2_3',38);
else,  put('MixIP3_3',Inf); put('MixP1_3',Inf); put('MixIP2_3',Inf); end
put('adcFS_3', 1.0);                        % ADC full-scale (normalize before 14-bit quant)
put('Qint14', 2^-13);                       % 14-bit uniform quantizer interval over +/-1
% DDC decimation lowpass (cutoff = FsDdc/2), applied at FsAdc
put('hdec_3', fir1(96, (3.84e9/3)/2 / (3.84e9/2)));

% ===== Chain 0 : BFSK + CPFSK (4.8 GSPS, NZ1 direct, dual-band) =====
put('FsAdc_0', 4.8e9);  put('StepCE_0', 1/4.8e9);  put('Ctr_0', 1.85e9);  % dual-band center
put('FsDdc_0', 240e6);
% BFSK: fc 1.5, hop 60, NZ1 upright
put('Nco_0a', 1.5e9 - 60e6/2);  put('Dec_0a', 20);  put('M_0a', 4);
% CPFSK: fc 2.2, hop 40, NZ1 upright
put('Nco_0b', 2.2e9 - 40e6/2);  put('Dec_0b', 20);  put('M_0b', 6);
put('adcFS_0', 12);                          % peak of summed real-passband ADC input ~9.7 (tune per run)

% ===== Chain 1 : DQPSK + DPSK (4.8 GSPS, NZ2 fold + conjugate) =====
put('FsAdc_1', 4.8e9);  put('StepCE_1', 1/4.8e9);  put('Ctr_1', 3.75e9);
put('FsDdc_1', 300e6);
% DQPSK: fc 3.0 -> fold 1.8 (inverted); Nco = fold - hop/2, conjugate downstream
put('Nco_1a', (4.8e9-3.0e9) - 50e6/2);  put('Dec_1a', 16);  put('M_1a', 6);
% DPSK: fc 4.5 -> fold 0.3 (inverted)
put('Nco_1b', (4.8e9-4.5e9) - 60e6/2);  put('Dec_1b', 16);  put('M_1b', 5);
put('adcFS_1', 240);                         % peak of summed real-passband ADC input ~187 (tune per run)

% ===== Chain 2 : GMSK (mix LO 5.3 -> IF 1.2, 4.8 GSPS, NZ1) =====
put('FsAdc_2', 4.8e9);  put('StepCE_2', 1/4.8e9);
put('LO_2', 5.3e9);     put('IF_2', 6.5e9 - 5.3e9);   % 1.2 GHz
% Mixer: HMC787A (3-10 GHz). Conversion loss/NF always; intercepts only when NL.
put('MixLoss_2', -9);   put('MixNF_2', 9);
if NL, put('MixIP3_2',24); put('MixP1_2',17); put('MixIP2_2',67);
else,  put('MixIP3_2',Inf); put('MixP1_2',Inf); put('MixIP2_2',Inf); end
put('Nco_2', (6.5e9-5.3e9) - 50e6/2);  put('Dec_2', 16);  put('M_2', 6);
put('FsDdc_2', 300e6);  put('adcFS_2', 1.0);

% ===== LNA nonlinearity (for compression studies) =================
% Output-referred P1dB / OIP3 from datasheets. Only bite when RX_DRIVE
% pushes the signal near these levels; harmless at the linear operating point.
if NL
    put('LNA_P1_012',20.3); put('LNA_IP3_012',27.7);   % PMA3-14LN+ (chains 0/1/2)
    put('LNA_P1_3',  15.0); put('LNA_IP3_3',  27.0);   % PMA-183PLN+ (chain 3)
else
    put('LNA_P1_012',Inf);  put('LNA_IP3_012',Inf);    % linear LNA (stable default)
    put('LNA_P1_3',  Inf);  put('LNA_IP3_3',  Inf);
end
put('CompDrive_dB', 35);                                % drive boost for the 'compressed' run

% ===== LO phase noise (ADI ADF5356 datasheet profile) =============
% Offsets [Hz] and phase noise [dBc/Hz]. LO2=5.3 GHz uses the ~5 GHz
% fundamental profile; LO3=8.8 GHz uses the x2 output doubler (+6 dB).
put('PN_off',   [1e3 1e4 1e5 1e6 1e7]);
put('PN_lvl_2', [-90 -108 -113 -135 -153]);   % ADF5356 @ ~5.3 GHz
put('PN_lvl_3', [-84 -102 -107 -129 -147]);   % ADF5356 @ ~8.8 GHz (doubler)

% stop time = duration of the longest band's content
dur = max(arrayfun(@(b) numel(b.bb)/b.fs_bb, rx.band));
put('RxStopTime', dur);

fprintf('rx_setup: loaded %s (%d bands). StopTime=%.1f us\n', d(i).name, numel(rx.band), dur*1e6);
end

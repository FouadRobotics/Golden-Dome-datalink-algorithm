function rx_run_compare(chain, stopTime)
%RX_RUN_COMPARE  Run a mixer chain twice -- linear vs driven-into-compression --
%   and overlay the effect at pre-mix, post-mix, and the ADC time domain.
%
%   rx_run_compare          % Chain 3 (16-QAM), default window
%   rx_run_compare(2)       % Chain 2 (GMSK)
%   rx_run_compare(3, 9e-6) % explicit stop time
%
%   Compression is toggled by RX_DRIVE (input drive). The linear run uses
%   RX_DRIVE=1; the compressed run boosts drive by CompDrive_dB so the LNA +
%   mixer approach their P1dB. Both runs carry the same signal+jammer+thermal.

if nargin<1 || isempty(chain), chain = 3; end
if nargin<2 || isempty(stopTime)
    stopTime = 2.5e-6;   % short window; RX_TRIM makes all bands active from t=0
end
here = fileparts(mfilename('fullpath')); cd(here); addpath(here, fullfile(here,'sparams'));
mdl = 'rx_frontend'; if ~bdIsLoaded(mdl), load_system(mdl); end
assignin('base','RX_TRIM',true);   % fast demo: drop leading dead time
assignin('base','RX_NL',true);     % enable LNA/mixer nonlinearity for compression
rx_setup();
set_param(mdl,'FixedStep','1/19.2e9','StopTime',num2str(stopTime,'%.10g'));
suf = num2str(chain);
preN = ['bb_presel' suf]; mixN = ['bb_mix' suf]; adcN = ['adc_real' suf];

% --- linear run ---
fprintf('Chain %d: linear run (RX_DRIVE=1)...\n', chain);
assignin('base','RX_DRIVE',1);      t0=tic; outL = sim(mdl); fprintf('  %.0f s\n',toc(t0));
[preL,FsP]=local_get(outL.(preN));

% --- auto-calibrate drive: bring mixer input ~overdrive dB past its P1dB ---
P1in    = evalin('base', ['MixP1_' suf]);                        % mixer input P1dB [dBm]
Pin_dBm = 10*log10(mean(abs(preL).^2)/(2*50)/1e-3);             % mixer input power [dBm]
overdrive = 4;
CompDrive_dB = min(60, max(6, (P1in+overdrive) - Pin_dBm));     % clamp to sane range
Drive = 10^(CompDrive_dB/20);
fprintf('  mixer-in %.1f dBm (P1dB %.1f) -> drive +%.1f dB for compressed run\n', Pin_dBm, P1in, CompDrive_dB);

% --- compressed run ---
fprintf('Chain %d: compressed run...\n', chain);
assignin('base','RX_DRIVE',Drive);  t0=tic; outC = sim(mdl); fprintf('  %.0f s\n',toc(t0));
evalin('base','clear RX_DRIVE RX_TRIM RX_NL');   % restore defaults for other scripts

[preC,~]=local_get(outC.(preN));
[mixL,FsM]=local_get(outL.(mixN));  [mixC,~]=local_get(outC.(mixN));
[adcL,FsA]=local_get(outL.(adcN));  [adcC,~]=local_get(outC.(adcN));
adcCs = adcC / Drive;               % de-scale compressed ADC so peaks are comparable

figure('Name',sprintf('Chain %d compression',chain),'Color','w','Position',[60 60 1150 850]);
tl = tiledlayout(3,1,'TileSpacing','compact','Padding','compact');

nexttile;
[PlL,f1]=local_psd(preL,FsP); [PlC,~]=local_psd(preC,FsP);
plot(f1/1e6,PlL,'LineWidth',0.9); hold on; plot(f1/1e6,PlC,'LineWidth',0.9);
grid on; xlabel('MHz'); ylabel('dB (norm)'); ylim([-80 5]);
legend('linear','compressed','Location','southwest');
title('Pre-mix (after preselect / mixer RF input) -- spectral regrowth under compression');

nexttile;
[PmL,f2]=local_psd(mixL,FsM); [PmC,~]=local_psd(mixC,FsM);
plot(f2/1e6,PmL,'LineWidth',0.9); hold on; plot(f2/1e6,PmC,'LineWidth',0.9);
grid on; xlabel('MHz'); ylabel('dB (norm)'); ylim([-80 5]);
legend('linear','compressed','Location','southwest');
title('Post-mix (mixer IF output) -- intermodulation / regrowth');

nexttile;
% time window around a high-amplitude active region of the linear ADC stream
[~,ipk]=max(abs(adcL)); w=200; i1=max(1,ipk-w); i2=min(numel(adcL),ipk+w);
tt=((i1:i2)-i1)/FsA*1e9;
plot(tt, adcL(i1:i2),'LineWidth',0.9); hold on; plot(tt, adcCs(i1:i2),'LineWidth',0.9);
grid on; xlabel('ns'); ylabel('ADC real (aligned)');
legend('linear','compressed (\div drive)','Location','northeast');
title('ADC time domain -- peak flattening under compression');

title(tl, sprintf('Chain %d: linear vs compressed (drive +%g dB)  [LNA %s + mixer P1dB]', ...
    chain, CompDrive_dB, ternary(chain==3,'PMA-183PLN+','PMA3-14LN+')));
png = fullfile(here, sprintf('rx_chain%d_compression.png',chain));
exportgraphics(gcf, png, 'Resolution',130); fprintf('saved %s\n', png);

% quick numeric read: how hard is it compressing?
gL = rms(mixL)/rms(preL); gC = rms(mixC)/rms(preC);
fprintf('conversion gain  linear=%.3f  compressed=%.3f  -> %.2f dB gain compression\n', ...
    gL, gC, 20*log10(gC/gL));
end

function [x,Fs]=local_get(v)
    if isa(v,'timeseries'), x=squeeze(v.Data); t=v.Time;
    elseif isa(v,'timetable'), x=v{:,1}; if iscell(x),x=cell2mat(x);end; t=seconds(v.Properties.RowTimes);
    else, x=v; t=[]; end
    x=double(x); if isrow(x), x=x.'; end
    if numel(t)<2, Fs=NaN; else, Fs=1/median(diff(t)); end
end
function [PdB,f]=local_psd(x,Fs)
    x=x-mean(x); N=min(4096,2^floor(log2(numel(x)))); w=hann(N); st=N/2;
    ns=max(1,1+floor((numel(x)-N)/st)); P=zeros(N,1);
    for s=1:ns, seg=x((s-1)*st+(1:N)).*w; P=P+abs(fft(seg,N)).^2; end
    P=fftshift(P/(ns*sum(w.^2))); f=(-N/2:N/2-1)*(Fs/N);
    PdB=10*log10(P+1e-20); PdB=PdB-max(PdB);
end
function y=ternary(c,a,b), if c, y=a; else, y=b; end, end

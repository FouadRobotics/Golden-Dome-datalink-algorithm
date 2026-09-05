function rx_p1db_sweep()
%RX_P1DB_SWEEP  Generate an NI-style 1 dB gain-compression plot for the receiver's
%   two mixed-IF chains (GMSK, 16-QAM): output power vs input power (dBm), with the
%   ideal-linear reference and the 1 dB compression point marked.
%
%   The curve is the LNA -> mixer cascade, built from the SAME datasheet parameters
%   the Circuit-Envelope model uses:
%     - LNA small-signal gain = measured |S21| from sparams/lna_pma*.s2p at the band
%     - LNA output P1dB  = LNA_P1_* ;  mixer conversion gain = MixLoss_* (-9 dB)
%     - mixer input P1dB = MixP1_*   (from rx_setup / datasheets)
%   Each stage is a Rapp-type soft-compression AM/AM calibrated so that its gain
%   compresses by exactly 1 dB at its specified P1dB. Output -> rfdc/article2_figs/.

here = fileparts(mfilename('fullpath'));
prj  = fileparts(here);
sp   = fullfile(prj,'sparams');
figdir = fullfile(here,'article2_figs'); if ~exist(figdir,'dir'), mkdir(figdir); end

% LNA small-signal gain from the measured S-parameters at each chain's band.
% sparams/lna_pma*.s2p is verified bit-exact against the Mini-Circuits datasheet
% s2p (PMA3-14LN+ ~22 dB, PMA-183PLN+ ~24 dB -- the "14"/"18" are the GHz spans,
% not the gain). See rx_sparam_audit.
gLNA_gmsk = s21dB(fullfile(sp,'lna_pma314.s2p'), 6.5e9);   % PMA3-14LN+  @ GMSK RF
gLNA_qam  = s21dB(fullfile(sp,'lna_pma183.s2p'), 10.0e9);  % PMA-183PLN+ @ 16-QAM RF

% chain = {label, LNA gain dB, LNA OP1dB dBm, mixer conv-gain dB, mixer INPUT P1dB dBm, part}
chains = {
  'GMSK (chain 2)  \bullet HMC787A',  gLNA_gmsk, 20.3, -9, 17.0, 'PMA3-14LN+ + HMC787A';
  '16-QAM (chain 3) \bullet HMC220B', gLNA_qam,  15.0, -9,  9.5, 'PMA-183PLN+ + HMC220B';
};

Pin = (-60:0.1:5).';                         % LNA input power sweep [dBm]

fig = figure('Color','w','Position',[60 60 1150 470],'Visible','off');
tl  = tiledlayout(1,2,'TileSpacing','compact','Padding','compact');

for c = 1:size(chains,1)
  lbl=chains{c,1}; Glna=chains{c,2}; OP1lna=chains{c,3};
  Gmix=chains{c,4}; inP1mix=chains{c,5};
  outP1mix = inP1mix + Gmix;                 % mixer output P1dB (conv-gain referred)
  Gcasc = Glna + Gmix;

  % cascade AM/AM: LNA stage then mixer stage
  pL = stage(Pin, Glna, OP1lna);
  pM = stage(pL,  Gmix, outP1mix);
  ideal = Pin + Gcasc;                        % small-signal (ideal linear) output

  % cascade 1 dB compression point: where ideal - actual crosses 1 dB
  comp = ideal - pM;
  k = find(comp >= 1, 1, 'first');
  if isempty(k), iP1=NaN; oP1=NaN; else
    % linear-interp the crossing
    x=[Pin(k-1) Pin(k)]; y=[comp(k-1) comp(k)];
    iP1 = interp1(y, x, 1);                   % input P1dB (cascade)
    oP1 = interp1(Pin, pM, iP1);              % output at that input
  end

  nexttile; hold on; grid on; box on;
  hIdeal = plot(Pin, ideal, '--', 'Color',[.5 .5 .5], 'LineWidth',1.0);   % ideal linear
  hAct   = plot(Pin, pM, 'LineWidth',1.8, 'Color',[0 0.45 0.74]);         % actual (compressed)
  xlim([-60 5]); ylim([-58 22]);
  if ~isnan(iP1)
    yl=ylim; xl=xlim;
    plot([iP1 iP1],[yl(1) oP1],':','Color',[0.85 0.1 0.1]);
    plot([xl(1) iP1],[oP1 oP1],':','Color',[0.85 0.1 0.1]);
    hP1 = plot(iP1, oP1, 'o', 'MarkerSize',8, 'MarkerFaceColor',[0.85 0.1 0.1], 'MarkerEdgeColor','k');
    text(xl(2)-1.5, yl(1)+16, sprintf('1 dB compression point\\newlineP_{in}  = %.1f dBm\\newlineP_{out} = %.1f dBm', iP1, oP1), ...
        'FontSize',9.5, 'Color',[0.5 0 0], 'HorizontalAlignment','right', 'VerticalAlignment','top', ...
        'BackgroundColor',[1 1 1 ], 'EdgeColor',[0.8 0.6 0.6], 'Margin',3);
    legend([hIdeal hAct hP1], {'ideal linear','LNA + mixer (compressed)','1 dB compression point'}, ...
        'Location','northwest', 'FontSize',8);
  else
    legend([hIdeal hAct], {'ideal linear','LNA + mixer (compressed)'}, 'Location','northwest', 'FontSize',8);
  end
  xlabel('Input power  P_{in}  [dBm]'); ylabel('Output power  P_{out}  [dBm]');
  title(sprintf('%s   (cascade gain %.1f dB)', lbl, Gcasc), 'FontSize',10);
end
title(tl, 'Receiver mix-chain 1 dB gain compression  (LNA + mixer cascade, from measured S_{21} and datasheet P1dB)', 'FontWeight','bold');
fn = fullfile(figdir,'rx_p1db.png');
exportgraphics(fig, fn, 'Resolution',150); close(fig);
fprintf('saved %s\n', fn);
end

% ---- one nonlinear stage: Rapp AM/AM calibrated to 1 dB compression at OP1dB ----
function poutdBm = stage(pindBm, G_dB, OP1dB_out)
  if ~isfinite(OP1dB_out)                     % linear stage
    poutdBm = pindBm + G_dB; return;
  end
  psmooth = 2.5;
  g = 10^(G_dB/20);
  % input at which the *ideal* output equals OP1dB+1 (definition of 1 dB comp)
  pin1 = OP1dB_out + 1 - G_dB;
  vin1 = dbm2v(pin1);
  vtarget = dbm2v(OP1dB_out);                 % actual output there = OP1dB
  % solve saturation voltage so Rapp gives vtarget at vin1
  rapp = @(vin,vsat) g.*vin ./ (1 + (g.*vin./vsat).^(2*psmooth)).^(1/(2*psmooth));
  vsat = fzero(@(vs) rapp(vin1,vs) - vtarget, dbm2v(OP1dB_out+3));
  vout = rapp(dbm2v(pindBm), vsat);
  poutdBm = v2dbm(vout);
end

function v = dbm2v(pdbm)                       % dBm (into 50 ohm) -> rms volts
  v = sqrt(50 .* 10.^((pdbm-30)/10));
end
function p = v2dbm(v)
  p = 10*log10((v.^2)/50) + 30;
end
function gdB = s21dB(file, f0)                 % |S21| in dB at f0 from a .s2p
  if isfile(file)
    S = sparameters(file);
    s21 = rfparam(S, 2, 1);
    gdB = interp1(S.Frequencies, 20*log10(abs(s21)), f0, 'linear', 'extrap');
  else
    warning('s2p not found: %s -- using nominal gain', file); gdB = 14;
  end
end

function rx_plan_c()
%RX_PLAN_C  Frequency-plan overrides, applied AFTER rx_setup, for the
%   single-RF-Data-Converter receiver model rx_frontend_rfdc.slx.
%
%   Retunes tiles 0/1/2 from 4.8 GSPS to a unified 2.4 GSPS (= 19.2/8, an
%   integer 2400 MSPS clean CE subrate the SoC Blockset RF Data Converter block
%   accepts, <= 4.096 GSPS). Keeps the ORIGINAL band pairs and ORIGINAL
%   preselect .s2p files unchanged; only the ADC sample rate and (for GMSK) the
%   mixer LO move. Tile 3 (16-QAM) stays as rx_setup defines it (3.84 GSPS).
%
%   Why 2.4 GSPS: at 3.84 (the max clean subrate) both original close pairs
%   fold-collide; at 2.4 they de-collide with no Nyquist-edge straddle, so the
%   real preselects still apply. See memory rx-rfdc-planC / Rx_SigProc_DSE.md.
%
%   The polyphase channelizers (float Chzr_*) are removed in this model, and the
%   single RF Data Converter block is the only front-end DDC, so the old Chzr
%   NCO/decimation vars are no longer used here — only the ADC-rate and GMSK
%   LO/IF vars matter. The per-band DDC NCOs live on the RF Data Converter block
%   itself (set by rx_build_rfdc_full.m), fold - hop/2 in GHz:
%     BFSK -0.87  CPFSK -0.18  DQPSK -0.575  DPSK -0.27  GMSK -0.975  16QAM -1.16
%
%   Called from rx_frontend_rfdc.slx InitFcn/PreLoadFcn as:  rx_setup; rx_plan_c;
%   Golden rx_frontend.slx keeps calling plain rx_setup (stays at 4.8 GSPS).
%
%   Folds @ 2.4 GSPS (Fs/2 = 1.2 GHz):
%     BFSK  1.5 -> NZ2 fold 0.90    CPFSK 2.2 -> NZ2 fold 0.20
%     DQPSK 3.0 -> NZ3 fold 0.60    DPSK  4.5 -> NZ4 fold 0.30
%     GMSK  mix LO 5.5 -> IF 1.0 -> NZ1 fold 1.00

put = @(n,v) assignin('base', n, v);

% ===== Tiles 0/1/2 : unified 2.4 GSPS (RF carriers + preselects unchanged) =====
Fs = 2.4e9;
put('FsAdc_0', Fs); put('StepCE_0', 1/Fs);
put('FsAdc_1', Fs); put('StepCE_1', 1/Fs);
put('FsAdc_2', Fs); put('StepCE_2', 1/Fs);

% ADC full-scale retune for 2.4 GSPS. The tile-0 summed real passband peaks ~250
% at 2.4 GSPS (vs ~9.7 at 4.8), so the stock adcFS_0=12 drove the normalized ADC
% input to +/-20 and SATURATED the RF Data Converter -> broadband noise on
% BFSK/CPFSK. Set adcFS_0 = peak/0.81 ~= 310 (matches tile-1's healthy ~0.82).
put('adcFS_0', 310);

% ===== Tile 2 : GMSK mixer LO 5.3 -> 5.5 so IF 1.2 -> 1.0 GHz =====
% Clears the 2.4 GSPS Nyquist edge (1.2 GHz) while staying inside the real IF
% filter if_chain2.s2p passband [0.83, 1.71] GHz.
put('LO_2', 5.5e9);
put('IF_2', 6.5e9 - 5.5e9);          % 1.0 GHz

fprintf(['rx_plan_c: frequency plan applied. Tiles 0/1/2 @ 2.4 GSPS ' ...
         '(GMSK LO 5.5/IF 1.0), tile 3 @ 3.84 GSPS. Single RF Data Converter DDC.\n']);
end

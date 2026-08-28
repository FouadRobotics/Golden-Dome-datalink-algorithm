%% multiband_tx.m
%  Simultaneous multiband, multi-modulation, frequency-hopped transmitter.
%
%  Six independent modulation "band units" are transmitted AT THE SAME TIME,
%  separated in frequency, and summed into ONE real passband waveform:
%
%     unit  modulation   band   default centre   bits/symbol
%     ----  -----------  -----  ---------------   -----------
%      1    BFSK         L      1.50 GHz          1   (binary FSK, switched osc.)
%      2    CPFSK        S      2.00 GHz          1   (continuous-phase, Sunde's)
%      3    DQPSK        S      3.00 GHz          2   (pi/4-DQPSK, differential)
%      4    DPSK         C      4.50 GHz          1   (differential BPSK)
%      5    GMSK         C      6.50 GHz          1   (Gaussian MSK, h = 1/2)
%      6    16-QAM       X      9.00 GHz          4   (Gray-coded)
%
%  Every band covers a distinct RF band (L / S / C / X) and every band unit
%  frequency-hops among its own channel set, so at any instant all six
%  modulations are over the air, each on a randomly chosen carrier inside its
%  band. All six streams share a common sample clock fs, chosen high enough to
%  represent the X-band carriers as a true real passband signal (Nyquist).
%
%  Each modulation carries its own PHYSICALLY-APPROPRIATE anomaly model, in the
%  same spirit as the CPFSK phase / bit-clock / deviation tolerances:
%     BFSK   - tone-deviation error, symbol-clock jitter
%     CPFSK  - phase-trajectory error, deviation error, symbol-clock jitter
%     DQPSK  - differential-phase error, IQ gain/phase imbalance, phase noise,
%              symbol-clock jitter
%     DPSK   - differential-phase error, IQ imbalance, symbol-clock jitter
%     GMSK   - BT (Gaussian-bandwidth) error, deviation error, symbol jitter
%     16-QAM - IQ gain/phase imbalance, EVM (additive), phase noise, symbol jitter
%  Each anomaly redraws on a selectable schedule: 'none' | 'burst' (once per
%  transmission) | 'hop' (once per dwell) | 'bit' (per symbol)
%
%  On top of the modulators, two SHARED channel impairments hit the finished
%  composite: spot-noise jammer(s) parked on chosen frequencies, and broadband
%  thermal AWGN. Both are referenced to the true active burst power.
%
%  No toolboxes beyond what cpfsk_tx.m already used (de2bi, awgn); the pulse
%  shaping, Gaussian/RC filters, STFT and CRC are all done by hand.

% clear; clc; close all;

%% ==================================================================
%  1. Global parameters (sample clock, framing, channel, save, plots)
%  ==================================================================

% --- Framing (per-modulation frame maps) --------------------------
% Each modulation family uses its OWN frame structure - a receiver must match
% the per-modulation layout:
%   CPFSK/DPSK : [ PREAMBLE 8 | SFD 5 | HDR | PAYLOAD 64 | CRC-16 ]        (standard)
%   BFSK       : [ PREAMBLE 16 | SYNC 7 | HDR | PAYLOAD 64 | CRC-8 ]
%                long preamble + Barker-7 for robust non-coherent acquisition,
%                lighter 8-bit CRC.
%   GMSK       : [ TAIL 3 | HDR | PAYLOAD 32 | MIDAMBLE 26 | PAYLOAD 32 | CRC-16 | TAIL 3 ]
%                GSM-style burst - training sequence in the MIDDLE, tail bits.
%   DQPSK      : [ UW 12 | HDR | PAYLOAD 64 | COLOURCODE 8 | CRC-16 ]
%                unique-word sync + trailing network/colour code (TETRA/NADC-like).
%   16-QAM     : [ PREAMBLE 8 | PILOT 16 | SFD 5 | FEC( HDR+PAYLOAD+CRC-16 ) ]
%                pilot + Hamming(7,4) FEC.
% PILOT is a fixed 16-bit field for coherent 16-QAM: it maps to the four
% constellation CORNERS (3,3)(3,-3)(-3,3)(-3,-3) -- geometrically diverse known
% symbols that let the receiver estimate carrier phase, gain and IQ imbalance in
% one shot (the alternating preamble alone gives only clustered QAM points).
% PAYLOAD is always the 8-char (64-bit) message; HDR is the per-dwell sequence
% number (auto-sized).
CHARS_PER_MSG = 8;
BITS_PER_MSG  = 8*CHARS_PER_MSG;                    % 64-bit payload
HDR_BITS      = 3;                                  % sequence number (auto-grown)
PREAMBLE      = repmat([1 0], 1, 4);               % 8b  1010...    (std / QAM)
PREAMBLE16    = repmat([1 0], 1, 8);               % 16b long acq   (BFSK)
SFD           = [1 1 1 0 1];                        % Barker-5 sync  (std / QAM)
SYNC7         = [1 1 1 0 0 1 0];                    % Barker-7 sync  (BFSK)
PILOT         = [1 0 1 0  1 0 0 0  0 0 1 0  0 0 0 0]; % 16b -> QAM corners
TAIL          = [0 0 0];                            % GSM tail bits  (GMSK)
MIDAMBLE      = [0 0 1 0 0 1 0 1 1 1 0 0 0 0 1 0 0 0 1 0 0 1 0 1 1 1]; % 26b GSM TSC0 (GMSK)
UW12          = [1 1 0 1 0 0 1 1 1 0 0 1];          % 12b unique word (DQPSK)
COLORCODE     = [1 0 1 1 0 0 1 0];                  % 8b network code (DQPSK)

% --- Message payloads ---------------------------------------------
% MSG_MODE = 'random' - every dwell carries a fresh random CHARS_PER_MSG-char
%                       payload drawn uniformly from MSG_CHARSET (default).
%          = 'fixed'  - use each band's msgs list, cycling if more dwells than
%                       messages (the old behaviour).
% Whatever is actually sent (one payload per dwell) is written to a companion
% "<txfile>_msgs.mat" alongside the waveform, so a receiver can check decoded
% payloads against ground truth. Use rng(...) below for a reproducible draw.
MSG_MODE    = 'random';
MSG_CHARSET = ['A':'Z' '0':'9'];

c0 = 299792458;                                     % speed of light [m/s] (Doppler)

% --- Sample clock -------------------------------------------------
% fs is derived AFTER the bands are defined, from the highest occupied RF
% frequency, so it always satisfies Nyquist for whatever bands you configure.
% OSR is the oversampling ratio applied to that highest frequency; 2.6 keeps
% the composite comfortably above Nyquist without bloating the sample count.
% (The composite time-domain plot is a GHz blur regardless - the informative
% views are the spectrum, the spectrogram and the constellations - so there is
% no reason to pay for the ~4x oversampling cpfsk_tx.m used for legible cycles.)
OSR = 2.6;

% --- Dead time around the whole transmission, in symbol periods ----
preRange  = [150 150];       % leading dead time drawn per band (bands unaligned)
postRange = [100 100];       % trailing dead time drawn per band
guardSyms = 0;             % dead symbols BETWEEN hops within a band

% Raised-cosine on/off ramp at each dwell edge, in symbols (splatter control).
rampSyms  = 0.5;

% --- Transmit reconstruction filter -------------------------------
% Each dwell's complex baseband is band-limited before up-conversion, modelling
% the transmit output/reconstruction filter every real radio has. This is what
% CONTAINS the BFSK switched-oscillator splatter: its hard per-symbol phase
% resets otherwise radiate energy only tens of dB down across GHz of spectrum,
% sitting under every other band. The passband is TX_FILT_FACTOR * occBW per
% band - wide enough to leave the already well-contained modulations essentially
% untouched, tight enough to keep each modulator inside its own channel.
%   TX_FILTER      - master enable
%   TX_FILT_FACTOR - two-sided passband = TX_FILT_FACTOR * occBW (per band)
% A band may override with a txFiltBW field (explicit two-sided passband [Hz]).
TX_FILTER      = true;
TX_FILT_FACTOR = 1.5;

% --- Dwell count (how many hopping frames each comm sends) ---------
% DWELL_MODE selects how the per-comm frame count (nDwell) is set:
%   'channels' - nDwell = Nchan: exactly one frame per channel. With 'perm' that
%                is a full permutation (every channel used once); with 'iid' it
%                is Nchan independent draws. [default]
%   'duration' - send enough frames (each a random payload) to fill a target
%                ACTIVE_TIME on-air window, so faster comms send MORE frames to
%                last as long; LONG_MOD is stretched by LONG_FACTOR to be the
%                longest on the air. (ACTIVE_TIME/LONG_* below apply only here.)
DWELL_MODE  = 'channels';
ACTIVE_TIME = 80e-6;       % used only when DWELL_MODE = 'duration'
LONG_MOD    = 'qam16';
LONG_FACTOR = 2.0;

% --- Channel impairments (applied to the summed composite) ---------
% Thermal noise: broadband AWGN across the whole Nyquist band.
THERMAL_ENABLE = true;
THERMAL_SNR_DB = 30;       % normal receiver noise floor (typical operating SNR)

% Spot-noise jammer(s): band-limited Gaussian noise. JAM_MODE selects placement:
%   'each-band' - ONE barrage jammer per comm/band unit, centred on that band's
%                 fc0 and (by default) wide enough to cover ALL its hop channels,
%                 so every dwell of every comm is jammed regardless of which
%                 channel it hops to. This is the "jam every comm" setup.
%   'explicit'  - jam the exact centre frequencies listed in JAM_FC (leaves any
%                 band with no jammer on it un-jammed).
%   JAM_BW     - jammer bandwidth [Hz]. [] = auto (full per-band channel span in
%                'each-band' mode). Otherwise scalar (all jammers) or one per jammer.
%   JAM_SJR_DB - signal power / jammer power [dB] (scalar or one per jammer).
% Set JAM_ENABLE = false to disable jamming entirely.
JAM_ENABLE = true;
JAM_MODE   = 'each-band';
JAM_FC     = [];                    % used only when JAM_MODE = 'explicit'
JAM_BW     = [];                    % [] = auto (per-band channel span)
JAM_SJR_DB = 40;

% --- Fixed output length ------------------------------------------
% With FIX_LENGTH, the composite is zero-padded (extra trailing dead time) to a
% fixed total length every run, so every run yields a SAME-length txVector even
% without fixing rng - the random dead time and symbol-clock jitter are absorbed
% by the trailing pad. FIXED_DURATION must exceed the longest run's content; the
% script asserts and reports the required length if it is set too short.
FIX_LENGTH     = true;
FIXED_DURATION = 150e-6;                            % target total length [s]

% --- Save options --------------------------------------------------
%   'none' | 'mat' (txVector + metadata) | 'bin' (int16 LE + sidecar) | 'both'
SAVE_FMT = 'mat';
SAVE_DIR = fullfile(pwd, 'waveforms');
SAVE_TAG = '';

% --- RF Blockset receiver-source export ----------------------------
% Per-band COMPLEX baseband envelope referenced to each band's fc0 (so the
% real passband of band k is real(bb .* exp(j2*pi*fc0*t))). Decimated to
% ~RXSRC_OSR x that band's hop span, small enough to drive an RF Blockset
% Circuit-Envelope Inport at carrier fc0 in the Simulink receiver model.
SAVE_RXSRC = true;
RXSRC_OSR  = 2.2;

% --- Plot options --------------------------------------------------
SHOW_PLOTS = true;

% rng(0);   % uncomment for a repeatable hop sequence, dead time and anomalies

%% ==================================================================
%  2. Band-unit configuration  (everything here is meant to be edited)
%  ==================================================================
%  Every field is a knob. Add/remove entries to add/remove band units; the
%  rest of the script adapts (fs, plots, jammer references all follow).
%
%  Shared fields per unit:
%    name, mod        - label and modulation id (dispatch key, lower-case)
%    band             - 'L'|'S'|'C'|'X' (informational; edges checked below)
%    fc0              - hop-set centre [Hz]
%    Nchan            - number of hop channels (>=2 so it actually hops)
%    hopSpacing       - channel spacing [Hz]
%    Rsym             - SYMBOL rate [sym/s]   (bit rate = Rsym * bits/symbol)
%    hopMode          - 'perm' (each channel once) | 'iid' (repeats allowed)
%    msgs             - fixed message pool, used only when MSG_MODE = 'fixed'
%                       (payloads are random by default; see MSG_MODE)
%    charsPerMsg      - payload length in characters (default CHARS_PER_MSG = 8
%                       -> 64-bit payload); set per band for a longer payload
%    dwellMult        - multiply this band's dwell count (default 1; e.g. 2 to
%                       double its number of dwells / transmission time)
%    symTol, symTolMode - symbol-clock jitter (fraction, and redraw schedule)
%    startDelay       - fixed delay before this band starts [s] (default 0; adds
%                       to the random per-band dead time, to stagger comm starts)
%  Modulation-specific fields are documented at each unit and consumed by the
%  matching modulator in section 8.

bands = struct([]);
k = 0;

% ---- Unit 1: BFSK, L band ----------------------------------------
% Switched-oscillator binary FSK: each symbol is one of two tones fc +/- fdev,
% phase NOT carried across symbols (this is what distinguishes it from the
% continuous-phase CPFSK unit). Sunde's spacing when fdev = Rsym/2.
%   fdev            - peak tone deviation [Hz]
%   fdevTol/Mode    - fractional tone-deviation error (mis-set VCO gain)
k = k+1;
bands(k).name       = 'BFSK';
bands(k).mod        = 'bfsk';
bands(k).band       = 'L';
bands(k).fc0        = 1.50e9;
bands(k).Nchan      = 4;
bands(k).hopSpacing = 60e6;
bands(k).Rsym       = 12e6;                 % 12 Mbit/s
bands(k).hopMode    = 'perm';
bands(k).msgs       = {'RADOME24','LBANDTEL','BEACON07'};
bands(k).fdev       = 6e6;                  % Rsym/2 -> Sunde's FSK
bands(k).fdevTol    = 0;      bands(k).fdevTolMode = 'none';  % VCO deviation error removed (was 0.05 'hop')
bands(k).symTol     = 0.02;   bands(k).symTolMode  = 'burst';
bands(k).startDelay = 40e-6;                % begin 40 us into the transmission

% ---- Unit 2: CPFSK, S band ---------------------------------------
% Continuous-phase FSK, phase integrated and never reset within a dwell.
% Same model as cpfsk_tx.m: h sets the per-bit phase (+/-180 deg at h=1).
%   h               - modulation index (deviation = h*Rsym/2)
%   phaseTol/Mode   - fractional error on phase accumulated per symbol
%   fdevTol/Mode    - fractional error on the peak deviation (compounds with phaseTol)
k = k+1;
bands(k).name       = 'CPFSK';
bands(k).mod        = 'cpfsk';
bands(k).band       = 'S';
bands(k).fc0        = 2.20e9;
bands(k).Nchan      = 6;
bands(k).hopSpacing = 40e6;
bands(k).Rsym       = 8e6;                  % 8 Mbit/s
bands(k).hopMode    = 'perm';
bands(k).msgs       = {'EOIRData','GPSCOORD','SATCOM12'};
bands(k).h          = 1;
bands(k).phaseTol   = 0.05;   bands(k).phaseTolMode = 'bit';
bands(k).fdevTol    = 0.05;   bands(k).fdevTolMode  = 'hop';
bands(k).symTol     = 0.01;   bands(k).symTolMode   = 'burst';

% ---- Unit 3: DQPSK, S band ---------------------------------------
% pi/4-DQPSK: two bits per symbol select a differential phase step from
% {+/-pi/4, +/-3pi/4}; the constellation rotates by pi/4 every symbol.
%   beta            - raised-cosine pulse roll-off (0..1)
%   span            - pulse-shaping filter span [symbols]
%   dphiErr/Mode    - RMS differential-phase error [rad] (modulator phase error)
%   iqGainDB/Mode   - IQ gain imbalance [dB]
%   iqPhaseDeg/Mode - IQ quadrature (phase) imbalance [deg]
%   phNoiseRad/Mode - RMS carrier phase noise [rad]
k = k+1;
bands(k).name       = 'DQPSK';
bands(k).mod        = 'dqpsk';
bands(k).band       = 'S';
bands(k).fc0        = 3.00e9;
bands(k).Nchan      = 4;
bands(k).hopSpacing = 50e6;
bands(k).Rsym       = 6e6;                  % 12 Mbit/s (2 bit/sym)
bands(k).hopMode    = 'perm';
bands(k).msgs       = {'DQPSKMSG','WIDEBAND','LINK16TX'};
bands(k).beta       = 0.35;   bands(k).span = 6;
bands(k).dphiErr    = 0.05;   bands(k).dphiErrMode  = 'bit';
bands(k).iqGainDB   = 0.5;    bands(k).iqGainMode   = 'burst';
bands(k).iqPhaseDeg = 3;      bands(k).iqPhaseMode  = 'burst';
bands(k).phNoiseRad = 0.02;   bands(k).phNoiseMode  = 'bit';
bands(k).symTol     = 0.01;   bands(k).symTolMode   = 'burst';
bands(k).startDelay = 20e-6;                % begin 20 us into the transmission

% ---- Unit 4: DPSK, C band ----------------------------------------
% Differential BPSK: bit '1' flips the carrier phase by pi, bit '0' leaves it.
%   beta, span      - pulse shaping
%   dphiErr/Mode    - RMS differential-phase error [rad]
%   iqGainDB/Mode, iqPhaseDeg/Mode - IQ imbalance
k = k+1;
bands(k).name       = 'DPSK';
bands(k).mod        = 'dpsk';
bands(k).band       = 'C';
bands(k).fc0        = 4.50e9;
bands(k).Nchan      = 4;
bands(k).hopSpacing = 60e6;
bands(k).Rsym       = 5e6;                  % 5 Mbit/s
bands(k).hopMode    = 'perm';
bands(k).msgs       = {'CBANDDAT','TELEMTRY','DPSK0001'};
bands(k).beta       = 0.5;    bands(k).span = 6;
bands(k).dphiErr    = 0.05;   bands(k).dphiErrMode  = 'hop';
bands(k).iqGainDB   = 0.4;    bands(k).iqGainMode   = 'burst';
bands(k).iqPhaseDeg = 2;      bands(k).iqPhaseMode  = 'burst';
bands(k).symTol     = 0.01;   bands(k).symTolMode   = 'burst';

% ---- Unit 5: GMSK, C band ----------------------------------------
% Gaussian-filtered MSK (h = 1/2): NRZ data is pre-filtered by a Gaussian of
% bandwidth-time product BT, then phase-integrated. Constant envelope.
%   BT              - Gaussian bandwidth-time product
%   BTtol/Mode      - fractional BT error (filter mis-tune)
%   fdevTol/Mode    - fractional deviation (per-symbol phase) error
%   gaussSpan       - Gaussian pulse span [symbols]
k = k+1;
bands(k).name       = 'GMSK';
bands(k).mod        = 'gmsk';
bands(k).band       = 'C';
bands(k).fc0        = 6.50e9;
bands(k).Nchan      = 6;
bands(k).hopSpacing = 50e6;
bands(k).Rsym       = 8e6;                  % 8 Mbit/s
bands(k).hopMode    = 'perm';
bands(k).msgs       = {'GMSKGSM1','BURST_07','CBANDHI2'};
bands(k).BT         = 0.3;    bands(k).gaussSpan = 4;
bands(k).BTtol      = 0.10;   bands(k).BTtolMode  = 'hop';
bands(k).fdevTol    = 0.05;   bands(k).fdevTolMode = 'hop';
bands(k).symTol     = 0.01;   bands(k).symTolMode  = 'burst';

% ---- Unit 6: 16-QAM, X band --------------------------------------
% Gray-coded 16-QAM (levels +/-1, +/-3 on each rail, normalised to unit power).
%   beta, span      - pulse shaping
%   iqGainDB/Mode, iqPhaseDeg/Mode - IQ imbalance (skews the constellation)
%   evmPct/Mode     - additive error-vector magnitude [% of RMS]
%   phNoiseRad/Mode - RMS carrier phase noise [rad] (rotates outer points most)
%   dopplerVel      - MAX radial platform velocity [m/s]. The Doppler shift is a
%                     TOLERANCE: a velocity is drawn uniformly from
%                     [-dopplerVel, +dopplerVel] and shifts the carrier by
%                     fd = (v/c) * carrier, i.e. up to +/- (dopplerVel/c)*carrier
%                     (>0 = closing/blue shift). 0 = none.
%   dopplerMode     - redraw schedule: 'none' | 'burst' (one draw for the whole
%                     transmission) | 'hop' (redrawn per dwell, default).
%                     (Any band may carry these fields; only 16-QAM uses them here.)
k = k+1;
bands(k).name       = '16QAM';
bands(k).mod        = 'qam16';
bands(k).band       = 'X';
bands(k).fc0        = 10.00e9;
bands(k).Nchan      = 8;                    % (was 16)
bands(k).hopSpacing = 80e6;
bands(k).Rsym       = 25e6;                 % 100 Mbit/s (4 bit/sym)
bands(k).hopMode    = 'perm';
bands(k).msgs       = {'XBANDHDR','HISPEED1','16QAMTX9'};
bands(k).charsPerMsg = 16;                  % double payload -> 128-bit (was 64)
bands(k).beta       = 0.25;   bands(k).span = 8;
bands(k).iqGainDB   = 0.6;    bands(k).iqGainMode   = 'burst';
bands(k).iqPhaseDeg = 3;      bands(k).iqPhaseMode  = 'burst';
bands(k).evmPct     = 3;      bands(k).evmMode      = 'bit';
bands(k).phNoiseRad = 0.015;  bands(k).phNoiseMode  = 'bit';
bands(k).symTol     = 0.01;   bands(k).symTolMode   = 'burst';
bands(k).dopplerVel = 3000;   bands(k).dopplerMode = 'hop';  % +/-90.1 kHz Doppler tol @ 10 GHz
bands(k).dwellMult  = 5;                    % 40 dwells: holds ~118 us on-air at 100 Mbit/s

Nband = numel(bands);

% --- Bits per symbol for each modulation (dispatch table) ----------
bitsPerSymOf = containers.Map( ...
    {'bfsk','cpfsk','dqpsk','dpsk','gmsk','qam16'}, ...
    {  1,     1,      2,      1,     1,     4    });

% --- RF band edges (informational sanity check) --------------------
bandEdges = containers.Map( ...
    {'L','S','C','X'}, {[1 2]*1e9,[2 4]*1e9,[4 8]*1e9,[8 12]*1e9});

%% ==================================================================
%  3. Derive hop sets, occupied bandwidth, and the shared sample clock
%  ==================================================================
fMaxOccupied = 0;
for k = 1:Nband
    b = bands(k);
    Rb = b.Rsym * bitsPerSymOf(b.mod);

    % Occupied bandwidth estimate per modulation (used for the guard-band
    % assert and to size fs). FSK-family ~ 2*(dev + Rsym); linear ~ (1+beta)*Rsym.
    switch b.mod
        case 'bfsk'
            occBW = 2*(b.fdev + b.Rsym);
        case 'cpfsk'
            occBW = b.Rsym*(b.h + 1);
        case 'gmsk'
            occBW = 1.5*b.Rsym;                 % GMSK is tighter than MSK
        otherwise                               % dqpsk, dpsk, qam16
            occBW = (1 + b.beta)*b.Rsym;
    end
    bands(k).Rb    = Rb;
    bands(k).occBW = occBW;

    % Hop set centred on fc0
    hs = b.fc0 + ((1:b.Nchan) - (b.Nchan+1)/2)*b.hopSpacing;
    bands(k).hopSet = hs;

    % Channel spacing must clear the occupied bandwidth (no self-overlap)
    assert(occBW < b.hopSpacing, ...
        ['%s: occupied BW %.1f MHz exceeds channel spacing %.0f MHz - ' ...
         'adjacent channels overlap. Lower Rsym or widen hopSpacing.'], ...
         b.name, occBW/1e6, b.hopSpacing/1e6);

    % Stay inside the nominal RF band edges (warn only)
    if isKey(bandEdges, b.band)
        e = bandEdges(b.band);
        lo = min(hs) - occBW/2;  hi = max(hs) + occBW/2;
        if lo < e(1) || hi > e(2)
            warning(['%s occupancy %.3f..%.3f GHz spills outside the %s-band ' ...
                     'edges %.0f..%.0f GHz.'], b.name, lo/1e9, hi/1e9, b.band, ...
                     e(1)/1e9, e(2)/1e9);
        end
    end

    fMaxOccupied = max(fMaxOccupied, max(hs) + occBW/2);

    % Number of hopping frames (dwells) for this comm.
    switch lower(DWELL_MODE)
        case 'channels'
            bands(k).nDwell = b.Nchan;         % one frame per channel
        case 'duration'
            % Enough frames to fill the target on-air time. frameBitsNom is the
            % per-modulation nominal frame size (matches the maps in section 1;
            % HDR width may grow below, a 1-2 bit change that is negligible here).
            switch bands(k).mod
                case 'bfsk'
                    frameBitsNom = numel(PREAMBLE16)+numel(SYNC7)+HDR_BITS+BITS_PER_MSG+8;
                case 'gmsk'
                    frameBitsNom = 2*numel(TAIL)+numel(MIDAMBLE)+HDR_BITS+BITS_PER_MSG+16;
                case 'dqpsk'
                    frameBitsNom = numel(UW12)+numel(COLORCODE)+HDR_BITS+BITS_PER_MSG+16;
                case 'qam16'                   % pilots + Hamming(7,4) FEC
                    payBits      = 8*getf(b,'charsPerMsg',CHARS_PER_MSG);
                    codedLen     = ceil((HDR_BITS + payBits + 16)/4)*7;
                    frameBitsNom = numel(PREAMBLE) + numel(PILOT) + numel(SFD) + codedLen;
                otherwise                      % cpfsk, dpsk: standard frame
                    frameBitsNom = numel(PREAMBLE) + numel(SFD) + HDR_BITS + BITS_PER_MSG + 16;
            end
            Ttar = ACTIVE_TIME;
            if strcmpi(b.mod, LONG_MOD); Ttar = Ttar*LONG_FACTOR; end
            bands(k).nDwell = max(1, round(Ttar * Rb / frameBitsNom));
        otherwise
            error('Unknown DWELL_MODE "%s".', DWELL_MODE);
    end
    % Per-band dwell multiplier (e.g. 2 to double a comm's transmission time)
    bands(k).nDwell = max(1, round(bands(k).nDwell * getf(b,'dwellMult',1)));
end

% Header width must hold the largest per-comm sequence number
HDR_BITS = max(HDR_BITS, ceil(log2(max([bands.nDwell]) + 1)));

% Common sample clock: OSR times the highest occupied frequency, rounded up to
% a whole GHz. Guaranteed > 2*fMaxOccupied for OSR >= 2.
fs = ceil(OSR*fMaxOccupied/1e9)*1e9;
Ts = 1/fs;
assert(fs > 2*fMaxOccupied, 'Derived fs (%.1f GHz) violates Nyquist.', fs/1e9);

% Integer samples/symbol per band at the shared clock
for k = 1:Nband
    bands(k).sps = round(fs / bands(k).Rsym);
    assert(bands(k).sps >= 8, ...
        '%s: only %d samples/symbol at fs=%.1f GHz - raise fs or lower Rsym.', ...
        bands(k).name, bands(k).sps, fs/1e9);
end

fprintf('Shared clock : fs = %.2f GHz (OSR %.1f on fMax %.3f GHz)\n', ...
        fs/1e9, OSR, fMaxOccupied/1e9);
fprintf('Band units   : %d  (%s)\n', Nband, strjoin({bands.name}, ', '));

%% ==================================================================
%  4. Build each band unit into its own full-length passband vector
%  ==================================================================
%  Per unit: leading dead time, then one hopping dwell per message (each a
%  complete frame on a randomly chosen channel), then trailing dead time.
%  Modulation + anomalies happen inside modulateFrame(); this loop handles the
%  shared machinery (framing, symbol-clock jitter, on/off ramp, up-conversion,
%  hop scheduling) identically for every modulation.

% Framing constants bundled for buildFrameBits (HDR_BITS is now final)
FR = struct('PREAMBLE',PREAMBLE, 'PREAMBLE16',PREAMBLE16, 'SFD',SFD, ...
            'SYNC7',SYNC7, 'PILOT',PILOT, 'TAIL',TAIL, 'MIDAMBLE',MIDAMBLE, ...
            'UW12',UW12, 'COLORCODE',COLORCODE, ...
            'HDR_BITS',HDR_BITS, 'CHARS_PER_MSG',CHARS_PER_MSG);

for k = 1:Nband
    b       = bands(k);
    bps     = bitsPerSymOf(b.mod);
    Nmsg    = b.nDwell;                              % frames to fill target time
    sps     = b.sps;
    nCh     = getf(b,'charsPerMsg', CHARS_PER_MSG);  % payload length [chars]
    FRb     = FR;  FRb.CHARS_PER_MSG = nCh;          % per-band framing constants

    % Hop sequence for this unit (one channel per dwell)
    switch b.hopMode
        case 'perm'
            % Each Nchan-dwell block is a fresh random permutation, so every
            % channel is used once per block (no repeats within a block) and it
            % scales to any nDwell, including nDwell > Nchan.
            hopSeq = [];
            while numel(hopSeq) < Nmsg
                hopSeq = [hopSeq, randperm(b.Nchan)]; %#ok<AGROW>
            end
            hopSeq = hopSeq(1:Nmsg);
        case 'iid'
            hopSeq = randi(b.Nchan, 1, Nmsg);
        otherwise
            error('%s: unknown hopMode "%s".', b.name, b.hopMode);
    end

    % Payload for each dwell: fresh random string, or the fixed pool (cycled)
    msgsSent = cell(1, Nmsg);
    for m = 1:Nmsg
        switch lower(MSG_MODE)
            case 'random'
                msgsSent{m} = MSG_CHARSET(randi(numel(MSG_CHARSET), 1, nCh));
            case 'fixed'
                msgsSent{m} = b.msgs{mod(m-1, numel(b.msgs)) + 1};
            otherwise
                error('Unknown MSG_MODE "%s".', MSG_MODE);
        end
    end

    % Single 'burst' draws for this unit (one value for the whole transmission)
    burst = drawBurstValues(b);

    nPre   = round(sps*(preRange(1)  + diff(preRange) *rand()));
    nPost  = round(sps*(postRange(1) + diff(postRange)*rand()));
    nDelay = round(getf(b,'startDelay',0)*fs);      % fixed per-band start offset

    bandVec  = zeros(1, nDelay + nPre);
    bandBB   = complex(zeros(1, nDelay + nPre));     % per-band CE baseband (ref fc0)
    hopStart = zeros(1, Nmsg);
    hopStop  = zeros(1, Nmsg);
    carriers = zeros(1, Nmsg);
    dopHz    = zeros(1, Nmsg);
    diag     = repmat(struct('sym',[],'theta',[]), 1, Nmsg);

    for m = 1:Nmsg
        % --- source + frame assembly (per-modulation frame map) ----
        bits = buildFrameBits(msgsSent{m}, m, b.mod, FRb);
        if mod(numel(bits), bps) ~= 0
            bits = [bits, zeros(1, bps - mod(numel(bits), bps))]; %#ok<AGROW>
        end
        Nsym = numel(bits)/bps;

        % --- modulate (baseband, uniform sps, anomalies baked in) --
        [sBB0, dg] = modulateFrame(b, bits, sps, fs, burst);
        diag(m)    = dg;

        % --- symbol-clock jitter: time-warp each symbol -------------
        symTolK = drawSeq(b.symTolMode, b.symTol, Nsym, burst.sym);
        sBB0    = applySymbolJitter(sBB0, sps, symTolK);

        % --- raised-cosine on/off ramp (splatter control) ----------
        sBB0 = applyEdgeRamp(sBB0, round(rampSyms*sps));

        % --- transmit reconstruction filter (contains BFSK splatter) --
        if TX_FILTER
            txBW = getf(b,'txFiltBW', TX_FILT_FACTOR*b.occBW);
            sBB0 = txBandlimit(sBB0, fs, txBW);
        end

        % --- up-convert onto this dwell's hop carrier (+ Doppler) --
        n0  = numel(bandVec);
        tD  = (n0 + (0:numel(sBB0)-1))*Ts;          % absolute time (band starts at 0)
        fcM = b.hopSet(hopSeq(m));
        % Doppler tolerance: velocity drawn in +/-dopplerVel on its redraw
        % schedule, shifting the carrier by fd = (v/c)*fcM (up to +/-90 kHz here).
        switch lower(getf(b,'dopplerMode','hop'))
            case 'none';  dv = 0;
            case 'burst'; dv = burst.dopVel;                    % one draw / transmission
            case 'hop';   dv = getf(b,'dopplerVel',0)*(2*rand()-1);   % per dwell
            otherwise;    error('%s: unknown dopplerMode.', b.name);
        end
        fd  = dv/c0 * fcM;                          % Doppler shift for this dwell
        fcE = fcM + fd;                             % effective (shifted) carrier
        sRF = real(sBB0).*cos(2*pi*fcE*tD) - imag(sBB0).*sin(2*pi*fcE*tD);
        zbb = sBB0 .* exp(1j*2*pi*(fcE - b.fc0)*tD);   % complex env. ref. to fc0

        hopStart(m) = n0 + 1;
        hopStop(m)  = n0 + numel(sRF);
        carriers(m) = fcM;
        dopHz(m)    = fd;

        bandVec = [bandVec, sRF]; %#ok<AGROW>
        bandBB  = [bandBB, zbb];  %#ok<AGROW>
        if m < Nmsg
            bandVec = [bandVec, zeros(1, guardSyms*sps)]; %#ok<AGROW>
            bandBB  = [bandBB, zeros(1, guardSyms*sps)];  %#ok<AGROW>
        end
    end
    bandVec = [bandVec, zeros(1, nPost)]; %#ok<AGROW>
    bandBB  = [bandBB, zeros(1, nPost)];  %#ok<AGROW>

    % --- per-band complex baseband envelope for the RF Blockset CE source ---
    spanBW = b.Nchan*b.hopSpacing + b.occBW;          % band hop span [Hz]
    Rdec   = max(1, floor(fs / (RXSRC_OSR*spanBW)));  % decimate to export rate
    bands(k).bb    = resample(bandBB, 1, Rdec);       % complex baseband (ref fc0)
    bands(k).fs_bb = fs / Rdec;                       % export sample rate [Hz]
    bands(k).Rdec  = Rdec;

    bands(k).vec      = bandVec;
    bands(k).msgsSent = msgsSent;                   % ground-truth payloads sent
    bands(k).hopSeq   = hopSeq;
    bands(k).hopStart = hopStart;
    bands(k).hopStop  = hopStop;
    bands(k).carriers = carriers;
    bands(k).dopHz    = dopHz;
    bands(k).nPre     = nPre;
    bands(k).nPost    = nPost;
    bands(k).diag     = diag;

    fprintf('%-6s (%s): %d dwells, ch %s, start %.1f us, %.3f..%.3f GHz, %d samples\n', ...
        b.name, b.band, Nmsg, mat2str(hopSeq), hopStart(1)*Ts*1e6, ...
        min(carriers)/1e9, max(carriers)/1e9, numel(bandVec));
end

%% ==================================================================
%  5. Sum the band units into one composite passband waveform
%  ==================================================================
Nnat = max(arrayfun(@(x) numel(x.vec), bands));     % natural (variable) length
if FIX_LENGTH
    Ntot = round(FIXED_DURATION*fs);                % same length every run
    assert(Ntot >= Nnat, ['FIXED_DURATION (%.1f us) is shorter than this run''s ' ...
        'content (%.1f us) - raise FIXED_DURATION.'], FIXED_DURATION*1e6, Nnat/fs*1e6);
else
    Ntot = Nnat;
end
txVector = zeros(1, Ntot);
activeIdx = false(1, Ntot);
for k = 1:Nband
    v = bands(k).vec;
    txVector(1:numel(v)) = txVector(1:numel(v)) + v;
    for m = 1:numel(bands(k).hopStart)
        activeIdx(bands(k).hopStart(m):bands(k).hopStop(m)) = true;
    end
end
t = (0:Ntot-1)*Ts;

txClean   = txVector;                                % impairment-free reference
Psig      = mean(txVector(activeIdx).^2);            % mean composite burst power
sigPowdBW = 10*log10(Psig);

%% ==================================================================
%  6. Shared channel impairments: spot jammer(s) + thermal noise
%  ==================================================================
jamVector = zeros(1, Ntot);
jamFc = []; jamBW = []; jamSJR = [];
if JAM_ENABLE
    % --- resolve jammer centre frequencies + bandwidths from the mode ---
    switch lower(JAM_MODE)
        case 'each-band'                            % one barrage per comm/band
            jamFc = [bands.fc0];
            % default BW = full channel span + occupied skirts, so it blankets
            % every hop channel of that band
            autoBW = arrayfun(@(x) x.Nchan*x.hopSpacing + x.occBW, bands);
            if isempty(JAM_BW); jamBW = autoBW; else; jamBW = JAM_BW; end
        case 'explicit'                             % exact frequencies in JAM_FC
            assert(~isempty(JAM_FC), 'JAM_MODE=''explicit'' needs JAM_FC set.');
            assert(~isempty(JAM_BW), 'JAM_MODE=''explicit'' needs JAM_BW set.');
            jamFc = JAM_FC;   jamBW = JAM_BW;
        otherwise
            error('Unknown JAM_MODE "%s".', JAM_MODE);
    end
    jamFc  = jamFc(:).';
    nJam   = numel(jamFc);
    jamBW  = jamBW(:).';    if isscalar(jamBW);  jamBW  = jamBW *ones(1,nJam); end
    jamSJR = JAM_SJR_DB(:).'; if isscalar(jamSJR); jamSJR = jamSJR*ones(1,nJam); end
    assert(numel(jamBW)==nJam && numel(jamSJR)==nJam, ...
        'JAM_BW and JAM_SJR_DB must be scalar or one value per jammer.');

    fb = (0:Ntot-1)*(fs/Ntot);
    fb(fb >= fs/2) = fb(fb >= fs/2) - fs;
    for j = 1:nJam
        nb = randn(1,Ntot) + 1j*randn(1,Ntot);
        NB = fft(nb);
        NB(abs(fb) > jamBW(j)/2) = 0;               % band-limit to +/- BW/2
        nb = ifft(NB);
        jj = real(nb .* exp(1j*2*pi*jamFc(j)*t));   % real band-pass at jamFc(j)
        Pjj = mean(jj.^2);
        if Pjj > 0
            jj = jj * sqrt((Psig/10^(jamSJR(j)/10))/Pjj);
        end
        jamVector = jamVector + jj;
    end
    txVector = txVector + jamVector;
end

if THERMAL_ENABLE
    txVector = awgn(txVector, THERMAL_SNR_DB, sigPowdBW);
end

Pjam   = mean(jamVector.^2);
Pnoise = mean((txVector - txClean - jamVector).^2);

% --- Normalise the transmit waveform to full scale (peak |s| = 1) ---
% Applied AFTER the power ratios above are measured, so the reported SNR / SJR
% are unaffected (a uniform scale cancels in every ratio). txNormScale records
% the factor so absolute amplitude is recoverable: volts = txVector * txNormScale.
txNormScale = max(abs(txVector));
if txNormScale > 0
    txVector = txVector / txNormScale;
end

%% ==================================================================
%  7. Summary + save
%  ==================================================================
fprintf('\n--- Summary ---------------------------------------------------\n');
fprintf('Composite : %d samples, %.3f us at fs = %.2f GHz\n', ...
        Ntot, Ntot*Ts*1e6, fs/1e9);
if FIX_LENGTH
    fprintf('            fixed length (content %.3f us, trailing pad %.3f us)\n', ...
        Nnat*Ts*1e6, (Ntot-Nnat)*Ts*1e6);
end
fprintf('Output    : normalised to peak |s| = %.3f (pre-norm peak %.3g)\n', ...
        max(abs(txVector)), txNormScale);
for k = 1:Nband
    b = bands(k);
    dopStr = '';
    if getf(b,'dopplerVel',0) ~= 0 && ~strcmpi(getf(b,'dopplerMode','hop'),'none')
        dopStr = sprintf(', Doppler +/-%.1f kHz (mode ''%s'', up to +/-%.0f m/s; this run %+.1f..%+.1f kHz)', ...
            b.dopplerVel/c0*b.fc0/1e3, getf(b,'dopplerMode','hop'), b.dopplerVel, ...
            min(b.dopHz)/1e3, max(b.dopHz)/1e3);
    end
    fprintf('%-6s %s : %5.1f Mbit/s, %d ch @ %.3f GHz spc %.0f MHz, occBW %.0f MHz%s\n', ...
        b.name, b.band, b.Rb/1e6, b.Nchan, b.fc0/1e9, b.hopSpacing/1e6, b.occBW/1e6, dopStr);
end
if JAM_ENABLE && ~isempty(jamFc)
    fprintf('Jammer   : %d spot jammer(s), combined SJR %+.1f dB\n', ...
        numel(jamFc), 10*log10(Psig/Pjam));
else
    fprintf('Jammer   : disabled\n');
end
if THERMAL_ENABLE
    fprintf('Thermal  : AWGN SNR %+.1f dB (actual %+.1f dB)\n', ...
        THERMAL_SNR_DB, 10*log10(Psig/Pnoise));
else
    fprintf('Thermal  : disabled\n');
end

if ~strcmpi(SAVE_FMT, 'none')
    if ~exist(SAVE_DIR,'dir'); mkdir(SAVE_DIR); end
    stamp = char(datetime('now','Format','yyyyMMdd_HHmmss'));
    if isempty(SAVE_TAG); base = sprintf('mbtx_%s', stamp);
    else;                 base = sprintf('mbtx_%s_%s', SAVE_TAG, stamp); end

    % Drop bulk and the payloads (payloads live in the companion _msgs.mat)
    bandMeta = rmfield(bands, {'vec','diag','msgs','msgsSent','bb'});
    txMeta = struct('created',stamp,'fs',fs,'Ts',Ts,'nSamples',Ntot, ...
        'txNormScale',txNormScale, ...              % volts = txVector * txNormScale
        'sigPow',Psig,'jamFc',jamFc,'jamBW',jamBW,'jamSJRdB',jamSJR, ...
        'thermalEnable',THERMAL_ENABLE,'thermalSNRdB',THERMAL_SNR_DB, ...
        'crcPoly','0x1021','crcInit','0xFFFF','bands',bandMeta);

    if any(strcmpi(SAVE_FMT, {'mat','both'}))
        f = fullfile(SAVE_DIR, [base '.mat']);
        save(f, 'txVector');                        % waveform ONLY (nothing else)
        fprintf('Saved: %s (%.1f MB, txVector only)\n', f, dir(f).bytes/1e6);
        fmeta = fullfile(SAVE_DIR, [base '_meta.mat']);
        save(fmeta, 'txMeta');                      % parameters in a companion
        fprintf('Saved: %s (metadata)\n', fmeta);
    end
    if any(strcmpi(SAVE_FMT, {'bin','both'}))
        pk = max(abs(txVector)); if pk==0; pk=1; end
        txScale = 32767/pk;
        f = fullfile(SAVE_DIR, [base '.bin']);
        fid = fopen(f,'w'); assert(fid>=0, 'Cannot open %s.', f);
        fwrite(fid, int16(round(txVector*txScale)), 'int16'); fclose(fid);
        fprintf('Saved: %s (int16 LE, scale %.6g)\n', f, txScale);
    end

    % Companion messages file: the ground-truth payloads actually transmitted,
    % one entry per band (msgs{d} is the payload of that band's dwell d, sent on
    % channel hopSeq(d) / carrier carriers(d) with sequence number d).
    cpm = arrayfun(@(x) getf(x,'charsPerMsg',CHARS_PER_MSG), bands);   % per band
    txMsgs = struct('created', stamp, 'txFile', [base '.mat'], ...
        'msgMode', MSG_MODE, 'charsPerMsgDefault', CHARS_PER_MSG, ...
        'band', struct('name', {bands.name}, 'mod', {bands.mod}, ...
                       'bandLabel', {bands.band}, 'nDwell', {bands.nDwell}, ...
                       'charsPerMsg', num2cell(cpm), ...
                       'hopSeq', {bands.hopSeq}, 'carriers', {bands.carriers}, ...
                       'msgs', {bands.msgsSent}));
    fmsg = fullfile(SAVE_DIR, [base '_msgs.mat']);
    save(fmsg, 'txMsgs');
    fprintf('Saved: %s (%s payloads)\n', fmsg, MSG_MODE);

    % --- RF Blockset receiver source: per-band complex baseband envelopes ---
    if SAVE_RXSRC
        % Add the SAME channel impairments the composite gets (jammers + thermal),
        % into each band's baseband, referenced to the transmitter's own power
        % calibration (Psig / SJR / SNR). Per-modulation tolerances (deviation,
        % phase, IQ, EVM, phase-noise, symbol jitter, Doppler) are already baked
        % into bb via modulateFrame(). bb_clean keeps the impairment-free signal.
        for k = 1:Nband
            b = bands(k); fs_bb = b.fs_bb; Nk = numel(b.bb);
            bbk = b.bb(:).';  add = complex(zeros(1, Nk));
            fbb = (0:Nk-1)*(fs_bb/Nk);  fbb(fbb >= fs_bb/2) = fbb(fbb >= fs_bb/2) - fs_bb;
            % each-band barrage jammer at fc0 (band-limited complex Gaussian).
            % Complex-envelope power = 2*Pj so the real passband jammer power = Pj.
            if JAM_ENABLE && strcmpi(JAM_MODE,'each-band')
                Pj  = Psig / 10^(JAM_SJR_DB(1)/10);
                jz  = randn(1,Nk) + 1j*randn(1,Nk);
                JZ  = fft(jz);  jbw = b.Nchan*b.hopSpacing + b.occBW;
                JZ(abs(fbb) > jbw/2) = 0;  jz = ifft(JZ);
                jz  = jz * sqrt(2*Pj / mean(abs(jz).^2));
                add = add + jz;
            end
            % thermal AWGN at the composite PSD (Psig/SNR spread over fs), so the
            % in-band (fs_bb) complex-envelope power = 2*(Psig/10^(SNR/10))*fs_bb/fs.
            if THERMAL_ENABLE
                Pn  = 2*(Psig/10^(THERMAL_SNR_DB/10))*(fs_bb/fs);
                tz  = randn(1,Nk) + 1j*randn(1,Nk);
                tz  = tz * sqrt(Pn / mean(abs(tz).^2));
                add = add + tz;
            end
            bands(k).bb_clean = bbk;          % signal only (tolerances included)
            bands(k).bb       = bbk + add;    % + jammer + thermal (what rx sees)
        end
        rxsrc = struct('created', stamp, 'fs_full', fs, 'sigPow', Psig, ...
            'jamEnable', JAM_ENABLE, 'jamMode', JAM_MODE, 'jamSJRdB', JAM_SJR_DB, ...
            'thermalEnable', THERMAL_ENABLE, 'thermalSNRdB', THERMAL_SNR_DB, ...
            'band', struct('name', {bands.name}, 'mod', {bands.mod}, ...
                'fc0', {bands.fc0}, 'fs_bb', {bands.fs_bb}, ...
                'hopSpacing', {bands.hopSpacing}, 'Nchan', {bands.Nchan}, ...
                'occBW', {bands.occBW}, 'bb', {bands.bb}, 'bb_clean', {bands.bb_clean}));
        frx = fullfile(SAVE_DIR, [base '_rxsrc.mat']);
        save(frx, 'rxsrc', '-v7.3');
        fprintf('Saved: %s (per-band CE baseband, %d bands)\n', frx, Nband);
    end
end

%% ==================================================================
%  8. Plots
%  ==================================================================
if SHOW_PLOTS
    bandCols = lines(Nband);

    % --- Figure: composite spectrum --------------------------------
    Nf  = 2^nextpow2(Ntot);
    X   = fftshift(abs(fft(txVector, Nf)));
    fX  = (-Nf/2:Nf/2-1)*(fs/Nf);
    XdB = 20*log10(X/max(X) + 1e-12);

    figure('Name','Composite spectrum','Color','w');
    plot(fX/1e9, XdB, 'Color',[0 0.30 0.65], 'LineWidth',0.7); hold on;
    % Each band is identified by TEXT placed at its frequency in a strip ABOVE
    % the 0 dB signal peaks. Closely-spaced bands (the L/S cluster) alternate
    % between two rows by band index so labels don't collide. (No jammer labels.)
    yLo = -95; yHi = 40;
    rowName = [34 24];   % staggered band-name rows (parity by band index)
    for k = 1:Nband
        r = mod(k-1,2) + 1;
        text(bands(k).fc0/1e9, rowName(r), sprintf('%s (%s)', bands(k).name, bands(k).band), ...
             'Color', bandCols(k,:), 'FontSize', 14, 'FontWeight','bold', ...
             'HorizontalAlignment','center', 'VerticalAlignment','middle', 'Clipping','on');
    end
    grid on; xlim([0 fMaxOccupied*1.05/1e9]); ylim([yLo yHi]);
    xlabel('frequency (GHz)'); ylabel('magnitude (dB)');
    title('Composite multiband spectrum - six modulations, L / S / C / X');

    % --- Figure: example single-band signal vs its jammer (FFT) ----
    % One representative band overlaid with the jammer that targets it, so the
    % signal-to-jammer relationship is visible in the frequency domain. Both are
    % normalised to the signal's own peak; the zoom window isolates that band.
    if JAM_ENABLE && ~isempty(jamFc)
        jamNear = arrayfun(@(k) any(abs(jamFc - bands(k).fc0) <= ...
            (bands(k).Nchan*bands(k).hopSpacing/2 + max(jamBW)/2)), 1:Nband);
        kex = find(jamNear, 1, 'last'); if isempty(kex), kex = Nband; end
        bex = bands(kex);
        vex = zeros(1, Ntot); vex(1:numel(bex.vec)) = bex.vec;
        FVs = abs(fft(vex, Nf)); sigPeak = max(FVs) + eps;
        Xs  = 20*log10(fftshift(FVs)/sigPeak + 1e-12);
        Xj  = 20*log10(fftshift(abs(fft(jamVector, Nf)))/sigPeak + 1e-12);

        figure('Name',sprintf('Signal + jammer (%s)',bex.name),'Color','w');
        plot(fX/1e9, Xs, 'Color', bandCols(kex,:), 'LineWidth',0.8); hold on;
        plot(fX/1e9, Xj, 'Color', [0.85 0 0], 'LineWidth',0.8);
        grid on; ylim([-95 5]);
        flo = max(0, min(bex.carriers) - bex.occBW); fhi = max(bex.carriers) + bex.occBW;
        xlim([flo fhi]/1e9);
        jmk = find(abs(jamFc - bex.fc0) <= (bex.Nchan*bex.hopSpacing/2 + max(jamBW)/2), 1);
        sjrTxt = '';
        if ~isempty(jmk)
            sjrTxt = sprintf('  (SJR %+.0f dB, jammer BW %.0f MHz)', jamSJR(jmk), jamBW(jmk)/1e6);
        end
        legend({sprintf('%s signal',bex.name),'jammer'}, 'Location','northeast');
        xlabel('frequency (GHz)'); ylabel('magnitude (dB, rel. signal peak)');
        title(sprintf('Example: %s (%s) signal vs its jammer%s', bex.name, bex.band, sjrTxt));
    end

    % --- Figure: composite time domain -----------------------------
    figure('Name','Composite time domain','Color','w');
    plot(t*1e6, txVector, 'LineWidth',0.4);
    grid on; xlabel('time (\mus)'); ylabel('s(t)');
    title('Composite passband waveform (all bands summed)');

    % --- Figures: per-system spectrogram (one SEPARATE figure each) --
    % Each system's own passband (pre-sum), zoomed to its hop span, so you see
    % that modulation hopping across its own channels.
    win = 2048; hopN = 512; nfft = 4096;
    for k = 1:Nband
        v = zeros(1, Ntot); v(1:numel(bands(k).vec)) = bands(k).vec;
        [Sdb, tSeg, fBin] = local_spectrogram(v, win, hopN, nfft, Ts, fs);
        b = bands(k);
        figure('Name',sprintf('Spectrogram %s',b.name),'Color','w');
        imagesc(tSeg*1e6, fBin/1e9, Sdb); axis xy; clim([-55 0]);
        colormap(jet); colorbar;
        flo = max(0, min(b.carriers) - b.occBW); fhi = max(b.carriers) + b.occBW;
        ylim([flo fhi]/1e9);
        xlabel('time (\mus)'); ylabel('frequency (GHz)');
        title(sprintf('%s (%s) hopping - %d channels @ %.2f GHz, spacing %.0f MHz', ...
              b.name, b.band, b.Nchan, b.fc0/1e9, b.hopSpacing/1e6));
    end

    % --- Figures: per-system diagnostics, NOMINAL vs IMPAIRED (separate figs) --
    % Every system is shown against its own ideal (error-free) reference, so the
    % effect of that system's impairments is directly visible:
    %   constant-envelope (BFSK/CPFSK/GMSK): instantaneous phase over a few bits
    %       -- nominal vs impaired (deviation / phase / BT error + symbol jitter).
    %   linear (DQPSK/DPSK/16-QAM): constellation sampled from the modulated
    %       waveform -- ideal points vs impaired (EVM, I/Q imbalance, diff-phase).
    % The nominal reference is the same bits re-modulated with all tolerances
    % zeroed (local_nominalBand); rng is saved/restored so the main run is intact.
    nBitPhase = 4;                                   % short bit-window for the phase view
    for k = 1:Nband
        b   = bands(k);
        bn  = local_nominalBand(b);                  % error-free twin
        bz  = drawBurstValues(bn);                   % all-zero burst
        figure('Name',sprintf('Diagnostics %s',b.name),'Color','w');
        if ismember(b.mod, {'dqpsk','dpsk','qam16'})
            bps = bitsPerSymOf(b.mod);
            sOld = rng; rng(100+k);                  % reproducible constellation
            bits = randi([0 1], 1, 400*bps);
            bi   = drawBurstValues(b);
            sI = modulateFrame(b,  bits, b.sps, fs, bi);
            sN = modulateFrame(bn, bits, b.sps, fs, bz);
            rng(sOld);
            cI = local_symsAtCentres(sI, b.sps);
            cN = local_symsAtCentres(sN, b.sps);
            if strcmp(b.mod, 'qam16')                % absolute constellation
                zN = cN; zI = cI; ttl = 'constellation';
            else                                     % differential mods -> differential symbol
                zN = cN(2:end).*conj(cN(1:end-1));   % (absolute phase walks; the decision
                zI = cI(2:end).*conj(cI(1:end-1));   %  is on the phase DIFFERENCE)
                ttl = 'differential constellation';
            end
            plot(real(zN), imag(zN), 'o', 'Color',[0 0 0], 'MarkerSize',6, 'LineWidth',1.2); hold on;
            plot(real(zI), imag(zI), '.', 'Color', bandCols(k,:), 'MarkerSize',7);
            axis equal; grid on; xlabel('I'); ylabel('Q');
            legend('nominal (ideal)','impaired','Location','northeastoutside');
            title(sprintf('%s (%s) %s - nominal vs impaired (EVM, I/Q imbalance)', b.name, b.band, ttl));
        else
            % Deployed phase-modulation tolerances are deliberately small; exaggerate
            % them here so the per-bit effect is legible in a few-bit window.
            bx = b;
            [bx.fdevTolMode, bx.phaseTolMode, bx.BTtolMode] = deal('burst');
            eb = bz;  eb.fdev = 0.12;  eb.phase = 0.10;  eb.BT = 0.25;
            sOld = rng; rng(100+k);
            bits = randi([0 1], 1, nBitPhase);
            sI = modulateFrame(bx, bits, b.sps, fs, eb);
            jit = 0.10*(2*rand(1,nBitPhase) - 1);         % per-bit symbol-clock jitter
            sI = applySymbolJitter(sI, b.sps, jit);
            sN = modulateFrame(bn, bits, b.sps, fs, bz);
            rng(sOld);
            if strcmp(b.mod,'bfsk')                   % phase resets each bit -> keep wrapped
                thN = angle(sN)*180/pi; thI = angle(sI)*180/pi;
            else                                      % continuous phase -> unwrap
                thN = unwrap(angle(sN))*180/pi; thI = unwrap(angle(sI))*180/pi;
            end
            plot((0:numel(thN)-1)/b.sps, thN, 'Color',[0 0 0], 'LineWidth',1.4); hold on;
            plot((0:numel(thI)-1)/b.sps, thI, '--', 'Color', bandCols(k,:), 'LineWidth',1.4);
            grid on; xlabel('bits'); ylabel('phase (deg)');
            legend('nominal','impaired (exaggerated)','Location','best');
            title(sprintf('%s (%s) phase over %d bits - nominal vs impaired (deviation + jitter, exaggerated)', ...
                          b.name, b.band, nBitPhase));
        end
    end

    % --- Figure: per-comm time domain (the ONE allowed stacked figure) --------
    % One panel per comm, BEFORE summing (and before the shared jammer + thermal
    % noise), sharing the common time axis so you can read when each comm is
    % active relative to the others. Each band's passband peaks near +/-1 on its
    % own, so the panels are directly comparable.
    figure('Name','Per-comm time domain','Color','w');
    axAll = gobjects(1, Nband);
    for k = 1:Nband
        axAll(k) = subplot(Nband, 1, k);
        v = zeros(1, Ntot);
        v(1:numel(bands(k).vec)) = bands(k).vec;    % pad to the common length
        plot(t*1e6, v, 'Color', bandCols(k,:), 'LineWidth', 0.4);
        grid on; ylim([-1.15 1.15]);
        ylabel(sprintf('%s (%s)', bands(k).name, bands(k).band));
        if k == 1
            title('Per-comm passband waveforms (each modulation, before summing)');
        end
        if k < Nband; set(gca, 'XTickLabel', []); else; xlabel('time (\mus)'); end
    end
    linkaxes(axAll, 'x'); xlim([0 Ntot*Ts*1e6]);
end

%% ==================================================================
%  9. Local functions
%  ==================================================================

function [Sdb, tSeg, fBin] = local_spectrogram(x, win, hopN, nfft, Ts, fs)
%LOCAL_SPECTROGRAM  Hann-windowed STFT power spectrogram (dB, peak-normalised).
    N = numel(x);
    w = 0.5 - 0.5*cos(2*pi*(0:win-1)/(win-1));
    nseg = 1 + floor((N-win)/hopN);
    S = zeros(nfft/2+1, nseg);
    for s = 1:nseg
        seg = x((s-1)*hopN + (1:win)) .* w;
        F = fft(seg, nfft);
        S(:,s) = abs(F(1:nfft/2+1)).^2;
    end
    Sdb  = 10*log10(S/max(S(:)) + 1e-12);
    tSeg = ((0:nseg-1)*hopN + win/2)*Ts;
    fBin = (0:nfft/2)*(fs/nfft);
end

function bn = local_nominalBand(b)
%LOCAL_NOMINALBAND  Copy of a band with all impairment tolerances zeroed, giving
%   an error-free (ideal) reference for the nominal-vs-impaired diagnostics.
    bn = b;
    z = {'fdevTol','phaseTol','BTtol','dphiErr','iqGainDB','iqPhaseDeg', ...
         'evmPct','phNoiseRad','symTol','dopplerVel'};
    for i = 1:numel(z)
        if isfield(bn, z{i}), bn.(z{i}) = 0; end
    end
end

function c = local_symsAtCentres(sBB, sps)
%LOCAL_SYMSATCENTRES  Sample a pulse-shaped baseband waveform at its symbol
%   centres (raised-cosine has zero ISI there), recovering the constellation
%   points WITH the applied I/Q imbalance and phase noise.
    N   = floor(numel(sBB)/sps);
    idx = round(sps/2) + (0:N-1)*sps;
    idx = idx(idx >= 1 & idx <= numel(sBB));
    c   = sBB(idx);
end

function bits = buildFrameBits(msg, seqNo, modName, FR)
%BUILDFRAMEBITS  Assemble one framed message; the field layout is MODULATION-
%   SPECIFIC (see the per-modulation frame maps in section 1). FR bundles the
%   framing constants (sync words, pilots, tail bits, HDR width, message length).
    s = char(msg);
    n = FR.CHARS_PER_MSG;
    if numel(s) > n
        s = s(1:n);
    elseif numel(s) < n
        s = [s repmat(' ', 1, n-numel(s))];
    end
    payload = reshape(de2bi(double(s), 8, 'left-msb').', 1, []);   % 64 bits
    HDR     = de2bi(seqNo, FR.HDR_BITS, 'left-msb');

    switch modName
        case 'bfsk'     % long preamble + Barker-7 + light CRC-8
            CRC  = crc8([HDR, payload]);
            bits = [FR.PREAMBLE16, FR.SYNC7, HDR, payload, CRC];

        case 'gmsk'     % GSM-style burst: tail bits + midamble in the MIDDLE
            CRC  = crc16_ccitt([HDR, payload]);
            half = floor(numel(payload)/2);         % split payload around midamble
            pA   = payload(1:half);  pB = payload(half+1:end);
            bits = [FR.TAIL, HDR, pA, FR.MIDAMBLE, pB, CRC, FR.TAIL];

        case 'dqpsk'    % unique-word sync + trailing network/colour code
            CRC  = crc16_ccitt([HDR, payload]);
            bits = [FR.UW12, HDR, payload, FR.COLORCODE, CRC];

        case 'qam16'    % pilot + Hamming(7,4)+interleave FEC over HDR+PAYLOAD+CRC
            CRC   = crc16_ccitt([HDR, payload]);
            block = [HDR, payload, CRC];
            block = [block, zeros(1, mod(-numel(block),4))];       % pad to x4
            bits  = [FR.PREAMBLE, FR.PILOT, FR.SFD, fecEncode(block)];

        otherwise       % cpfsk, dpsk: standard frame
            CRC  = crc16_ccitt([HDR, payload]);
            bits = [FR.PREAMBLE, FR.SFD, HDR, payload, CRC];
    end
end

function c = crc8(bits)
%CRC8  CRC-8/CCITT (poly 0x07, init 0x00), MSB-first.
    crc = uint32(0);  ply = uint32(7);  msk = uint32(255);
    for k = 1:numel(bits)
        msb = bitget(crc, 8);
        crc = bitand(bitshift(crc, 1), msk);
        if xor(msb, logical(bits(k)))
            crc = bitxor(crc, ply);
        end
    end
    c = de2bi(double(crc), 8, 'left-msb');
end

function coded = fecEncode(block)
%FECENCODE  Hamming(7,4) + column interleave (matches rx/qamfec.m 'enc').
    P = [1 1 0; 1 0 1; 0 1 1; 1 1 1];
    d = reshape(block(:).', 4, []).';
    C = mod(d * [eye(4), P], 2);
    coded = reshape(C, 1, []);
end

function burst = drawBurstValues(b)
%DRAWBURSTVALUES  One draw per transmission for every 'burst'-mode anomaly.
%   A field is only used if that modulation actually reads it; unused fields
%   are harmless. Values are the FRACTIONAL / absolute error to apply.
    burst.sym     = getf(b,'symTol',0)    *(2*rand()-1);
    burst.fdev    = getf(b,'fdevTol',0)   *(2*rand()-1);
    burst.phase   = getf(b,'phaseTol',0)  *(2*rand()-1);
    burst.BT      = getf(b,'BTtol',0)     *(2*rand()-1);
    burst.dphi    = getf(b,'dphiErr',0)   *(2*rand()-1);
    burst.iqGain  = getf(b,'iqGainDB',0)  *(2*rand()-1);
    burst.iqPhase = getf(b,'iqPhaseDeg',0)*(2*rand()-1);
    burst.phNoise = getf(b,'phNoiseRad',0)*(2*rand()-1);
    burst.evm     = getf(b,'evmPct',0)    *(2*rand()-1);
    burst.dopVel  = getf(b,'dopplerVel',0)*(2*rand()-1);   % radial velocity [m/s]
end

function v = getf(s, name, dflt)
%GETF  Struct field with default (fields vary by modulation).
    if isfield(s, name) && ~isempty(s.(name)); v = s.(name); else; v = dflt; end
end

function v = drawSeq(mode, tol, N, burstVal)
%DRAWSEQ  Per-symbol anomaly sequence on a chosen redraw schedule.
%   'none'  - zeros
%   'burst' - constant burstVal (drawn once per transmission upstream)
%   'hop'   - one uniform draw for this whole dwell
%   'bit'   - independent uniform draw per symbol
    switch lower(mode)
        case 'none';  v = zeros(1,N);
        case 'burst'; v = burstVal*ones(1,N);
        case 'hop';   v = tol*(2*rand()-1)*ones(1,N);
        case 'bit';   v = tol*(2*rand(1,N)-1);
        otherwise;    error('Unknown anomaly mode "%s".', mode);
    end
end

function [sBB, dg] = modulateFrame(b, bits, sps, fs, burst)
%MODULATEFRAME  Complex baseband for one frame at uniform sps, anomalies baked
%   in (except symbol-clock jitter, applied by the caller). dg holds diagnostics
%   for the plots: dg.sym (impaired symbol points, linear mods) and dg.theta
%   (instantaneous phase, constant-envelope mods).
    dg = struct('sym',[],'theta',[]);
    switch b.mod
        case 'bfsk';  [sBB, dg] = mod_bfsk (b, bits, sps, fs, burst, dg);
        case 'cpfsk'; [sBB, dg] = mod_cpfsk(b, bits, sps, burst, dg);
        case 'gmsk';  [sBB, dg] = mod_gmsk (b, bits, sps, burst, dg);
        case 'dpsk';  [sBB, dg] = mod_dpsk (b, bits, sps, burst, dg);
        case 'dqpsk'; [sBB, dg] = mod_dqpsk(b, bits, sps, burst, dg);
        case 'qam16'; [sBB, dg] = mod_qam16(b, bits, sps, burst, dg);
        otherwise;    error('Unknown modulation "%s".', b.mod);
    end
end

% ----- constant-envelope modulators -------------------------------

function [sBB, dg] = mod_bfsk(b, bits, sps, fs, burst, dg)
%MOD_BFSK  Switched-oscillator binary FSK (phase reset per symbol).
    a    = 2*bits - 1;                               % +1 -> +fdev, -1 -> -fdev
    N    = numel(bits);
    fdevK = drawSeq(getf(b,'fdevTolMode','none'), getf(b,'fdevTol',0), N, burst.fdev);
    dev  = b.fdev*(1 + fdevK);                       % per-symbol tone deviation
    nrm  = (0:sps-1)/fs;                             % real time within a symbol
    seg  = zeros(1, N*sps);
    for kk = 1:N
        % Phase RESET each symbol -> not continuous across symbols (BFSK, not CPFSK)
        seg((kk-1)*sps + (1:sps)) = exp(1j*2*pi*a(kk)*dev(kk)*nrm);
    end
    sBB = seg;
    dg.theta = angle(seg(1:min(end, 8*sps)));
end

function [sBB, dg] = mod_cpfsk(b, bits, sps, burst, dg)
%MOD_CPFSK  Continuous-phase FSK (phase integrated across the dwell).
    a  = 2*bits - 1;
    N  = numel(bits);
    tolK  = drawSeq(getf(b,'phaseTolMode','none'), getf(b,'phaseTol',0), N, burst.phase);
    fdevK = drawSeq(getf(b,'fdevTolMode','none'),  getf(b,'fdevTol',0),  N, burst.fdev);
    % Phase accrued over symbol k = pi*h*(1+tol)*(1+fdev); spread over sps samples.
    stepK = pi*b.h*(1 + tolK).*(1 + fdevK) / sps;
    aUp   = repelem(a .* stepK, sps);
    theta = cumsum(aUp);
    sBB   = exp(1j*theta);
    dg.theta = theta;
end

function [sBB, dg] = mod_gmsk(b, bits, sps, burst, dg)
%MOD_GMSK  Gaussian MSK (h = 1/2): Gaussian-filtered NRZ, then phase-integrate.
    a  = 2*bits - 1;
    N  = numel(bits);
    BTk   = drawSeq(getf(b,'BTtolMode','none'),   getf(b,'BTtol',0),   1, burst.BT);
    fdevK = drawSeq(getf(b,'fdevTolMode','none'), getf(b,'fdevTol',0), N, burst.fdev);
    BT    = b.BT*(1 + BTk(1));                       % filter mis-tune (per dwell)

    g   = gaussPulse(BT, b.gaussSpan, sps);          % unit-DC-gain Gaussian
    nrz = repelem(a, sps);
    fpulse = conv(nrz, g, 'same');                   % smoothed frequency pulse
    % Per-sample phase step: integrates to +/- pi*h*(1+fdev) over one symbol.
    hEff  = 0.5 * (1 + repelem(fdevK, sps));         % h = 1/2 with deviation error
    dtheta = pi*hEff .* fpulse / sps;
    theta = cumsum(dtheta);
    sBB   = exp(1j*theta);
    dg.theta = theta;
end

% ----- linear modulators (map -> pulse-shape -> IQ impairments) ---

function [sBB, dg] = mod_dpsk(b, bits, sps, burst, dg)
%MOD_DPSK  Differential BPSK: bit '1' -> +pi phase step, '0' -> 0.
    N = numel(bits);
    dphiErrK = drawSeq(getf(b,'dphiErrMode','none'), getf(b,'dphiErr',0), N, burst.dphi);
    dphi  = bits*pi + dphiErrK;                      % differential phase per symbol
    phase = cumsum(dphi);
    syms  = exp(1j*phase);
    [sBB, dg] = linearAssemble(b, syms, sps, burst, dg);
end

function [sBB, dg] = mod_dqpsk(b, bits, sps, burst, dg)
%MOD_DQPSK  pi/4-DQPSK: dibit -> differential phase in {+/-pi/4, +/-3pi/4}.
    d  = reshape(bits, 2, []).';                     % [Nsym x 2]
    N  = size(d,1);
    lut = [ pi/4; 3*pi/4; -3*pi/4; -pi/4 ];          % dibits 00,01,10,11
    idx = 2*d(:,1) + d(:,2) + 1;
    dphiErrK = drawSeq(getf(b,'dphiErrMode','none'), getf(b,'dphiErr',0), N, burst.dphi).';
    dphi  = lut(idx) + dphiErrK;
    phase = cumsum(dphi);
    syms  = exp(1j*phase);
    [sBB, dg] = linearAssemble(b, syms.', sps, burst, dg);
end

function [sBB, dg] = mod_qam16(b, bits, sps, burst, dg)
%MOD_QAM16  Gray-coded 16-QAM, unit average power.
    d  = reshape(bits, 4, []).';                     % [Nsym x 4]
    I  = grayLevel(d(:,1), d(:,2));
    Q  = grayLevel(d(:,3), d(:,4));
    syms = (I + 1j*Q).' / sqrt(10);                  % normalise to unit power
    [sBB, dg] = linearAssemble(b, syms, sps, burst, dg);
end

function lv = grayLevel(b1, b2)
%GRAYLEVEL  Two Gray-coded bits -> PAM level in {-3,-1,+1,+3}.
    map = containers.Map({'00','01','11','10'}, {-3,-1,1,3});
    lv = zeros(numel(b1),1);
    for i = 1:numel(b1)
        lv(i) = map(sprintf('%d%d', b1(i), b2(i)));
    end
end

function [sBB, dg] = linearAssemble(b, syms, sps, burst, dg)
%LINEARASSEMBLE  Shared back-end for the linear modulations: EVM, pulse shaping,
%   IQ imbalance and phase noise. syms is a row of complex symbol points.
    N = numel(syms);

    % Additive EVM at the symbol level (constellation scatter)
    evmK = drawSeq(getf(b,'evmMode','none'), getf(b,'evmPct',0), N, burst.evm);
    evmS = abs(evmK)/100 * rms(abs(syms)) / sqrt(2);
    symsImp = syms + evmS.*(randn(1,N) + 1j*randn(1,N));

    dg.sym = symsImp;                                % impaired constellation (for plot)

    % Pulse shaping: impulse train at symbol centres, raised-cosine filter
    rc  = rcPulse(getf(b,'beta',0.35), getf(b,'span',6), sps);
    imp = zeros(1, N*sps);
    imp((0:N-1)*sps + round(sps/2)) = symsImp;
    d   = (numel(rc)-1)/2;
    y   = conv(imp, rc);
    sBB = y(d+1 : d+N*sps);                          % trim filter delay

    % IQ gain/phase imbalance (skews the constellation)
    gDB   = drawSeq(getf(b,'iqGainMode','none'),  getf(b,'iqGainDB',0),  1, burst.iqGain);
    pDeg  = drawSeq(getf(b,'iqPhaseMode','none'), getf(b,'iqPhaseDeg',0), 1, burst.iqPhase);
    g = 10^(gDB(1)/20);  ph = pDeg(1)*pi/180;
    I = real(sBB); Q = imag(sBB);
    sBB = I + 1j*g*(I*sin(ph) + Q*cos(ph));

    % Carrier phase noise (white-phase approximation)
    L = numel(sBB);
    pnK = drawSeq(getf(b,'phNoiseMode','none'), getf(b,'phNoiseRad',0), L, burst.phNoise);
    sBB = sBB .* exp(1j*pnK.*randn(1,L));
end

% ----- pulse / filter kernels -------------------------------------

function p = rcPulse(beta, span, sps)
%RCPULSE  Raised-cosine pulse, unit peak, span symbols, sps samples/symbol.
    t = (-span*sps/2 : span*sps/2) / sps;            % time in symbols
    p = sinc(t) .* cos(pi*beta*t) ./ (1 - (2*beta*t).^2);
    p(~isfinite(p)) = 0;
    p(t == 0) = 1;
    if beta > 0                                      % l'Hopital limit points
        ts = abs(abs(t) - 1/(2*beta)) < 1e-9;
        p(ts) = (pi/4)*sinc(1/(2*beta));
    end
    p = p / max(p);
end

function g = gaussPulse(BT, span, sps)
%GAUSSPULSE  Gaussian frequency pulse, unit DC gain (sum = 1), span symbols.
    t = (-span*sps/2 : span*sps/2) / sps;            % time in symbols
    sigma = sqrt(log(2)) / (2*pi*BT);                % from the BT product
    g = exp(-t.^2 / (2*sigma^2));
    g = g / sum(g);
end

function y = txBandlimit(x, fs, bw)
%TXBANDLIMIT  Transmit reconstruction filter: pass |f| < bw/2 (two-sided
%   passband bw) with a raised-cosine transition, modelling the TX output filter
%   that keeps a modulator inside its channel and so contains switched-oscillator
%   splatter. Zero-phase, applied to one dwell's complex baseband via the FFT.
    N = numel(x);
    if N < 8 || ~isfinite(bw) || bw <= 0; y = x; return; end
    f = (0:N-1)*(fs/N);  f(f >= fs/2) = f(f >= fs/2) - fs;  f = abs(f);
    c  = bw/2;  tr = 0.25*c;                          % 25% raised-cosine transition
    H  = double(f <= c);
    tb = f > c & f <= c + tr;
    H(tb) = 0.5*(1 + cos(pi*(f(tb) - c)/tr));
    y = ifft(fft(x) .* H);
end

% ----- shared time-domain shaping ---------------------------------

function y = applySymbolJitter(sBB, sps, symTolK)
%APPLYSYMBOLJITTER  Time-warp each symbol so its clock period is
%   sps/(1+symTol) samples: models symbol-clock jitter as a piecewise-linear
%   resample of the baseband. Total phase/amplitude progression per symbol is
%   preserved; only its duration changes.
    N = numel(symTolK);
    if all(symTolK == 0); y = sBB; return; end
    Lk = sps ./ (1 + symTolK);                       % desired samples per symbol
    outLen = round(sum(Lk));
    inIdx  = zeros(1, outLen);
    op = 0;
    for kk = 1:N
        Lo = max(1, round(Lk(kk)));
        p  = (0:Lo-1)/Lo;                            % fractional position in symbol
        inIdx(op + (1:Lo)) = (kk-1)*sps + p*sps + 1; % map to input samples
        op = op + Lo;
    end
    inIdx = inIdx(1:op);
    inIdx = min(inIdx, numel(sBB));
    y = interp1(1:numel(sBB), sBB, inIdx, 'linear', 'extrap');
end

function y = applyEdgeRamp(sBB, Lr)
%APPLYEDGERAMP  Raised-cosine on/off ramp at both burst edges.
    y  = sBB;
    Lr = min(Lr, floor(numel(sBB)/2));
    if Lr >= 2
        rise = 0.5 - 0.5*cos(pi*(0:Lr-1)/(Lr-1));
        y(1:Lr)          = y(1:Lr)          .* rise;
        y(end-Lr+1:end)  = y(end-Lr+1:end)  .* fliplr(rise);
    end
end

function c = crc16_ccitt(bits)
%CRC16_CCITT  CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF), MSB-first.
    crc = uint32(hex2dec('FFFF'));
    ply = uint32(hex2dec('1021'));
    msk = uint32(hex2dec('FFFF'));
    for k = 1:numel(bits)
        msb = bitget(crc, 16);
        crc = bitand(bitshift(crc, 1), msk);
        if xor(msb, logical(bits(k)))
            crc = bitxor(crc, ply);
        end
    end
    c = de2bi(double(crc), 16, 'left-msb');
end

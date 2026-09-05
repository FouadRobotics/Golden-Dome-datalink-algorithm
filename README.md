# Golden Dome Data Link Algorithm

Signal-processing algorithm and FPGA-implementation work for a unified,
multiband, multi-waveform tactical data link — the kind of common receive
architecture a layered "Golden Dome" missile-defense shield would need to tie
together comms across services and bands.

Released alongside an article series.

- **Article 1 — Transmitter:** synthesizes a composite, contested multiband RF scene.
- **Article 2 — Receiver architecture & RF front end:** digitizes that scene on a single
  Xilinx Zynq UltraScale+ RFSoC (ZU48DR), plans the frequency / Nyquist scheme, and models
  the analog chains in RF Blockset Circuit-Envelope down to a per-band complex baseband.

## Article 2 — frequency plan (as configured on the RF Data Converter block)

| Band | Tile | Carrier | Fs | Nyquist zone (fold) | DDC NCO | Dec | Baseband |
|---|---|---|---|---|---|---|---|
| BFSK | 0 | 1.5 GHz | 2.4 GSPS | NZ2 inv (0.90) | −0.87 | ÷4 | 600 MS/s |
| CPFSK | 0 | 2.2 GHz | 2.4 GSPS | NZ2 inv (0.20) | −0.18 | ÷4 | 600 MS/s |
| DQPSK | 1 | 3.0 GHz | 2.4 GSPS | NZ3 upright (0.60) | −0.575 | ÷4 | 600 MS/s |
| DPSK | 1 | 4.5 GHz | 2.4 GSPS | NZ4 inv (0.30) | −0.27 | ÷4 | 600 MS/s |
| GMSK | 2 | 6.5→IF 1.0 | 2.4 GSPS | NZ1 upright (1.00) | −0.975 | ÷4 | 600 MS/s |
| 16-QAM | 3 | 10.0→IF 1.2 | 3.84 GSPS | NZ1 upright (1.20) | −1.16 | ÷4 | 960 MS/s |

Each band is brought to baseband by the RF-ADC's **hardened on-chip DDC** (SoC Blockset
RF Data Converter); even Nyquist zones (NZ2, NZ4) invert the spectrum and are conjugated
downstream. Per-hop channelization is deferred to the matched-filter bank of Article 3.

## Contents

| Path | Description |
|------|-------------|
| [`multiband_tx.m`](multiband_tx.m) | **Article 1** — synthesizes the composite multiband RF scene (six modulations across L/S/C/X, hopping, framed, impaired, jammed). |
| [`rx_setup.m`](rx_setup.m) | Receiver parameters; loads the transmitter stimulus. |
| [`rx_frontend.slx`](rx_frontend.slx) | RF Blockset Circuit-Envelope analog front end (four chains). |
| [`rx_run_compare.m`](rx_run_compare.m) | Linear-vs-driven-into-compression mixer study (spectral regrowth). |
| [`rx_delay_budget.m`](rx_delay_budget.m) | Front-end group-delay / latency budget. |
| [`rfdc/`](rfdc/) | **Article 2** — RFSoC model (`rx_frontend_rfdc.slx`), the 2.4/3.84 GSPS plan, build/wire scripts, the article-figure pipeline, P1dB compression sweep, and the S-parameter audit. |
| [`sparams/`](sparams/) | Measured S-parameters (LNAs, IF/preselect filters). |
| [`documentation/`](documentation/README.md) | Transmitter guide + receiver design-space docs. |

## Requirements

- **Article 1:** MATLAB (R2020a+) with Communications Toolbox.
- **Article 2:** MATLAB R2024b with Simulink, RF Blockset, SoC Blockset, DSP System
  Toolbox, and AMD/Xilinx RFSoC support (for the RF Data Converter block).

## Quick start

```matlab
% Article 1 — generate the stimulus (writes waveforms/*.mat, draws figures)
multiband_tx

% Article 2 — receiver front end (from the rfdc/ folder)
cd rfdc
rx_article2_instrument            % add baseband logging to rx_frontend_rfdc.slx
open_system('rx_frontend_rfdc')   % Run (behavioral RF Data Converter — a long run)
rx_article2_save(out)             % pack the completed run
rx_article2_figs                  % render the ADC / DDC / recovered-baseband figures
```

Large stimulus waveforms, datasheet PDFs, and simulation outputs are not tracked here —
regenerate the stimulus with `multiband_tx.m`.

## Roadmap

- **Article 1:** transmitter simulation. ✓
- **Article 2:** receiver architecture, frequency planning, and RF front-end simulation. ✓
- **Article 3:** the demodulation / detection algorithm — a per-channel **matched-filter
  bank** (channelize + hop-detect + extract + matched-filter) feeding per-family demod.

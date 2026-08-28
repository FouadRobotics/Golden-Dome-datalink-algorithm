# Transmitter Simulation — Guide

`multiband_tx.m` is a self-contained MATLAB testbench that synthesizes a single
**composite multiband RF scene** meant to mimic a contested, multi-service
battlespace. It is the stimulus generator for the Golden Dome data-link receiver:
six independent communication systems, spanning four frequency bands, each using a
different modulation family, data rate, and frame structure, each frequency-hopping
within its own band — all summed on a common wideband clock and then hit with
jamming and thermal noise.

---

## 1. What it models

| System | Band | Carrier | Data rate | Modulation | Channels | Hop spacing |
|--------|------|---------|-----------|------------|----------|-------------|
| BFSK   | L | 1.5 GHz | 12 Mb/s  | Binary FSK (non-coherent) | 4 | 60 MHz |
| CPFSK  | S | 2.2 GHz | 8 Mb/s   | Continuous-phase FSK      | 6 | 40 MHz |
| DQPSK  | S | 3.0 GHz | 12 Mb/s  | Differential QPSK         | 4 | 50 MHz |
| DPSK   | C | 4.5 GHz | 5 Mb/s   | Differential PSK          | 4 | 60 MHz |
| GMSK   | C | 6.5 GHz | 8 Mb/s   | Gaussian MSK              | 6 | 50 MHz |
| 16-QAM | X | 10 GHz  | 100 Mb/s | 16-QAM (coherent)         | 8 | 80 MHz |

Each system is a *band unit* — a fully independent configuration block. Adding,
removing, or editing a unit automatically flows through the rest of the script
(the sample clock, the plots, and the jammer references all follow).

---

## 2. How it works (signal flow)

1. **Global setup.** A single wideband sample clock `fs` is derived as an
   oversampling ratio (`OSR = 2.6`) times the highest occupied RF frequency, so the
   composite always satisfies Nyquist for whatever bands you configure.

2. **Per-band framing.** Every dwell carries a framed message. The frame layout is
   **modulation-specific** — a receiver must match the per-family structure:

   | Modulation | Frame structure |
   |------------|-----------------|
   | BFSK       | `PREAMBLE(16) · SYNC(Barker-7) · HDR · PAYLOAD(64) · CRC-8` |
   | CPFSK/DPSK | `PREAMBLE(8) · SFD(Barker-5) · HDR · PAYLOAD(64) · CRC-16` |
   | DQPSK      | `UW(12) · HDR · PAYLOAD(64) · COLOURCODE(8) · CRC-16` |
   | GMSK       | `TAIL(3) · HDR · PAYLOAD(32) · MIDAMBLE(26) · PAYLOAD(32) · CRC-16 · TAIL(3)` (GSM-style) |
   | 16-QAM     | `PREAMBLE(8) · PILOT(16) · SFD(5) · FEC(HDR + PAYLOAD-128 + CRC-16)` (Hamming 7/4) |

3. **Modulation.** Each frame is modulated at baseband by a per-family modulator
   (switched-oscillator FSK, continuous-phase FSK, Gaussian MSK, and pulse-shaped
   differential/linear PSK-QAM), with realistic **impairments baked in** (see §4).

4. **Frequency hopping / dwell scheduling.** Each system hops among its own set of
   channels within its band, with randomized dead time between dwells and an
   on/off amplitude ramp at each burst edge.

5. **Up-conversion.** Each band's complex baseband is up-converted to its RF hop
   carrier and taken to a real passband signal.

6. **Compositing.** All band units are summed into one wideband `txVector`.

7. **Shared channel impairments.** A spot-noise **jammer** (per §5) and broadband
   **thermal AWGN** are applied to the composite.

8. **Normalization + output.** The composite is normalized to full scale
   (`peak |s| = 1`), then saved and/or plotted.

---

## 3. Requirements

- **MATLAB** (R2020a or newer recommended).
- **Communications Toolbox** — used for `de2bi` (bit packing) and `awgn`
  (thermal noise). Everything else (pulse shaping, Gaussian/RC filters, STFT,
  CRC, framing) is done by hand in the script.

No other files are needed; `multiband_tx.m` is self-contained.

---

## 4. Impairments modeled

Realistic, per-modulation impairments are baked into every burst so the receiver
is exercised against non-ideal signals:

- **I/Q gain and phase imbalance** (linear modulations)
- **Phase noise** and **symbol-clock jitter**
- **Tone-deviation / BT** (Gaussian bandwidth-time) tolerances (FSK / GMSK)
- **EVM** (error-vector magnitude) on the constellations
- **Doppler** (e.g., ±100 kHz on the X-band 16-QAM link)

Each anomaly follows a selectable schedule (`none` | `burst` | per-hop).

---

## 5. Jamming

A band-limited Gaussian **barrage jammer** can be placed on the composite:

- `each-band` mode — one jammer per system, centered on its carrier and wide
  enough to blanket all of its hop channels (the "jam every comm" setup).
- `explicit` mode — jammers at exact frequencies you list.

Jammer bandwidth and **signal-to-jammer ratio (SJR)** are configurable
(scalar or one value per jammer).

---

## 6. How to use

From the repository folder in MATLAB:

```matlab
multiband_tx
```

That runs the whole pipeline: it prints a per-band summary, writes the output
files, and (by default) draws the figures.

### Key knobs (top of the file)

| Variable | Default | Purpose |
|----------|---------|---------|
| `THERMAL_ENABLE` / `THERMAL_SNR_DB` | `true` / `30` | Broadband AWGN and its SNR. |
| `JAM_ENABLE` | `true` | Turn the jammer on/off. |
| `JAM_MODE` | `'each-band'` | `'each-band'` or `'explicit'`. |
| `JAM_BW` | `[]` (auto) | Jammer bandwidth(s) [Hz]. |
| `JAM_SJR_DB` | `40` | Signal-to-jammer ratio [dB]. Lower = stronger jammer. |
| `FIX_LENGTH` / `FIXED_DURATION` | `true` / `150e-6` | Pad every run to a fixed total length. |
| `SAVE_FMT` | `'mat'` | `'none'` \| `'mat'` \| `'bin'` \| `'both'`. |
| `SAVE_DIR` | `waveforms/` | Output folder. |
| `SAVE_RXSRC` | `true` | Also export per-band complex baseband for the receiver. |
| `SHOW_PLOTS` | `true` | Draw the figures. |
| `rng(0)` | commented out | Uncomment for a repeatable hop sequence / impairments. |

### Editing the systems

The band-unit configuration lives in **Section 2** of the script. Each `bands(k)`
block sets the modulation, band, carrier `fc0`, hop spacing, symbol rate `Rsym`,
number of channels, and the per-modulation impairment tolerances. Copy a block to
add a system, or edit fields in place — `fs`, the plots, and the jammer references
adapt automatically. The script asserts if adjacent channels would overlap
(`occBW < hopSpacing`).

---

## 7. Outputs

### Files (written to `SAVE_DIR`, default `waveforms/`)

With `SAVE_FMT = 'mat'`:

- `mbtx_<timestamp>.mat` — the composite `txVector` only.
- `mbtx_<timestamp>_meta.mat` — all parameters (clock, bands, jammer, SNR, …).
- `mbtx_<timestamp>_msgs.mat` — the ground-truth payloads actually transmitted.

With `SAVE_FMT = 'bin'` / `'both'` — an `int16` little-endian `.bin` plus a sidecar.

With `SAVE_RXSRC = true` — `mbtx_<timestamp>_rxsrc.mat`, the per-band **complex
baseband envelopes** (referenced to each band's `fc0`), the stimulus consumed by
the receiver model.

> The `waveforms/` outputs are generated artifacts and are **not** committed
> (see `.gitignore`).

### Figures (when `SHOW_PLOTS = true`)

Each is its own figure window:

- **Composite spectrum** — all six systems across L/S/C/X.
- **Signal + jammer (example)** — one system's spectrum overlaid with its jammer.
- **Composite time domain** — the summed passband waveform.
- **Per-system spectrograms** (one per system) — frequency hopping within each band.
- **Per-system diagnostics** (one per system) — a **nominal-vs-impaired**
  comparison against each system's own ideal (error-free) reference:
  constellations for the linear mods (ideal grid / decision points vs impaired
  scatter from EVM and I/Q imbalance; the differential mods show the differential
  constellation) and instantaneous phase over a few bits for the constant-envelope
  mods (ideal vs deviation/BT error + symbol-clock jitter, exaggerated for
  legibility).
- **Per-comm time domain** — one stacked panel per system (before summing),
  sharing a common time axis.

---

## 8. File map

```
multiband_tx.m            the transmitter (this guide documents it)
documentation/README.md   this guide
```

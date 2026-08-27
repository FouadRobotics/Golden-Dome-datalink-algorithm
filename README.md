# Golden Dome Data Link Algorithm

Signal-processing algorithm and FPGA-implementation work for a unified,
multiband, multi-waveform tactical data link — the kind of common receive
architecture a layered "Golden Dome" missile-defense shield would need to tie
together comms across services and bands.

This repository is released alongside an article series. **This first drop covers
Article 1 — the transmitter simulation only.**

## Contents

| Path | Description |
|------|-------------|
| [`multiband_tx.m`](multiband_tx.m) | MATLAB testbench that synthesizes a composite multiband RF scene (six modulations across L/S/C/X, frequency-hopping, framed, impaired, and jammed). |
| [`documentation/`](documentation/README.md) | Guide to how the transmitter works and how to use it. |

## Quick start

In MATLAB, from the repository folder:

```matlab
multiband_tx
```

It prints a per-band summary, writes the waveform files to `waveforms/`, and draws
the figures. See the [documentation](documentation/README.md) for the signal flow,
the configuration knobs, and the outputs.

## Requirements

- MATLAB (R2020a+ recommended)
- Communications Toolbox (`de2bi`, `awgn`)

## Roadmap

- **Article 1 (this drop):** transmitter simulation.
- **Article 2:** frequency / data-rate / decimation planning, front-end simulation,
  and the channelization stage — polyphase channelizers and digital down-converters,
  with filter-bank and decimating-filter design.

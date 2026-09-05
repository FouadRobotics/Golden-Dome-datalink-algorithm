# Golden Dome Receiver — Signal-Processing Design-Space Exploration

**Goal:** a native **fixed-point** Simulink model of the whole receiver DSP path — from the **14-bit ADC samples** through the RFSoC **hardened RF-ADC DDC** and a **per-channel matched-filter bank** to the six per-system demod/detection chains — structured for **maximum FPGA resource-utilization efficiency** on the **Xilinx XCZU48DR** RFSoC. No HDL yet; this is the Simulink modeling stage. This document is the exploration that picks the architecture the model will implement; the **⚑ Architecture revision** section below is the current spec (2.4 GSPS frequency plan), and §0–§8 are the earlier exploration record.

> Companion docs: [`Rx_Demod_Detection_Chains.md`](Rx_Demod_Detection_Chains.md) (per-system demod block diagrams), [`rx_setup.m`](rx_setup.m) (tile/clock/channelizer plan), [`multiband_tx.m`](multiband_tx.m) (system parameters, golden reference).

---

## ⚑ Architecture revision (2026-09-02 — supersedes the channelizer-based body below)

Modeling the real hardware changed two big decisions. **The polyphase channelizer is ditched.** Read this section as the current architecture (it matches `rx_frontend_rfdc.slx`); §0–§8 below are retained as the pre-revision exploration record (4.8 GSPS, polyphase channelizer) — where they differ, this section governs.

**1. DDC = the RF-ADC hardened DDC, not fabric CIC+comp-FIR.**
The RFSoC RF-ADC's on-chip DDC (48-bit NCO + complex mixer + FIR decimation, 80% passband / 89 dB) does the down-conversion **in silicon**. CIC + comp-FIR are dropped (they were only a fabric option). Modeled with the SoC Blockset **RF Data Converter** block (ZCU208 = XCZU48DR). Hardware limits found: ADC ≤ 4.096 GSPS, hardened decimation ∈ {1,2,4,8}. At the rates below (2.4 / 3.84 GSPS) **every tile is ≤ 4.096 GSPS, so all four are modeled by the real block** (no behavioral stand-in). The fabric now **starts at the DDC-decimated baseband**, not the raw 14-bit ADC.

**2. Channelizer + hop detection + extraction + matched filtering → ONE per-channel matched-filter bank** (built later).
Instead of a polyphase channelizer feeding a hop selector, each band uses a **bank of N matched filters — one per hop channel** (N = Nchan: BFSK 4, CPFSK 6, DQPSK 4, DPSK 4, GMSK 6, 16-QAM 8). Each branch = *channel-select mixer → matched filter* (RRC for PSK/QAM, tone for FSK, Gaussian for GMSK). The bank collapses four functions:

- **Channelize** — each branch isolates one hop channel.
- **Detect the hop** — `argmax` over the branch magnitudes = the active channel (**no separate blind energy detector; no FFT scan**).
- **Extract** — the winning branch output *is* that channel at baseband (no hop-following NCO needed).
- **Matched-filter** — the branch filter *is* the symbol matched filter (the demod's separate MF is removed).

Why this replaces the channelizer outright:
- The HDL **Channelizer forces M = power of two**, which does not align with the 80 MHz / 3.84 GSPS grid (needs a ÷3). An **explicit N-branch bank uses exactly N filters** at the true channel frequencies — no power-of-2 constraint, no ÷3 rate-matching.
- One structure does detection **and** extraction **and** matched filtering; only the active (1-of-N) branch feeds the demod.

```mermaid
flowchart LR
  ADC["RF-ADC + hardened DDC<br/>(NCO + decimate, in silicon)"] --> BB["band at baseband"]
  BB --> MFB["per-channel matched-filter bank<br/>(N branches: select + MF)"]
  MFB --> AM["argmax |branch|<br/>= active hop channel"]
  AM --> SEL["active branch<br/>(already matched-filtered)"]
  SEL --> DEMOD["timing → carrier/CFO → decode"]
```

Trade-off vs a steered single path: the bank runs **N branches always-on** (more area, zero detect-latency) instead of one energy-detector-steered extractor. At these low channel rates the N branches fold cheaply, and the bank's simplicity + pow2-avoidance win. Where §2 below lists a "channelizer" primitive and §5 a channelizer DSP line, read **matched-filter bank** instead.

### All six systems — one architecture, one RFSoC building block

Every system now uses the **identical two-stage pattern**: the **RFSoC hardened RF-ADC DDC** (the `RF Data Converter` block — the single shared front-end building block, in silicon) brings its band to baseband, then a **per-channel matched-filter bank** (the single shared fabric building block — same structure, per-modulation coefficients) does channelize + detect + extract + matched-filter. **No channelizer, no separate energy detector, on any tile.**

Hardened decimation ∈ {1,2,4,8}; every band uses **÷4**. **Sample-rate plan: 2.4 GSPS on tiles 0/1/2, 3.84 GSPS on tile 3** (`rx_plan_c.m`). 2.4 GSPS is ≤ 4.096 GSPS *and* a clean ÷8 subrate of the CE model's 19.2 GHz base (3.84 GSPS is 19.2/5), so the whole receiver simulates with the **real** RF Data Converter block on every tile. The **original band pairs are kept** — tile 0 = BFSK + CPFSK, tile 1 = DQPSK + DPSK — because at 2.4 GSPS they fold to distinct, non-overlapping slots, so no re-pairing is needed and the original preselect `.s2p` files still apply. The DDC's fine NCO tunes to each band's folded centre, offset by −½·hopSpacing so the hop grid sits symmetrically about baseband.

| System | Tile | Fs | RF carrier | Sampling (Nyquist zone) | Folded centre → NCO (GHz) | Dec | Baseband | Branches | Branch MF |
|---|---|---|---|---|---|---|---|---|---|
| **BFSK** | 0 | 2.4 GSPS | 1.5 GHz | direct, **NZ2** (inverted*) | 0.90 → −0.87 | ÷4 | 600 MHz | **4** | tone (mark/space) |
| **CPFSK** | 0 | 2.4 GSPS | 2.2 GHz | direct, **NZ2** (inverted*) | 0.20 → −0.18 | ÷4 | 600 MHz | **6** | pulse / tone |
| **DQPSK** | 1 | 2.4 GSPS | 3.0 GHz | direct, **NZ3** (upright) | 0.60 → −0.575 | ÷4 | 600 MHz | **4** | RRC |
| **DPSK** | 1 | 2.4 GSPS | 4.5 GHz | direct, **NZ4** (inverted*) | 0.30 → −0.27 | ÷4 | 600 MHz | **4** | RRC |
| **GMSK** | 2 | 2.4 GSPS | 6.5 GHz | mix LO 5.5→**IF 1.0**, NZ1 | 1.00 → −0.975 | ÷4 | 600 MHz | **6** | Gaussian |
| **16-QAM** | 3 | 3.84 GSPS | 10 GHz | mix LO 8.8→**IF 1.2**, NZ1 | 1.20 → −1.16 | ÷4 | 960 MHz | **8** | RRC |

<sub>*Even Nyquist zones (NZ2: BFSK, CPFSK; NZ4: DPSK) invert the spectrum → conjugate the DDC output downstream.</sub>

**Why 2.4 GSPS + original pairs (verified):**
- **2.4 GSPS** is ≤ 4.096 (real-block-modelable) **and** a clean ÷8 subrate of the CE model's 19.2 GHz fixed-step base — so every tile integrates the actual RF Data Converter block *live* in the CE model. (4.8 GSPS could not: exceeds the 4.096 block cap. 3.84 GSPS is modelable but folds the close pairs onto each other.)
- **Original dual-band pairs kept:** tile 0 = BFSK 1.5→0.90↓ + CPFSK 2.2→0.20↓ (both NZ2); tile 1 = DQPSK 3.0→0.60↑ (NZ3) + DPSK 4.5→0.30↓ (NZ4) — verified no overlap at 2.4 GSPS, so no re-wiring and the **original preselect `.s2p` files apply unchanged**.
- **Direct RF sampling** for tiles 0–1 (no mixers); GMSK & 16-QAM keep their mixers (LO 5.5→IF 1.0, LO 8.8→IF 1.2) because 6.5 & 10 GHz exceed the ~6 GHz RF-ADC analog bandwidth. Even-zone bands (BFSK, CPFSK, DPSK) are conjugated downstream.
- **Cost:** minimal — the original band pairs and preselects are retained; only the ADC sample rate and the GMSK mixer LO (5.3→5.5, IF 1.2→1.0) move, and the golden is regenerated at these rates.

- **Dual-band tiles (0, 1):** the RF-ADC hardened DDC's **dual-band mode** produces both bands' basebands from one ADC (two NCOs at the two folded centres), each feeding its own MF bank.
- **Each branch** = fine-mix to its channel offset → decimate to a few samples/symbol → the modulation's matched filter. Only the 1-of-N active branch (max magnitude) feeds the demod.
- **Shared building blocks:** front end = **one** RF Data Converter DDC configuration (per tile); fabric = **one** parameterized matched-filter branch, instantiated N× per band. Families differ only in the branch MF (tone / RRC / Gaussian) and the downstream detector.

---

## 0. Locked assumptions

| Axis | Decision | Consequence |
|---|---|---|
| Scope | Full path from **14-bit ADC** | DDC + channelizer are redone in fixed point, not inherited from the CE front end |
| Rate model | **SSR-native** | Parallel ADC lanes per fabric clock modeled explicitly |
| Fabric clock | **480 MHz** | 10 lanes @ 4.8 GSPS (tiles 0/1/2), 8 lanes @ 3.84 GSPS (tile 3) |
| Activity | **Worst-case-ready**, 1-of-N hop occupancy banked | 6 hop-followers (not 31 demods); cross-system duty cycle is power-only |
| Efficiency yardstick | Against **real XCZU48DR** budget | DSP58 = 4,272 · LUT = 425,280 · FF = 850,560 · BRAM = 38 Mb · URAM = 22.5 Mb |

The two kinds of idle time, and what each is allowed to buy:

- **Structural idle** (a transmitter can only be on one hop channel at a time → exactly **1 of Nchan** live per band, *even in the worst case*). This is a guarantee → **banked as removed hardware**: one hop-following demod per band, never M parallel demods.
- **Statistical idle** (all six not always transmitting). This is a probability → **not** bankable as area when we must survive the worst case → used **only** for clock-gating/power.

Everything else is won by **clock-rate folding**, which is deterministic and worst-case-correct: the 480 MHz fabric is far faster than any channel rate, so one arithmetic engine time-shares many channels.

---

## 1. System inventory

Six systems, four ADC tiles. Parameters from [`multiband_tx.m`](multiband_tx.m) and [`rx_setup.m`](rx_setup.m).

| # | System | Tile | Fs_ADC | Placement | fc0 | Nchan | Hop spc = **bin rate** | R_sym | bit/sym | samp/sym @ bin |
|---|---|---|---|---|---|---|---|---|---|---|
| 0 | **BFSK** | 0 | 4.8 GSPS | NZ1 direct | 1.50 GHz | 4 | 60 MHz | 12 MBd | 1 | 5.00 |
| 1 | **CPFSK** | 0 | 4.8 GSPS | NZ1 direct | 2.20 GHz | 6 | 40 MHz | 8 MBd | 1 | 5.00 |
| 2 | **DQPSK** | 1 | 4.8 GSPS | NZ2 fold+conj | 3.00 GHz | 4 | 50 MHz | 6 MBd | 2 | 8.33 |
| 3 | **DPSK** | 1 | 4.8 GSPS | NZ2 fold+conj | 4.50 GHz | 4 | 60 MHz | 5 MBd | 1 | 12.0 |
| 4 | **GMSK** | 2 | 4.8 GSPS | mix LO 5.3→IF 1.2 | 6.50 GHz | 6 | 50 MHz | 8 MBd | 1 | 6.25 |
| 5 | **16-QAM** | 3 | 3.84 GSPS | mix LO 8.8→IF 1.2 | 10.0 GHz | 8 | 80 MHz | 25 MBd | 4 | 3.20 |

**Worst-case aggregate active-bin rate** = 60+40+50+60+50+80 = **340 MSPS (complex)**. This is the throughput the demod fabric must sustain with all six live at once — and it is **< 480 MHz**, so in principle a *single* complex arithmetic lane can keep up with all six aggregated. That single fact is what makes the demod stage nearly free (§5).

---

## 2. Families — the sharing skeleton

Group by *detector algebra*, because that determines which building blocks are literally the same silicon.

```mermaid
flowchart TB
  subgraph F1["Family 1 — Non-coherent FM/CPM"]
    BFSK & CPFSK & GMSK*
  end
  subgraph F2["Family 2 — Differential PSK"]
    DPSK & DQPSK
  end
  subgraph F3["Family 3 — Coherent QAM"]
    QAM["16-QAM"]
  end
  F1 -. "tone/discriminator + I&D" .-> SH
  F2 -. "RRC + Gardner + diff-detect" .-> SH
  F3 -. "RRC + Gardner + PLL + slicer + FEC" .-> SH
  SH["Shared primitive library:\nCORDIC · folded FIR MAC · Farrow+NCO timing · correlator · AGC"]
```

<sub>*GMSK sits between families — see the detector fork in §6.*</sub>

| Family | Members | Detector | Matched filter | Carrier | Sync | Shareability |
|---|---|---|---|---|---|---|
| **F1 FM/CPM** | BFSK, CPFSK (+GMSK) | energy / limiter-discriminator (`arg(x·x*₋₁)`) | tone pair / pulse (/ Gaussian) | coarse CFO only | preamble+Barker / sync word | High — DPSK/CPFSK differ only in filter + decision LUT |
| **F2 diff-PSK** | DPSK, DQPSK | differential `x·x*₋₁` | RRC | coarse+fine CFO | unique word | **Very high** — DPSK is binary DQPSK; one engine, constellation-parameterized |
| **F3 QAM** | 16-QAM | coherent slicer | RRC | CFO + pilot PLL (+gain/IQ) | pilot / preamble | Low — unique PLL, equalizer, FEC |

**Shared primitives** (built once as fixed-point library blocks, then instantiated/folded everywhere):

1. **CORDIC** (rotate + vectoring modes) — CFO rotation, differential/discriminator phase, PLL NCO, `atan2`, `abs`. **No DSP** (LUT/shift/add), so it is *free* on the DSP budget and used lavishly.
2. **Folded FIR MAC core** — one parameterizable engine serves RRC, Gaussian, tone, DDC compensation, and channelizer-branch filtering. Fold factor set by (fabric clock ÷ stream rate).
3. **Farrow interpolator + timing-loop NCO** — symbol timing for every coherent/diff family.
4. **Correlator** — preamble / Barker / unique-word / midamble detection; one folded core.
5. **AGC / normalize** — magnitude (CORDIC) + loop; identical across all six.

This is the concrete answer to *"share a lot of the signal processing"*: **five primitives cover every chain**; families differ only in *filter coefficients*, *decision LUTs*, and *control FSMs*.

---

## 3. SSR / clock plan (the resource-dominant part)

The front end runs at full ADC rate, so it dominates DSP and cannot be activity-shared. It **must** be modeled SSR-native.

```mermaid
flowchart LR
  ADC["RF-ADC\nL lanes @ 480 MHz\n(14-bit real)"] --> MIX["Complex NCO mixer\n(SSR, per band)"]
  MIX --> CIC["CIC decimate\n(no multipliers)"]
  CIC --> HB["Halfband / comp FIR\n(rate-reduced)"]
  HB --> CH["Polyphase channelizer\nM bins"]
  CH --> HOP["Hop controller\nselect 1 live bin"]
  HOP --> BB["Per-band complex baseband\n(≤80 MHz, near-scalar)"]
  BB --> DEMOD["Family demod engine\n(folded, §5)"]
```

**Per-tile lane budget @ 480 MHz:**

| Tile | Fs_ADC | **Lanes** | Bands on tile | Notes |
|---|---|---|---|---|
| 0 | 4.8 GSPS | 10 | BFSK + CPFSK | dual NCO mixer (two bands share the tile) |
| 1 | 4.8 GSPS | 10 | DQPSK + DPSK | NZ2 folding → conjugate downstream |
| 2 | 4.8 GSPS | 10 | GMSK | analog mix LO 5.3 → IF 1.2 before ADC |
| 3 | 3.84 GSPS | **8** | 16-QAM | 8 = 2³ → clean for the M=16 channelizer |

**Decimation is re-planned.** The current `Dec = 20/16/3` (prime factors, chosen for the single-rate CE model) becomes a **CIC + halfband cascade** so each stage reduces the SSR lane count by powers of two with *zero* multipliers in the highest-rate stage — the single biggest front-end resource lever. Total decimation per tile is preserved (e.g. tile 0: 4.8 G → 240 MHz DDC), only the factoring changes.

---

## 4. Architecture options

Three points on the sharing spectrum, plus the recommended hybrid.

```mermaid
flowchart LR
  A["A · Replicated\n31 full chains\n(1 per hop channel)"] -->|"bank 1-of-N"| B["B · Structural-shared\n6 hop-follower chains\n(1 per band)"]
  B -->|"fold within family"| C["C · Family engines\n3 folded engines\n+ shared primitives"]
  C -->|"fold across families"| D["D · Universal engine\n1-2 time-mux datapaths\nfor all six"]
```

| Option | What is instantiated | DSP (est.) | Control/LUT | Verdict |
|---|---|---|---|---|
| **A Replicated** | 31 per-channel chains | huge, mostly idle | low | ❌ wasteful — M-parallel demods never used simultaneously |
| **B Structural** | 6 per-band chains (1-of-N banked) | moderate | low | ✅ safe floor, but each family's blocks duplicated |
| **C Family engines** | 3 family engines + 5 shared primitives, folded | **low** | moderate | ✅ **recommended** — sharing where algebra matches |
| **D Universal** | 1–2 time-mux datapaths for all six | lowest | **high** | ⚠ control/mux LUT overruns the DSP it saves; poor scalability |

**Why C, not D.** At 480 MHz the demod stage is already DSP-trivial (§5), so squeezing families onto one universal datapath saves a handful of DSPs while paying a large price in mux/FSM/scheduling LUT and verification pain. Sharing **within** a family is clean (same algebra); sharing **across** families is not worth it. C keeps the DSP win and stays modular for later HDL.

---

## 5. Resource estimate vs XCZU48DR (Option C)

First-order, throughput-rule sizing: `DSP ≈ Ntaps × Fs_stream ÷ fclk` (one DSP58 = one 480 MHz MAC). Assumptions stated; **Phase 1 replaces these with Fixed-Point Tool + HDL resource reports.**

**Front end (per-tile, full rate — the driver):**

| Block | Basis | DSP |
|---|---|---|
| NCO mixers | real×complex = 2 mult/lane; t0,t1 dual-band (2 mixers), t2,t3 single | 40+40+20+16 ≈ **116** |
| CIC decimators | multiplier-free (adders/LUT) | 0 |
| Halfband / comp FIR | ~10 DSP/tile after rate reduction | ≈ **40** |
| Polyphase channelizers | ~12 taps/branch: t3 (FsDdc 1.28 G) ≈ 32, t0/t1/t2 ≈ 8 each | ≈ **56** |
| **Front-end subtotal** | | **≈ 210 DSP** |

**Demod (Option C, folded @ 480 MHz):**

| Block | Basis | DSP |
|---|---|---|
| Matched filters (RRC/Gaussian/tone) | ~24 taps × ≤80 MHz ÷ 480 | ≈ **30** total |
| Timing (Farrow, cubic) | 4-mult/interp, folded | ≈ **20** |
| CFO / differential / discriminator / PLL | **CORDIC → 0 DSP** | 0 |
| AGC, slicers, demap | LUT/compare | ~0 |
| **Demod subtotal** | | **≈ 50–150 DSP** |

**Totals:**

| Resource | Estimate | XCZU48DR | Utilization |
|---|---|---|---|
| **DSP58** | ~260–360 | 4,272 | **6–8 %** |
| CLB LUT | driven by CIC combs, SSR routing, control FSMs, channelizer | 425,280 | *the real watch-item* → Phase 1 |
| BRAM/URAM | channelizer coeff/data, NCO tables, timing/sync buffers | 38 / 22.5 Mb | modest |
| FEC (16-QAM) | **offload to hardened SD-FEC** → ~0 fabric | 8 SD-FEC cores | see §7 |

**Headline finding.** The receiver is **DSP-light** — even the naive design fits, so "most efficient" is *not* a fight over scarce multipliers. It is won by (a) a clean SSR front end with multiplier-free CIC decimation, (b) folding the demod onto shared family engines, (c) CORDIC (free) for all rotation/phase work, and (d) keeping LUT/BRAM and control complexity down. **LUT and control are the binding constraints, not DSP** — so the model should be built to expose those early via HDL resource estimation.

---

## 6. GMSK detector fork (a sub-exploration)

GMSK is the one system that straddles families:

| Path | Blocks | Cost | Reuse | BER |
|---|---|---|---|---|
| **Limiter-discriminator** | CORDIC `arg(x·x*₋₁)` + pulse MF + I&D | cheap, **0 extra DSP** | folds into **F1** | ~1–2 dB worse |
| **Coherent MLSE** | derotate + Gaussian MF + midamble channel est. + Viterbi | Viterbi ACS traceback (LUT/BRAM), own engine | none | best |

**Recommendation:** start GMSK in **F1 via the discriminator** (max reuse, DSP-free) and keep MLSE as an optional drop-in if link budget demands it. Decision deferred to Phase 4, gated on the required GMSK sensitivity.

---

## 7. Open parameters (need your input before/at build)

1. **16-QAM FEC** — type and rate? Candidate: **offload to the RFSoC hardened Soft-Decision FEC** cores (keeps fabric free). If it must live in fabric, name the code (conv/Viterbi, turbo, LDPC) so I can size it.
2. **GMSK detector** — accept the discriminator (recommended) or require MLSE?
3. **16-QAM equalizer** — the TX impairments are IQ imbalance + phase noise + AWGN (no multipath); a **1-tap gain/phase (pilot-aided) correction may suffice** without a full adaptive equalizer. Confirm the channel model.
4. **Hard latency cap** — none defined today. If a downstream deadline exists, it caps folding depth; otherwise I fold freely.
5. **Word-length start point** — proposal: 14-bit ADC → normalize to 16-bit / 15-frac complex, 18-bit coeffs, 48-bit accum (DSP58-native), CORDIC 16-bit. Confirm or adjust.

---

## 8. Recommended architecture & build plan

**Architecture: Option C** — per-tile SSR front end (multiplier-free CIC decimation + polyphase channelizer + hop controller) feeding **three folded family engines** (F1 FM/CPM, F2 diff-PSK, F3 QAM) built on **five shared fixed-point primitives** (CORDIC, folded FIR, Farrow timing, correlator, AGC). Structural 1-of-N sharing banked; cross-system duty cycle reserved for clock-gating.

Phased Simulink build (each phase bit-true-verified against the floating-point golden in [`rx_results.mat`](rx_results.mat)):

```mermaid
flowchart LR
  P1["P1 · SSR ADC IF +\none-tile DDC\n(fixed point, CIC+HB)"] --> P2["P2 · Polyphase\nchannelizer +\nhop controller"]
  P2 --> P3["P3 · Shared primitive\nlibrary (CORDIC, FIR,\nFarrow, correlator, AGC)"]
  P3 --> P4["P4 · Family engines\nF1 / F2 / F3"]
  P4 --> P5["P5 · Integrate 4 tiles\n+ full-system verify\n+ HDL resource estimate"]
```

| Phase | Deliverable | Verification |
|---|---|---|
| P1 | Tile-0 SSR front end, fixed point | bit-true vs float DDC output; word-length error |
| P2 | Channelizer + hop follower | active-bin baseband matches golden per hop |
| P3 | Reusable primitive library (masked subsystems) | unit tests per primitive |
| P4 | F1/F2/F3 demod engines | per-system BER vs golden |
| P5 | 4-tile top model | all-six-live worst case; **first real DSP/LUT/BRAM report** |

---

## Summary

- **Split into 3 families** (FM/CPM, diff-PSK, coherent QAM) sharing **5 primitives**; families differ only in coefficients, decision LUTs, and control.
- **480 MHz SSR fabric**, 10/8 lanes; front end re-planned to **multiplier-free CIC + halfband** decimation — the biggest resource lever.
- Structural **1-of-N** sharing banked (6 hop-followers); worst-case-safe. Duty cycle → power only.
- Receiver is **DSP-light (~6–8 %)**; **LUT/BRAM/control are the real constraints** → build to surface them early.
- **Recommended: Option C** (family engines), then the 5-phase bit-true build.

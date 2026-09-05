# Golden Dome Receiver — Demodulation & Detection Processing Chains

**Scope:** the per-system demodulation/detection chains for the **MATLAB fixed-point model** (native fixed point first; Simulink-for-HDL later). Each chain begins at the **per-channel complex baseband** that the front end (Article 2: DDC + polyphase channelizer) already delivers — i.e. one recovered hop channel per system. Only the demod/detection stage is shown here.

> These are reference block diagrams, not final architectures. Block *ordering* (especially timing vs. carrier recovery) is design-dependent and can be retuned once the fixed-point model is running.

---

## 0. Input handoff (from the Article 2 front end)

> **Architecture update (2026-09-02):** the polyphase channelizer is **ditched**. The DDC is now the **RF-ADC hardened DDC** (in-silicon NCO + decimate); channel isolation, hop detection, extraction, and matched filtering are all done by a **per-channel matched-filter bank** (one branch per hop channel). See the revision section in [`Rx_SigProc_DSE.md`](Rx_SigProc_DSE.md).

```mermaid
flowchart LR
  RF["RF-ADC + hardened DDC<br/>(NCO + decimate, in silicon)"] --> BB0["band at baseband"]
  BB0 --> MFB["per-channel matched-filter bank<br/>(N branches: select + MF)"]
  MFB --> AM["argmax |branch|<br/>= active hop channel"]
  AM --> BB["active branch:<br/>per-channel baseband,<br/>already matched-filtered"]
  BB --> DEMOD["per-system demod chain<br/>(below)"]
```

The demod chains consume `BB` — the active branch of the matched-filter bank (complex baseband at the channel rate Δf, a few samples per symbol, **already matched-filtered**). The bank's `argmax` over branch magnitudes selects the live hop channel (blindly, no schedule). **Note:** because the bank branch already applies the symbol matched filter, the **`RRC / tone / Gaussian matched-filter` block shown inside each demod chain below is provided by the bank branch** — treat those per-chain MF blocks as the bank branch, not a second filter.

---

## 1. BFSK — non-coherent binary FSK

Non-coherent: no carrier-phase recovery needed; only a coarse CFO correction to keep the mark/space tones in band. Detection uses the long preamble plus the Barker sync word.

```mermaid
flowchart LR
  IN["Per-channel<br/>baseband"] --> AGC["AGC /<br/>normalize"]
  AGC --> BD["Burst /<br/>energy detect"]
  BD --> CFO["Coarse CFO<br/>correct"]
  CFO --> MF["Mark + space<br/>tone matched filters"]
  MF --> ENV["Magnitude<br/>(envelope)"]
  ENV --> TIM["Symbol timing<br/>integrate + dump"]
  TIM --> DEC["Non-coherent<br/>decision"]
  DEC --> FS["Preamble + Barker<br/>frame sync"]
  FS --> OUT["Deframe → bits"]
```

---

## 2. CPFSK — continuous-phase FSK

Demodulated with a limiter–discriminator (instantaneous frequency), followed by a pulse matched filter and symbol integration. Non-coherent, so again only a coarse CFO correction.

```mermaid
flowchart LR
  IN["Per-channel<br/>baseband"] --> AGC["AGC /<br/>normalize"]
  AGC --> BD["Burst /<br/>energy detect"]
  BD --> CFO["Coarse CFO<br/>correct"]
  CFO --> DISC["Freq discriminator<br/>arg(x · conj(x[-1]))"]
  DISC --> MF["Pulse<br/>matched filter"]
  MF --> TIM["Symbol timing<br/>recovery"]
  TIM --> DEC["Decision"]
  DEC --> FS["Preamble + sync<br/>word"]
  FS --> OUT["Deframe → bits"]
```

---

## 3. DQPSK — differential QPSK

Differential detection removes the need for absolute carrier phase, but residual CFO still rotates the differential phase, so a coarse+fine CFO correction is kept. Frame sync uses the unique word; a network/colour code check follows.

```mermaid
flowchart LR
  IN["Per-channel<br/>baseband"] --> AGC["AGC /<br/>normalize"]
  AGC --> MF["RRC<br/>matched filter"]
  MF --> TIM["Symbol timing<br/>(Gardner)"]
  TIM --> CFO["Coarse + fine<br/>CFO correct"]
  CFO --> DIFF["Differential detect<br/>x · conj(x[-1])"]
  DIFF --> DEC["QPSK decision<br/>(Gray)"]
  DEC --> FS["Unique-word<br/>frame sync"]
  FS --> NC["Network / colour<br/>code check"]
  NC --> OUT["Deframe → bits"]
```

---

## 4. DPSK — differential BPSK

Same idea as DQPSK, binary.

```mermaid
flowchart LR
  IN["Per-channel<br/>baseband"] --> AGC["AGC /<br/>normalize"]
  AGC --> MF["RRC<br/>matched filter"]
  MF --> TIM["Symbol timing<br/>recovery"]
  TIM --> CFO["CFO correct"]
  CFO --> DIFF["Differential detect<br/>x · conj(x[-1])"]
  DIFF --> DEC["BPSK decision"]
  DEC --> FS["Unique-word<br/>frame sync"]
  FS --> OUT["Deframe → bits"]
```

---

## 5. GMSK — Gaussian MSK (GSM-style burst)

MSK-type coherent path: derotate by π/2 per sample, Gaussian matched filter, then a midamble correlation that provides both sync and a channel estimate for an MLSE (Viterbi) detector. A simpler limiter–discriminator + threshold detector is a valid lower-complexity alternative.

```mermaid
flowchart LR
  IN["Per-channel<br/>baseband"] --> AGC["AGC /<br/>normalize"]
  AGC --> DR["Derotate<br/>(−π/2 per sample)"]
  DR --> MF["Gaussian<br/>matched filter"]
  MF --> TIM["Symbol timing<br/>recovery"]
  TIM --> CFO["CFO correct"]
  CFO --> MID["Midamble corr.<br/>sync + channel est."]
  MID --> MLSE["MLSE / Viterbi<br/>detector"]
  MLSE --> OUT["Deframe → bits"]
```

---

## 6. 16-QAM — coherent, pilot-aided, FEC

Fully coherent: matched filtering, timing recovery, coarse CFO from the preamble, then pilot-aided carrier-phase (and gain) recovery, an optional equalizer, a 16-QAM slicer, Gray demap, and FEC decode.

```mermaid
flowchart LR
  IN["Per-channel<br/>baseband"] --> AGC["AGC /<br/>normalize"]
  AGC --> MF["RRC<br/>matched filter"]
  MF --> TIM["Symbol timing<br/>(Gardner)"]
  TIM --> CFO["Coarse CFO<br/>(preamble)"]
  CFO --> CPR["Carrier phase recovery<br/>(pilot-aided PLL)"]
  CPR --> EQ["Equalizer<br/>(optional)"]
  EQ --> SL["16-QAM<br/>slicer"]
  SL --> DM["Gray demap"]
  DM --> FEC["FEC decode"]
  FEC --> OUT["Descramble → bits"]
```

---

## Summary

| System | Detector type | Matched filter | Carrier handling | Sync field | Decode |
|---|---|---|---|---|---|
| BFSK   | Non-coherent energy | mark/space tone filters | coarse CFO only | preamble + Barker | deframe |
| CPFSK  | Limiter–discriminator | pulse MF | coarse CFO only | preamble + sync word | deframe |
| DQPSK  | Differential | RRC | coarse + fine CFO | unique word | colour/network code |
| DPSK   | Differential | RRC | CFO correct | unique word | deframe |
| GMSK   | MLSE (or discriminator) | Gaussian | CFO correct | midamble | deframe |
| 16-QAM | Coherent slicer | RRC | CFO + pilot phase/gain | pilot / preamble | FEC + descramble |

**Shared building blocks** (implement once, reuse across chains): AGC / normalization, CFO estimate+correct (CORDIC-based rotator), matched-filter FIR, interpolating symbol-timing recovery, sync-word / preamble correlator (burst detection), and deframing.

---

## Fixed-point notes (MATLAB-native stage)

- Keep everything **complex fixed point** from the channelizer output onward; carry an explicit word length / fraction length per stage (e.g. start 16-bit, 15 frac after normalize).
- Use **CORDIC** for rotations and phase/`atan2` (CFO correction, differential detection, discriminator) rather than divides — HDL-friendly and bit-reproducible.
- Matched filters, discriminators, and timing interpolators are all **FIR**; size their coefficient and accumulator word lengths the way the DDC/channelizer FIRs were sized (16-bit coeffs, 32-bit accumulator is a good starting point).
- Model timing recovery with an **interpolation filter (Farrow) + loop filter (NCO)**; keep the loop-filter word length generous to avoid limit cycles.
- Prototype each block first in **floating point**, then quantize with the Fixed-Point Tool and compare bit-true error before moving to the Simulink/HDL stage.
- MATLAB objects that already support fixed point and map to HDL later: `dsp.FIRDecimator` / `dsp.FIRFilter`, `comm.CarrierSynchronizer`, `comm.SymbolSynchronizer`, `comm.*Demodulator`, `comm.ViterbiDecoder`, plus `fi`/`fimath` for the custom logic.

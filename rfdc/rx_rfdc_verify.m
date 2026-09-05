function rx_rfdc_verify(src)
%RX_RFDC_VERIFY  Sanity-check the single-block RF Data Converter DDC outputs
%   after a CE simulation of rx_frontend_rfdc. Reconstructs each band's complex
%   baseband from the logged rfdc_<band>_I/_Q/_V, plots its power spectrum, and
%   overlays the expected hop-channel centres so you can see the DDC put the
%   right band at baseband on the right grid.
%
%   Usage after the sim:
%     rx_rfdc_verify                 % reads rfdc_* variables from the base workspace
%     rx_rfdc_verify(out)            % or pass a Simulink.SimulationOutput
%     rx_rfdc_verify('run.mat')      % or a .mat file holding the rfdc_* vars
%
%   Even-Nyquist-zone bands (BFSK, CPFSK, DPSK) are conjugated so their
%   spectrum shows upright, matching the expected grid. Prints an in-band
%   energy fraction per band as a quick pass indicator.

here=fileparts(mfilename('fullpath')); cd(fileparts(here));

% per-band table: name, Nchan, hop(MHz), spc, Fs_baseband(MHz), conj(even NZ)
% Fs_baseband = ADC rate / decimation (dec 4 all): 2.4 tiles -> 600, 16-QAM -> 960.
% spc matches rx_wire_rfdc (stream 120 MHz for all). The dual-band tiles (0,1)
% also carry the tile-mate band at the baseband edge (rejected downstream).
B = {
 'BFSK', 4, 60, 5, 600, true
 'CPFSK',6, 40, 5, 600, true
 'DQPSK',4, 50, 5, 600, false
 'DPSK', 4, 60, 5, 600, true
 'GMSK', 6, 50, 5, 600, false
 '16QAM',8, 80, 8, 960, false
};

% resolve a getter for the logged vars from base ws / SimulationOutput / .mat
if nargin<1 || isempty(src)
  getv=@(n) evalin('base',n);
  has =@(n) evalin('base',sprintf('exist(''%s'',''var'')',n))>0;
elseif ischar(src) || isstring(src)
  S=load(char(src)); getv=@(n) S.(n); has=@(n) isfield(S,n);
else                                   % Simulink.SimulationOutput
  getv=@(n) src.(n);   has=@(n) ismember(n, src.who);
end

figure('Name','RF Data Converter DDC verification','Color','w','Position',[80 80 1200 720]);
tl=tiledlayout(2,3,'TileSpacing','compact','Padding','compact');
for i=1:size(B,1)
  band=B{i,1}; N=B{i,2}; hop=B{i,3}*1e6; spc=B{i,4}; Fs=B{i,5}*1e6; docj=B{i,6};
  vI=['rfdc_' band '_I']; vQ=['rfdc_' band '_Q']; vV=['rfdc_' band '_V'];
  ax=nexttile;
  if ~(has(vI)&&has(vQ))
    title(ax,[band ' — no data']); axis(ax,'off'); continue;
  end
  I=squeeze(getv(vI)); Q=squeeze(getv(vQ));           % [spc x Ncycles]
  if size(I,1)~=spc && size(I,2)==spc, I=I.'; Q=Q.'; end
  if has(vV)
    V=logical(squeeze(getv(vV))); V=V(:).';
    if numel(V)==size(I,2), I=I(:,V); Q=Q(:,V); end   % keep valid cycles
  end
  x=double(I(:))+1j*double(Q(:));                     % column-major = time order
  x=x(x~=0); if isempty(x), title(ax,[band ' — empty']); axis(ax,'off'); continue; end
  if docj, x=conj(x); end                             % even NZ -> upright

  nfft=2^floor(log2(min(4096,numel(x))));            % power of 2, never exceeds signal length
  if nfft<16, title(ax,[band ' — too few samples']); axis(ax,'off'); continue; end
  [P,f]=pwelch(x,hann(nfft),nfft/2,nfft,Fs,'centered');
  plot(ax,f/1e6,10*log10(P+eps),'LineWidth',0.9); hold(ax,'on'); grid(ax,'on');

  % expected hop-channel centres. NCO tuned to fold-hop/2 puts them at
  % symmetric + hop/2; but conjugating an even-NZ band flips the axis, so the
  % offset becomes -hop/2 (verified against the peak positions of every band).
  off = hop/2; if docj, off = -hop/2; end
  ctr=(((1:N)-(N+1)/2)*hop + off);
  yl=get(ax,'YLim');
  for c=ctr, plot(ax,[c c]/1e6,yl,'--','Color',[.85 .3 .3 .6]); end
  span=[min(ctr)-hop/2, max(ctr)+hop/2];              % occupied band edges
  plot(ax,[span(1) span(1)]/1e6,yl,'-','Color',[.2 .5 .9]);
  plot(ax,[span(2) span(2)]/1e6,yl,'-','Color',[.2 .5 .9]);

  % in-band energy fraction (quick pass indicator)
  inb=f>=span(1) & f<=span(2); frac=sum(P(inb))/sum(P);
  title(ax,sprintf('%s  (%d ch, %g MHz)  in-band %.0f%%', band, N, hop/1e6, 100*frac));
  xlabel(ax,'baseband (MHz)'); ylabel(ax,'PSD (dB)');
  xlim(ax,[-Fs/2 Fs/2]/1e6);
  fprintf('  %-6s  Fs=%g MHz  samples=%d  in-band energy=%.1f%%\n', band, Fs/1e6, numel(x), 100*frac);
end
title(tl,'RF Data Converter DDC — per-band baseband spectra (dashed = hop-channel centres, blue = band edges)');

outdir=here; fig=fullfile(outdir,'rfdc_verify.png');
exportgraphics(gcf,fig,'Resolution',130); fprintf('saved %s\n', fig);
end

function rx_sparam_audit()
%RX_SPARAM_AUDIT  Compare the model's sparams/*.s2p against the manufacturer
%   datasheet S-parameter files. Reads files only -- runs no simulation.
%   Prints S21 (gain / insertion loss) and passband checks per component.

prj = fileparts(fileparts(mfilename('fullpath')));   % project root
cd(prj);
sp = @(f) sparameters(f);
g21 = @(S,fq) interp1(S.Frequencies, 20*log10(abs(rfparam(S,2,1))), fq, 'linear', 'extrap');
g11 = @(S,fq) interp1(S.Frequencies, 20*log10(abs(rfparam(S,1,1))), fq, 'linear', 'extrap');
row = @(v) sprintf('%7.1f', v);

fprintf('======== S-PARAMETER AUDIT (files only, no sim) ========\n\n');

% ---------- LNAs ----------
A = dir('PMA3-14LN+_S2P/*6V_Plus25DegC*.s2p');   realA = fullfile(A(1).folder, A(1).name);
B = dir('PMA-183PLN+_S2P/*2.6V_Plus25DegC*.s2p'); realB = fullfile(B(1).folder, B(1).name);
fqA=[1 2 3 4 5 6.5]*1e9;  fqB=[6 8 10 12 14]*1e9;
mA=sp('sparams/lna_pma314.s2p'); rA=sp(realA);
mB=sp('sparams/lna_pma183.s2p'); rB=sp(realB);
fprintf('PMA3-14LN+ (chains 0/1/2 LNA)  freq GHz: %s\n', sprintf('%7.1f',fqA/1e9));
fprintf('  model S21   : %s\n', row(g21(mA,fqA)));
fprintf('  real  S21   : %s   <- %s\n', row(g21(rA,fqA)), A(1).name);
fprintf('  model S11   : %s\n', row(g11(mA,fqA)));
fprintf('  real  S11   : %s\n\n', row(g11(rA,fqA)));
fprintf('PMA-183PLN+ (chain 3 LNA)     freq GHz: %s\n', sprintf('%7.1f',fqB/1e9));
fprintf('  model S21   : %s\n', row(g21(mB,fqB)));
fprintf('  real  S21   : %s   <- %s\n', row(g21(rB,fqB)), B(1).name);
fprintf('  model S11   : %s\n', row(g11(mB,fqB)));
fprintf('  real  S11   : %s\n\n', row(g11(rB,fqB)));

% ---------- IF filters ----------
fqIF=[0.5 0.8 1.0 1.2 1.5 2.0]*1e9;
i2=sp('sparams/if_chain2.s2p'); i3=sp('sparams/if_chain3.s2p');
fprintf('IF filter chain2 (GMSK, IF 1.0)  freq GHz: %s\n', sprintf('%7.2f',fqIF/1e9));
fprintf('  S21 dB      : %s\n', row(g21(i2,fqIF)));
fprintf('IF filter chain3 (16QAM, IF 1.2) freq GHz: %s\n', sprintf('%7.2f',fqIF/1e9));
fprintf('  S21 dB      : %s\n\n', row(g21(i3,fqIF)));

% ---------- Preselects: passband S21 at the band, stopband rejection ----------
bands = {'chain0',[1.5 2.2],[0.9 3.0]; 'chain1',[3.0 4.5],[2.0 5.5]; ...
         'chain2',[6.5],[5.0 7.5]; 'chain3',[10.0],[8.5 11.0]};
for k=1:size(bands,1)
  P=sp(['sparams/preselect_' bands{k,1} '.s2p']);
  fin=bands{k,2}*1e9;
  fprintf('Preselect %s  in-band S21 @ %s GHz: %s dB\n', bands{k,1}, ...
      sprintf('%.2f ',bands{k,2}), row(g21(P,fin)));
end
fprintf('\nDONE.\n');
end

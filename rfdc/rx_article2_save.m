function outfile = rx_article2_save(src)
%RX_ARTICLE2_SAVE  Pack every Article-2 data output from a completed run of
%   rx_frontend_rfdc.slx into rfdc/rx_article2_data.mat, with a self-describing
%   metadata struct, ready for rx_article2_figs.m.
%
%   Usage
%     rx_article2_save(out)   % out = the Simulink.SimulationOutput from sim()
%     rx_article2_save        % no arg -> uses variable 'out' in the base workspace
%                             %   (this is what a UI "Run" leaves behind, since the
%                             %    model is in single-simulation-output mode)
%
%   The model logs into 'out' (not base vars) because it uses single-output mode,
%   which is also how rx_make_article2_figs.m consumes it (out.adc_real0, ...).
%
%   Data packed (whatever is present in 'out')
%     CE front-end taps (per-tile ADC rate):
%        adc_real0..3   reconstructed real ADC voltage per tile
%        adc_if0..3     IF-node taps ; bb_presel*/bb_lna*/bb_mix*  CE node taps
%     RF-ADC hardened-DDC baseband (int16 frames [SPC x 1 x Nframes]):
%        rfdc_<band>_I , rfdc_<band>_Q   6 bands
%   Fields are stored raw; rx_article2_figs serialises the frames
%   (reshape(squeeze(x),[],1)) at Fs = meta.band(k).FsBaseband.

if nargin < 1 || isempty(src)
    assert(evalin('base','exist(''out'',''var'')==1'), ...
        ['No SimulationOutput given and no base variable ''out'' found. ' ...
         'Run the model first, then call rx_article2_save(out).']);
    src = evalin('base','out');
end
assert(isa(src,'Simulink.SimulationOutput'), 'src must be a Simulink.SimulationOutput.');

here    = fileparts(mfilename('fullpath'));
outfile = fullfile(here,'rx_article2_data.mat');

% ---- copy every logged signal out of the SimulationOutput ----
names = src.who;
S = struct();
nsig = 0;
for i = 1:numel(names)
    nm = names{i};
    if strcmp(nm,'tout'), S.tout = src.get('tout'); continue; end
    S.(nm) = src.get(nm);
    nsig = nsig + 1;
end

S.meta = rx_article2_meta();
save(outfile,'-struct','S','-v7.3');
fprintf('[rx_article2_save] %d signals + meta -> %s\n', nsig, outfile);
end

% ------------------------------------------------------------------------------
function meta = rx_article2_meta()
% The 2.4 GSPS frequency plan actually configured on the RF Data Converter block.
% name  tile  RFcarrierGHz  LO_GHz(0=direct)  IF_GHz  ncoGHz  dec  FsAdc  NZ  evenZoneConj  Nchan  branchMF
B = {
 'BFSK' ,0, 1.5 ,0   ,1.5 ,-0.87 ,4,2.40e9,2,true ,4,'tone'    ;
 'CPFSK',0, 2.2 ,0   ,2.2 ,-0.18 ,4,2.40e9,2,true ,6,'pulse'   ;
 'DQPSK',1, 3.0 ,0   ,3.0 ,-0.575,4,2.40e9,3,false,4,'RRC'     ;
 'DPSK' ,1, 4.5 ,0   ,4.5 ,-0.27 ,4,2.40e9,4,true ,4,'RRC'     ;
 'GMSK' ,2, 6.5 ,5.5 ,1.0 ,-0.975,4,2.40e9,1,false,6,'Gaussian';
 '16QAM',3,10.0 ,8.8 ,1.2 ,-1.16 ,4,3.84e9,1,false,8,'RRC'     ;
};
meta = struct();
meta.plan      = ['2.4 GSPS (tiles 0/1/2), 3.84 GSPS (tile 3); ' ...
                  'single hardened RF-ADC DDC (NCO+decimate-by-4), no channelizer'];
meta.fabricClk = 120e6;                 % Hz, common PL frame clock
meta.savedOn   = char(datetime('now'));
for k = 1:size(B,1)
    s = struct();
    s.name         = B{k,1};
    s.tile         = B{k,2};
    s.RFcarrier    = B{k,3}*1e9;
    s.LO           = B{k,4}*1e9;
    s.IF           = B{k,5}*1e9;
    s.ncoGHz       = B{k,6};
    s.dec          = B{k,7};
    s.FsAdc        = B{k,8};
    s.Nyquist      = B{k,9};
    s.evenZoneConj = B{k,10};   % even Nyquist zone -> inverted spectrum -> conjugate to restore
    s.Nchan        = B{k,11};
    s.branchMF     = B{k,12};
    s.FsBaseband   = B{k,8}/B{k,7};   % 600 MS/s (tiles 0-2) or 960 MS/s (tile 3)
    s.varI         = ['rfdc_' B{k,1} '_I'];
    s.varQ         = ['rfdc_' B{k,1} '_Q'];
    s.adcTap       = sprintf('adc_real%d', B{k,2});
    meta.band(k)   = s; %#ok<AGROW>
end
end

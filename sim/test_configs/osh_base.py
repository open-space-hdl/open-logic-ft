# ---------------------------------------------------------------------------------------------------
# Copyright (c) 2025 by Oliver Bruendler
# Authors: Oliver Bruendler
# ---------------------------------------------------------------------------------------------------

# ---------------------------------------------------------------------------------------------------
# Imports
# ---------------------------------------------------------------------------------------------------
from .utils import named_config, reset_tmr_configs, seu_configs
import importlib.util
import os


def load_cosim(tb_name):
    """cosim() of test/base/<tb_name>/cosim.py (the test folders are no Python packages)"""
    path = os.path.join(os.path.dirname(__file__), '../../test/base', tb_name, 'cosim.py')
    spec = importlib.util.spec_from_file_location(f'{tb_name}_cosim', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.cosim


# Reed-Solomon codes of the RS testbenches
Ccsds_c = {'SymbolWidth_g': 8, 'FieldPolynomial_g': 0x87, 'CodewordSymbols_g': 255, 'RootStep_g': 11,
           'DualBasis_g': 117}
RsCodes_c = {
    # CCSDS 131.0-B-5: E = 16 and E = 8, dual basis
    'ccsds16': Ccsds_c | {'DataSymbols_g': 223, 'FirstRoot_g': 212},
    'ccsds8':  Ccsds_c | {'DataSymbols_g': 239, 'FirstRoot_g': 45},
    # Polynomial basis, x^8 + x^4 + x^3 + x^2 + 1, first root alpha^0 and alpha^1
    'rs255b0': {'SymbolWidth_g': 8, 'FieldPolynomial_g': 0x1D, 'CodewordSymbols_g': 255, 'DataSymbols_g': 239,
                'FirstRoot_g': 0, 'RootStep_g': 1, 'DualBasis_g': 0},
    'rs255b1': {'SymbolWidth_g': 8, 'FieldPolynomial_g': 0x1D, 'CodewordSymbols_g': 255, 'DataSymbols_g': 239,
                'FirstRoot_g': 1, 'RootStep_g': 1, 'DualBasis_g': 0},
    # Natively shortened code of n = 204 (as used in DVB)
    'rs204':   {'SymbolWidth_g': 8, 'FieldPolynomial_g': 0x1D, 'CodewordSymbols_g': 204, 'DataSymbols_g': 188,
                'FirstRoot_g': 0, 'RootStep_g': 1, 'DualBasis_g': 0},
    # m = 4: RS(15,11) and RS(15,9) with b0 = 3, gamma = 2
    'rs15':    {'SymbolWidth_g': 4, 'FieldPolynomial_g': 0x3, 'CodewordSymbols_g': 15, 'DataSymbols_g': 11,
                'FirstRoot_g': 0, 'RootStep_g': 1, 'DualBasis_g': 0},
    'rs15g2':  {'SymbolWidth_g': 4, 'FieldPolynomial_g': 0x3, 'CodewordSymbols_g': 15, 'DataSymbols_g': 9,
                'FirstRoot_g': 3, 'RootStep_g': 2, 'DualBasis_g': 0},
    # Range boundaries m = 3 and m = 12, and m = 5 with a dual basis
    'rs7':     {'SymbolWidth_g': 3, 'FieldPolynomial_g': 0x3, 'CodewordSymbols_g': 7, 'DataSymbols_g': 3,
                'FirstRoot_g': 1, 'RootStep_g': 1, 'DualBasis_g': 0},
    'rs4095':  {'SymbolWidth_g': 12, 'FieldPolynomial_g': 0x53, 'CodewordSymbols_g': 4095, 'DataSymbols_g': 4087,
                'FirstRoot_g': 0, 'RootStep_g': 1, 'DualBasis_g': 0},
    'rs31':    {'SymbolWidth_g': 5, 'FieldPolynomial_g': 0x5, 'CodewordSymbols_g': 31, 'DataSymbols_g': 23,
                'FirstRoot_g': 1, 'RootStep_g': 3, 'DualBasis_g': 1},
}
# (code, interleaving depth, random stall)
RsConfigs_c = [('ccsds16', 1, False), ('ccsds16', 2, True), ('ccsds16', 5, False), ('ccsds16', 8, True),
               ('ccsds8', 1, True), ('ccsds8', 5, False), ('rs255b0', 1, False), ('rs255b1', 2, True),
               ('rs204', 1, True), ('rs15', 1, False), ('rs15', 2, True), ('rs15g2', 2, False),
               ('rs7', 1, True), ('rs4095', 1, False), ('rs31', 3, True)]

# ---------------------------------------------------------------------------------------------------
# Functionality
# ---------------------------------------------------------------------------------------------------

def add_configs(osh_tb):
    """
    Add all base testbench configurations to the VUnit Library
    :param osh_tb: Testbench library
    """

    ### osh_base_cc_... ###
    cc_tbs = ['osh_base_cc_simple_tb', 'osh_base_cc_status_tb', 'osh_base_cc_bits_tb', 'osh_base_cc_pulse_tb', 'osh_base_cc_reset_tb', 'osh_base_cc_handshake_tb']
    for tb_name in cc_tbs:
        tb = osh_tb.test_bench(tb_name)
        # Iterate through various clock combinations
        ratios = [(1, 1), (1, 3), (3, 1), (1, 20), (20, 1), (19, 20), (20, 19)]
        for N, D in ratios:
            # Simulate same clock only once
            if N == D and N != 1:
                continue
            named_config(tb, {'ClockRatio_N_g': N, 'ClockRatio_D_g': D})
        for Stages in [2, 4]:
            named_config(tb, {'SyncStages_g': Stages})
        # Triplicated synchronizer chains
        for N, D in [(1, 1), (1, 3), (3, 1), (19, 20)]:
            named_config(tb, {'ClockRatio_N_g': N, 'ClockRatio_D_g': D, 'Tmr_g': 'LOCAL'})
        named_config(tb, {'SyncStages_g': 4, 'Tmr_g': 'LOCAL'})

    ### osh_base_cc_bits / osh_base_cc_reset SEU ###
    # SEU testbenches are skipped for GHDL with the LLVM backend (see run.py)
    for tb_name in ['osh_base_cc_bits_seu_tb', 'osh_base_cc_reset_seu_tb']:
        for tb in osh_tb.get_test_benches(f'*{tb_name}', allow_empty=True):
            for N, D in [(1, 1), (3, 2), (2, 3), (1, 3), (3, 1)]:
                named_config(tb, {'ClockRatio_N_g': N, 'ClockRatio_D_g': D})

    ### osh_base_cc_handshake ###
    cc_handshake_tb = 'osh_base_cc_handshake_tb'
    tb = osh_tb.test_bench(cc_handshake_tb)
    for ReadyRst in [0, 1]:
        named_config(tb, {'ReadyRstState_g': ReadyRst})
    for RandomStall in [True, False]:
        named_config(tb, {'RandomStall_g': RandomStall})


    ### osh_base_cc_... sync ###
    scc_tbs = ['osh_base_cc_xn2n_tb', 'osh_base_cc_n2xn_tb']
    for tb_name in scc_tbs:
        tb = osh_tb.test_bench(tb_name)
        for R in [2, 3, 19]:
            named_config(tb, {'ClockRatio_g': R})
        named_config(tb, {'SyncStages_g': 4})
        for R in [2, 19]:
            named_config(tb, {'ClockRatio_g': R, 'Tmr_g': 'LOCAL'})

    ### osh_base_ram_... ###
    ram_tbs = ['osh_base_ram_sp_tb', 'osh_base_ram_tdp_tb', 'osh_base_ram_sdp_tb']
    for tb_name in ram_tbs:
        tb = osh_tb.test_bench(tb_name)
        for RamBehav in ['RBW', 'WBR']:
            named_config(tb, {'RamBehavior_g': RamBehav})
            if tb_name == "osh_base_ram_sdp_tb":
                for Async in [True, False]:
                    named_config(tb, {'RamBehavior_g': RamBehav, "IsAsync_g": Async})
        for ReadLatency in [1, 2]:
            named_config(tb, {"RdLatency_g": ReadLatency})
        for Width in [5, 32]:
            named_config(tb, {'Width_g': Width})
        for Be in [True, False]:
            named_config(tb, {'Width_g': 32, 'UseByteEnable_g' : Be})
        # Check no-init
        named_config(tb, {'InitFormat_g': 'NONE'})
        # Check non byte-width
        named_config(tb, {'InitFormat_g': 'HEX', 'Width_g': 7})
        # Check init, byte-enables play a role internally
        for Be in [True, False]:
            for Width in [8, 16]: 
                named_config(tb, {'InitFormat_g': 'HEX', 'Width_g': Width, 'UseByteEnable_g' : Be})
        # Reset style and local TMR (not offered by osh_base_ram_tdp)
        if tb_name == "osh_base_ram_sp_tb":
            reset_tmr_configs(tb, {'RdLatency_g': 2})
        if tb_name == "osh_base_ram_sdp_tb":
            for Async in [False, True]:
                reset_tmr_configs(tb, {'RdLatency_g': 2, 'IsAsync_g': Async})

    ### osh_base_ram_sp / osh_base_ram_sdp SEU ###
    for RdLatency in [1, 2]:
        seu_configs(osh_tb, 'osh_base_ram_sp_seu_tb', {'RdLatency_g': RdLatency})
    for Async in [False, True]:
        seu_configs(osh_tb, 'osh_base_ram_sdp_seu_tb', {'IsAsync_g': Async})

    ### osh_base_fifo_... non-packet ###
    fifo_tbs = ['osh_base_fifo_sync_tb', 'osh_base_fifo_async_tb']
    for tb_name in fifo_tbs:
        tb = osh_tb.test_bench(tb_name)
        for RamBehav in ['RBW', 'WBR']:
            named_config(tb, {'RamBehavior_g': RamBehav})
        for RstState in [0, 1]:
            named_config(tb, {'ReadyRstState_g': RstState})
        for Depth in [32, 128]:
            named_config(tb, {'Depth_g': Depth})
        if tb_name == "osh_base_fifo_sync_tb":
            Depth = 53 #For Sync FIFO, completely odd depths are allowed
            named_config(tb, {'Depth_g': Depth})
            reset_tmr_configs(tb)
        for AlmFull in [True, False]:
            for AlmEmpty in [True, False]:
                named_config(tb, {"AlmFullOn_g": AlmFull, "AlmEmptyOn_g": AlmEmpty})
        # For async FIFO, test different sync stagecounts
        if tb_name == "osh_base_fifo_async_tb":
            for Stages in [2, 4]:
                named_config(tb, {"SyncStages_g": Stages})
                named_config(tb, {"SyncStages_g": Stages, "Tmr_g": "LOCAL"})
            for Opt in ["SPEED", "LATENCY"]:
                named_config(tb, {"Optimization_g": Opt})

    ### osh_base_fifo_sync SEU ###
    seu_configs(osh_tb, 'osh_base_fifo_sync_seu_tb')

    ### osh_base_wconv_xn2n ###
    wconv_xn2n_tb = 'osh_base_wconv_xn2n_tb'
    tb = osh_tb.test_bench(wconv_xn2n_tb)
    for Ratio in [1, 2, 3]:
        named_config(tb, {'WidthRatio_g': Ratio})

    ### osh_base_wconv_n2xn ###
    wconv_n2xn_tb = 'osh_base_wconv_n2xn_tb'
    tb = osh_tb.test_bench(wconv_n2xn_tb)
    for Ratio in [1, 2, 3]:
        named_config(tb, {'WidthRatio_g': Ratio})

    ### osh_base_wconv_n2m ###
    wconv_n2m_tb = 'osh_base_wconv_n2m_tb'
    tb = osh_tb.test_bench(wconv_n2m_tb)
    for Ratio in [(8, 8), (16, 24), (24, 16), (18, 27), (27, 18)]:
        named_config(tb, {'InWidth_g': Ratio[0], 'OutWidth_g': Ratio[1]})
    wconv_n2m_78_tb = 'osh_base_wconv_n2m_78_tb'
    tb = osh_tb.test_bench(wconv_n2m_78_tb)
    for Direction in ["up", "down"]:
        named_config(tb, {'Direction_g': Direction})
    wconv_n2m_be_tb = 'osh_base_wconv_n2m_be_tb'
    tb = osh_tb.test_bench(wconv_n2m_be_tb)
    for Ratio in [(16, 24), (24, 16), (32, 8), (8, 32), (32, 32), (128, 8)]:
        named_config(tb, {'InWidth_g': Ratio[0], 'OutWidth_g': Ratio[1]})

    ### osh_base_chunker ###
    chunker_tb = 'osh_base_chunker_tb'
    tb = osh_tb.test_bench(chunker_tb)
    for Width in [8, 32]:
        for ChunkBeats in [1, 3, 16]:
            for RandomStall in [False, True]:
                named_config(tb, {'Width_g': Width, 'ChunkBeats_g': ChunkBeats, 'RandomStall_g': RandomStall})
    named_config(tb, {'Width_g': 12, 'ChunkBeats_g': 4, 'RandomStall_g': True})
    named_config(tb, {'Width_g': 128, 'ChunkBeats_g': 2, 'RandomStall_g': True})

    ### osh_base_stream_join ###
    stream_join_tb = 'osh_base_stream_join_tb'
    tb = osh_tb.test_bench(stream_join_tb)
    # One byte lane, a lane count that is not a power of two, and up to the largest width
    for Width in [8, 24, 32, 64, 512, 1024]:
        named_config(tb, {'Width_g': Width})

    ### osh_base_stream_split ###
    stream_split_tb = 'osh_base_stream_split_tb'
    tb = osh_tb.test_bench(stream_split_tb)
    for Width in [8, 24, 32, 64, 512, 1024]:
        named_config(tb, {'Width_g': Width})
    # Smallest segment size, segments shorter than a beat, the largest segment size of a 26-bit length field
    for Width, MaxSegSize in [(32, 1), (32, 5), (64, 2**26-1), (1024, 2**26-1)]:
        named_config(tb, {'Width_g': Width, 'MaxSegSize_g': MaxSegSize})

    ### osh_base_pl_stage ###
    pl_tb = 'osh_base_pl_stage_tb'
    tb = osh_tb.test_bench(pl_tb)
    for Stages in [0, 1, 5]:
        for UseReady in [True, False]:
            RandomStall = True
            named_config(tb, {'Stages_g': Stages, 'UseReady_g': UseReady, 'RandomStall_g': RandomStall})
    for UseReady in [True, False]:
        reset_tmr_configs(tb, {'Stages_g': 2, 'UseReady_g': UseReady, 'RandomStall_g': True})

    ### osh_base_pl_stage SEU ###
    for UseReady in [True, False]:
        seu_configs(osh_tb, 'osh_base_pl_stage_seu_tb', {'UseReady_g': UseReady})

    ### osh_base_delay ###
    delay_tb = 'osh_base_delay_tb'
    tb = osh_tb.test_bench(delay_tb)
    BramThreshold = 16
    # Test AUTO
    Resource = "AUTO"
    RandomStall = True
    for Delay in [0, 1, 2, 3, 8, 30, 32]:
        named_config(tb, {'Delay_g': Delay, 'Resource_g': Resource, 'RandomStall_g': RandomStall})
    # Test BRAM
    Resource = "BRAM"
    for Delay in [3, 30, 32]:
        for RamBehav in ["RBW", "WBR"]:
            named_config(tb, {'Delay_g': Delay, 'Resource_g': Resource, 'RandomStall_g': RandomStall,
                                'RamBehavior_g': RamBehav})
    # Test SRL
    Resource = "SRL"
    for Delay in [1, 2, 3, 30, 32]:
        named_config(tb, {'Delay_g': Delay, 'Resource_g': Resource, 'RandomStall_g': RandomStall})
    # Test State Reset
    RstState = True
    for Resource in ["BRAM", "SRL"]:
        for RstState in [True, False]:
            for Delay in [3, 32]:
                named_config(tb, {'Delay_g': Delay, 'Resource_g': Resource, 'RandomStall_g': RandomStall,
                                    'RstState_g': RstState})

    ### osh_base_delay_cfg ###
    delay_cfg_tb = 'osh_base_delay_cfg_tb'
    tb = osh_tb.test_bench(delay_cfg_tb)
    for SupportZero in [True, False]:
        for RamBehav in ["RBW", "WBR"]:
            # Random-Stall is sufficient (non-random is only used for debugging purposes)
            RandomStall = True
            named_config(tb, {'SupportZero_g': SupportZero, 'RandomStall_g': RandomStall, 'RamBehavior_g': RamBehav})
    for MaxDelay in [20, 256]:
        # Random-Stall is sufficient (non-random is only used for debugging purposes)
        RandomStall = True
        named_config(tb, {'MaxDelay_g': MaxDelay, 'RandomStall_g': RandomStall})       


    ### osh_base_dyn_sft ###
    dyn_sft_tb = 'osh_base_dyn_sft_tb'
    tb = osh_tb.test_bench(dyn_sft_tb)
    for Direction in ["LEFT", "RIGHT"]:
        for BitsPerStage in [1,4,7]:
            for MaxShift in [1, 10, 16]:
                for SignExt in [True, False]:
                    #Sign extension only for right shift
                    if Direction == "LEFT" and SignExt:
                        continue
                    #Add case
                    named_config(tb, {'Direction_g': Direction, 'SelBitsPerStage_g': BitsPerStage,
                                        'MaxShift_g': MaxShift, 'SignExtend_g': SignExt})

    ### osh_base_arb_prio ###
    arb_prio_tb = 'osh_base_arb_prio_tb'
    tb = osh_tb.test_bench(arb_prio_tb)
    for Latency in [0, 1, 3]:
        named_config(tb, {'Latency_g': Latency})
    reset_tmr_configs(tb, {'Latency_g': 2})

    ### osh_base_arb_prio SEU ###
    for Latency in [1, 3]:
        seu_configs(osh_tb, 'osh_base_arb_prio_seu_tb', {'Latency_g': Latency})

    ### osh_base_arb_rr ###
    arb_rr_tb = 'osh_base_arb_rr_tb'
    #Only one config required, hence no "add_config" looping

    ### osh_base_arb_wrr###
    arb_wrr_tb = 'osh_base_arb_wrr_tb'
    tb = osh_tb.test_bench(arb_wrr_tb)
    for RandomStall in [False, True]:
        for Latency in [0, 1]:
            named_config(tb, {'Latency_g' : Latency, 'RandomStall_g' : RandomStall})

    ### osh_base_strobe_gen ###
    strobe_gen_tb = 'osh_base_strobe_gen_tb'
    tb = osh_tb.test_bench(strobe_gen_tb)
    for Freq in ["10.0e6", "13.2e6"]:
        for FMode in [False, True]:
            named_config(tb, {'FreqStrobeHz_g': Freq, 'FractionalMode_g' : FMode})
    for FMode in [False, True]:
        reset_tmr_configs(tb, {'FreqStrobeHz_g': "13.2e6", 'FractionalMode_g' : FMode})

    ### osh_base_strobe_gen SEU ###
    seu_configs(osh_tb, 'osh_base_strobe_gen_seu_tb')

    ### osh_base_strobe_div ###
    strobe_div_tbs = ['osh_base_strobe_div_tb', 'osh_base_strobe_div_backpressonly_tb']
    for tb_name in strobe_div_tbs:
        tb = osh_tb.test_bench(tb_name)
        for Latency in [0, 1]:
            named_config(tb, {'Latency_g': Latency})
    tb = osh_tb.test_bench('osh_base_strobe_div_tb')
    for Latency in [0, 1]:
        reset_tmr_configs(tb, {'Latency_g': Latency})

    ### osh_base_strobe_div SEU ###
    for Latency in [0, 1]:
        seu_configs(osh_tb, 'osh_base_strobe_div_seu_tb', {'Latency_g': Latency})
    strobe_div_fixratio_tb ='osh_base_strobe_div_fixratio_tb'
    tb = osh_tb.test_bench(strobe_div_fixratio_tb)
    for Latency in [0, 1]:
        for Ratio in [3, 4, 5, 6]:
            named_config(tb, {'Latency_g': Latency, 'Ratio_g' : Ratio})

    ### osh_base_prbs ###
    prbs_tbs = ['osh_base_prbs4_tb']
    for tb_name in prbs_tbs:
        tb = osh_tb.test_bench(tb_name)
        for BitsPerSymbol in [1, 2, 3, 4, 6]:
            named_config(tb, {'BitsPerSymbol_g': BitsPerSymbol})

    ### osh_base_reset_gen ###
    reset_gen_tb = 'osh_base_reset_gen_tb'
    tb = osh_tb.test_bench(reset_gen_tb)
    for Cycles in [3, 5, 50, 64]:
        named_config(tb, {'RstPulseCycles_g': Cycles})
    for Cycles in [3, 5]:
        for Polarity in [0, 1]:
            for AsyncOutput in [True, False]:
                named_config(tb, {'RstPulseCycles_g': Cycles, 'RstInPolarity_g': Polarity, 'AsyncResetOutput_g': AsyncOutput})
    # Triplicated synchronizer chains
    for Cycles in [3, 5]:
        for AsyncOutput in [True, False]:
            named_config(tb, {'RstPulseCycles_g': Cycles, 'AsyncResetOutput_g': AsyncOutput, 'Tmr_g': 'LOCAL'})

    ### osh_base_reset_gen SEU ###
    # SEU testbenches are skipped for GHDL with the LLVM backend (see run.py)
    for tb in osh_tb.get_test_benches('*osh_base_reset_gen_seu_tb', allow_empty=True):
        for AsyncOutput in [True, False]:
            named_config(tb, {'AsyncResetOutput_g': AsyncOutput})

    ### osh_base_fifo_packet ###
    fifo_packet_tb = 'osh_base_fifo_packet_tb'
    fifo_packet_tb_hs = 'osh_base_fifo_packet_hs_tb'
    tb = osh_tb.test_bench(fifo_packet_tb)
    tb_hs = osh_tb.test_bench(fifo_packet_tb_hs)
    #Choose settings for short runtime
    for FeatureSet in ["FULL", "DROP_ONLY", "DROP_SKIP_ONLY"]:
        for Optimization in ["THROUGHPUT", "SPEED"]:
            # Combination FULL/THROUGHPUT is not allowed
            if FeatureSet == "FULL" and Optimization == "THROUGHPUT":
                continue    
            named_config(tb, {'RandomPackets_g': 10, 'RandomStall_g': True, 'FeatureSet_g' : FeatureSet, 'Optimization_g' : Optimization})
            named_config(tb, {'RandomPackets_g': 10, 'RandomStall_g': False, 'FeatureSet_g' : FeatureSet, 'Optimization_g' : Optimization, 'UsePacketSize_g': True}) #Some checks require non-random stall
            named_config(tb, {'RandomPackets_g': 10, 'RandomStall_g': False, 'FeatureSet_g' : FeatureSet, 'Optimization_g' : Optimization, 'UsePacketSize_g': False}) #Packets limited by Depth_g only
            named_config(tb_hs, {'FeatureSet_g' : FeatureSet, 'Optimization_g' : Optimization})

    fifo_packet_tb_perf = 'osh_base_fifo_packet_perf_tb'
    tb_perf = osh_tb.test_bench(fifo_packet_tb_perf)
    for FeatureSet in ["DROP_ONLY", "DROP_SKIP_ONLY"]: #FULL is not supporting back to back packets
        for MaxPackets in [2, 8]:
            named_config(tb_perf, {'MaxPackets_g': MaxPackets, 'Depth_g': 32, 'MaxPacketSize_g': 16, 'FeatureSet_g': FeatureSet}) # maximum throughput only when MaxPacketSize_g = Depth_g / 2
            named_config(tb_perf, {'MaxPackets_g': MaxPackets, 'Depth_g': 32, 'MaxPacketSize_g': -1, 'FeatureSet_g': FeatureSet})

    ### osh_base_cam ###
    cam_tb = 'osh_base_cam_tb'
    tb = osh_tb.test_bench(cam_tb)
    #Content smaller or bitter than RAM AddrBits
    named_config(tb, {'ContentWidth_g': 10, 'RamBlockDepth_g': 512})
    named_config(tb, {'ContentWidth_g': 10, 'RamBlockDepth_g': 4096})
    #Test different RAM configs
    named_config(tb, {'RamBlockDepth_g': 512})
    named_config(tb, {'RamBlockDepth_g': 64})
    #Read/Write Interleaving
    for ReadPriority in [False, True]:
        for StrictOrdering in [False, True]:
            for RamBehav in ["RBW", "WBR"]:
                named_config(tb, {'ReadPriority_g': ReadPriority, 'StrictOrdering_g': StrictOrdering, 'RamBehavior_g' : RamBehav})
    #Latency / Throughput / Balacned configs
    named_config(tb, {'RegisterInput_g': True, 'RegisterMatch_g': True, 'FirstBitDecLatency_g': 2, 'Addresses_g': 128})
    named_config(tb, {'RegisterInput_g': False, 'RegisterMatch_g': False, 'FirstBitDecLatency_g': 0})
    named_config(tb, {'RegisterInput_g': True, 'RegisterMatch_g': False, 'FirstBitDecLatency_g': 1})
    #Omit AddrOut
    named_config(tb, {'UseAddrOut_g': True})
    named_config(tb, {'UseAddrOut_g': False})
    #Clear after reset with different input latency configs
    for ClearAfterReset in [False, True]:
        for InReg in [False, True]:
            named_config(tb, {'ClearAfterReset_g': ClearAfterReset, 'RegisterInput_g': InReg})

    ### osh_base_decode_firstbit ###
    decode_firstbit_tb = 'osh_base_decode_firstbit_tb'
    tb = osh_tb.test_bench(decode_firstbit_tb)
    for InReg in [True, False]:
        for OutReg in [True, False]:
            for PlRegs in [0, 2]:
                named_config(tb, {'InWidth_g': 64, 'InReg_g': InReg, 'OutReg_g': OutReg, 'PlRegs_g': PlRegs})
    for InWidth in [512, 783]:
        for PlRegs in [0, 2]:
            named_config(tb, {'InWidth_g': InWidth, 'PlRegs_g': PlRegs})

    ### osh_base_crc ###
    crc_tb = 'osh_base_crc_tb'
    tb = osh_tb.test_bench(crc_tb)
    for CrcWidth in [5, 8, 16]:
        for DataWidth in [5, 8, 16]:
            named_config(tb, {'CrcWidth_g': CrcWidth, 'DataWidth_g': DataWidth})
    for BitOrder in ["MSB_FIRST", "LSB_FIRST"]:
        named_config(tb, {'CrcWidth_g': 8, 'DataWidth_g': 5, 'BitOrder_g': BitOrder})
    for DataWidth in [8, 16]:
        for BitOrder in ["MSB_FIRST", "LSB_FIRST"]:
            for ByteOrder in ["MSB_FIRST", "LSB_FIRST", "NONE"]:
                named_config(tb, {'CrcWidth_g': 8, 'DataWidth_g': DataWidth, 'BitOrder_g': BitOrder, 'ByteOrder_g': ByteOrder})
    for BitFlip in [True, False]:
        for InvertOutput in [True, False]:
            named_config(tb, {'BitflipOutput_g': BitFlip, 'InvertOutput_g' : InvertOutput})
    reset_tmr_configs(tb, {'CrcWidth_g': 16, 'DataWidth_g': 8})

    ### osh_base_crc SEU ###
    seu_configs(osh_tb, 'osh_base_crc_seu_tb')

    # Test Be feature
    crc_tb = 'osh_base_crc_be_tb'
    tb = osh_tb.test_bench(crc_tb)
    for ByteOrder in ["MSB_FIRST", "LSB_FIRST"]:
        for RandomStall in [True, False]:
            CrcNames = ["CRC-8/DVB-S2", "CRC-16/DECT-X", "CRC-32/ISO-HDLC"]
            for Crc in CrcNames:
                for DataWidth in [16, 24, 32]:
                    generics = {
                        'ByteOrder_g'   : ByteOrder,
                        'RandomStall_g' : RandomStall,
                        'CrcName_g'     : Crc,
                        'DataWidth_g'   : DataWidth
                    }
                    named_config(tb, generics)

    ### osh_base_pkg_crc ###
    pkg_crc_tb = 'osh_base_pkg_crc_tb'
    tb = osh_tb.test_bench(pkg_crc_tb)
    CrcNames = [
        "Crc8_Autosar_c",
        "Crc8_Bluetooth_c",
        "Crc8_Cdma2000_c",
        "Crc8_Darc_c",
        "Crc8_DvbS2_c",
        "Crc8_GsmA_c",
        "Crc8_GsmB_c",
        "Crc8_Hitag_c",
        "Crc8_I4321_c",
        "Crc8_ICode_c",
        "Crc8_Lte_c",
        "Crc8_MaximDow_c",
        "Crc8_MifareMad_c",
        "Crc8_Nrsc5_c",
        "Crc8_Opensafety_c",
        "Crc8_Rohc_c",
        "Crc8_SaeJ1850_c",
        "Crc8_Smbus_c",
        "Crc8_Tech3250_c",
        "Crc8_Wcdma_c",
        "Crc16_Arc_c",
        "Crc16_Cdma2000_c",
        "Crc16_Cms_c",
        "Crc16_Dds110_c",
        "Crc16_DectR_c",
        "Crc16_DectX_c",
        "Crc16_Dnp_c",
        "Crc16_En13757_c",
        "Crc16_Genibus_c",
        "Crc16_Gsm_c",
        "Crc16_Ibm3740_c",
        "Crc16_IbmSdlc_c",
        "Crc16_IsoIec144433A_c",
        "Crc16_Lj1200_c",
        "Crc16_M17_c",
        "Crc16_MaximDow_c",
        "Crc16_Mcrf4xx_c",
        "Crc16_Modbus_c",
        "Crc16_Nrsc5_c",
        "Crc16_OpensafetyA_c",
        "Crc16_OpensafetyB_c",
        "Crc16_Profibus_c",
        "Crc16_Riello_c",
        "Crc16_SpiFujitsu_c",
        "Crc16_T10Dif_c",
        "Crc16_Teledisk_c",
        "Crc16_Tms37157_c",
        "Crc16_Umts_c",
        "Crc16_Usb_c",
        "Crc16_Xmodem_c",
        "Crc32_Aixm_c",
        "Crc32_Autosar_c",
        "Crc32_Base91D_c",
        "Crc32_Bzip2_c",
        "Crc32_CdRomEdc_c",
        "Crc32_Cksum_c",
        "Crc32_Iscsi_c",
        "Crc32_IsoHdlc_c",
        "Crc32_Jamcrc_c",
        "Crc32_Mef_c",
        "Crc32_Mpeg2_c",
        "Crc32_Xfer_c",
    ]
    for CrcName in CrcNames:
        named_config(tb, {"CrcName_g" : CrcName})

    ### osh_base_crc_append ###
    crc_append_tb = 'osh_base_crc_append_tb'
    tb = osh_tb.test_bench(crc_append_tb)  
    for DataWidth, CrcWidth in [(8, 8), (16, 8), (16, 16)]:
        named_config(tb, {'CrcWidth_g': CrcWidth, 'DataWidth_g': DataWidth})

    ### osh_base_crc_check ###
    crc_check_tb = 'osh_base_crc_check_tb'
    tb = osh_tb.test_bench(crc_check_tb)  
    for DataWidth, CrcWidth in [(8, 8), (16, 8), (16, 16)]:
        named_config(tb, {'CrcWidth_g': CrcWidth, 'DataWidth_g': DataWidth})
    for Mode in ["DROP", "FLAG"]:
        named_config(tb, {'Mode_g': Mode})

    ### osh_base_crc_append + osh_base_crc_check ###
    crc_append_check_tb = 'osh_base_crc_append_check_tb'
    tb = osh_tb.test_bench(crc_append_check_tb)  
    for Mode in ["DROP", "FLAG"]:
        named_config(tb, {'CheckMode_g': Mode})

    ### osh_base_rate_limit ###
    rate_limit_tb = 'osh_base_rate_limit_tb'
    tb = osh_tb.test_bench(rate_limit_tb)
    tb_configs = {'RegisterReady_g': True,
                  'RandomStall_g': False,
                  'Width_g': 16}
    # Test different Period/MaxSamples combinations
    for Period, MaxSamples in [(5, 5), (5, 3), (5, 1), (1, 1)]:
        for Mode in ["SMOOTH", "BLOCK"]:
            named_config(tb,tb_configs | {'Mode_g': Mode, 'Period_g': Period, 'MaxSamples_g': MaxSamples, 'RandomStall_g': True})
            named_config(tb,tb_configs | {'Mode_g': Mode, 'Period_g': Period, 'MaxSamples_g': MaxSamples, 'RandomStall_g': False})
    # Test a different value for static settings
    named_config(tb,tb_configs | {'RegisterReady_g': False, 'Width_g': 8, 'RuntimeCfg_g' : False, 'Mode_g' : "SMOOTH"})
    named_config(tb,tb_configs | {'RegisterReady_g': False, 'Width_g': 8, 'RuntimeCfg_g' : False, 'Mode_g' : "BLOCK"})


    ### osh_base_rs_encode ###
    tb = osh_tb.test_bench('osh_base_rs_encode_tb')
    cosim = load_cosim('osh_base_rs_encode')
    # NVC collects garbage only when the heap is full: a small heap bounds the memory of the many GF temporaries
    tb.set_sim_option('nvc.heap_size', '256M')
    for code, depth, stall in RsConfigs_c:
        named_config(tb, RsCodes_c[code] | {'InterleaveDepth_g': depth, 'RandomStall_g': stall}, pre_config=cosim,
                     short_name=f'{code}-I={depth}-Stall={stall}')

    ### osh_base_rs_decode ###
    tb = osh_tb.test_bench('osh_base_rs_decode_tb')
    cosim = load_cosim('osh_base_rs_decode')
    # NVC collects garbage only when the heap is full: a small heap bounds the memory of the many GF temporaries
    tb.set_sim_option('nvc.heap_size', '256M')
    for code, depth, stall in RsConfigs_c:
        named_config(tb, RsCodes_c[code] | {'InterleaveDepth_g': depth, 'RandomStall_g': stall}, pre_config=cosim,
                     short_name=f'{code}-I={depth}-Stall={stall}')
    # Output of the check symbols
    for code, depth, stall in [('ccsds16', 5, True), ('rs15', 2, False)]:
        named_config(tb, RsCodes_c[code] | {'InterleaveDepth_g': depth, 'RandomStall_g': stall,
                                            'OutputParity_g': True}, pre_config=cosim,
                     short_name=f'{code}-I={depth}-Stall={stall}-OutputParity')

    ### osh_base_latency_comp ###
    latency_comp_tb = 'osh_base_latency_comp_tb'
    tb = osh_tb.test_bench(latency_comp_tb)  
    for Mode in ["DYNAMIC", "FIXED_CYCLES"]:
        for Latency in [2, 5]:
            named_config(tb, {'Latency_g': Latency, 'Mode_g': Mode})

    latency_comp_tb = 'osh_base_latency_comp_lolevel_tb'
    tb = osh_tb.test_bench(latency_comp_tb)  
    for Mode in ["DYNAMIC", "FIXED_CYCLES"]:
        for Latency in [2, 5]:
            named_config(tb, {'Latency_g': Latency, 'Mode_g': Mode})

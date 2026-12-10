# ---------------------------------------------------------------------------------------------------
# Copyright (c) 2026 by Julian Schneider
# All rights reserved.
# Authors: Julian Schneider
# ---------------------------------------------------------------------------------------------------

# ---------------------------------------------------------------------------------------------------
# Imports
# ---------------------------------------------------------------------------------------------------
from .utils import named_config, reset_tmr_configs, seu_configs

# ---------------------------------------------------------------------------------------------------
# Functionality
# ---------------------------------------------------------------------------------------------------

def add_configs(olo_tb):
    """
    Add all fault-tolerant testbench configurations to the VUnit Library
    :param olo_tb: Testbench library
    """

    # Width sweep: two powers of two and one non-power-of-two to exercise the SECDED math
    # at an "odd" width.
    Widths = [8, 13, 32]

    ### olo_ft_ecc_encode ###
    tb = olo_tb.test_bench('olo_ft_ecc_encode_tb')
    for Width in Widths:
        named_config(tb, {'Width_g': Width})
    for Pipeline in [0, 1]:
        named_config(tb, {'Pipeline_g': Pipeline})
    # Backpressure coverage: exercise the codec's UseReady_g=true shadow-register path with
    # randomized stalls on both ends. Sweeps Pipeline_g so both the pass-through (Pipeline_g=0)
    # and the registered (Pipeline_g=1) configurations are stressed.
    for Pipeline in [0, 1]:
        named_config(tb, {'Stalling_g': True, 'Pipeline_g': Pipeline})
    reset_tmr_configs(tb, {'Stalling_g': True, 'Pipeline_g': 1})

    ### olo_ft_ecc_decode ###
    tb = olo_tb.test_bench('olo_ft_ecc_decode_tb')
    for Width in Widths:
        named_config(tb, {'Width_g': Width})
    for Pipeline in [0, 1, 2]:
        named_config(tb, {'Pipeline_g': Pipeline})
    # Backpressure coverage: exercise the codec's UseReady_g=true shadow-register path with
    # randomized stalls on both ends. Pipeline_g=2 in particular places back-to-back beats
    # in the syndrome stage and the correction stage simultaneously, which is the most
    # demanding configuration for the distributed pipeline.
    for Pipeline in [0, 1, 2]:
        named_config(tb, {'Stalling_g': True, 'Pipeline_g': Pipeline})
    reset_tmr_configs(tb, {'Stalling_g': True, 'Pipeline_g': 2})

    ### olo_ft_private_scrubber ###
    # Unit test benches for the private scrubber engine (behavioral RAM model, direct port
    # control), split into a free-running and a paced test bench: the pacer is selected by a
    # generic, and one configuration carries one generic set for all cases of a test bench, so the
    # two activity patterns cannot share a single test bench. Pacer timing uses integer generics
    # (GHDL cannot override real generics on the command line; the TB converts them to the real
    # ScrubClkHz_g / ScrubPeriod_g at the generic map).
    tb = olo_tb.test_bench('olo_ft_private_scrubber_tb')
    for Latency in [1, 2, 3]:
        for SinglePort in [False, True]:
            named_config(tb, {'TotalReadLatency_g': Latency, 'SinglePortRam_g': SinglePort})
    reset_tmr_configs(tb, {'TotalReadLatency_g': 2, 'SinglePortRam_g': True})

    ### olo_ft_private_scrubber_paced ###
    tb = olo_tb.test_bench('olo_ft_private_scrubber_paced_tb')
    for Latency, SinglePort in [(1, False), (3, False), (1, True)]:
        named_config(tb, {'TotalReadLatency_g': Latency, 'SinglePortRam_g': SinglePort,
                          'ScrubClkHz_g': 10000, 'ScrubPeriodMs_g': 15})

    ### olo_ft_ram_sp ###
    tb = olo_tb.test_bench('olo_ft_ram_sp_tb')
    for RamBehav in ['RBW', 'WBR']:
        named_config(tb, {'RamBehavior_g': RamBehav})
    for ReadLatency in [1, 2]:
        named_config(tb, {'RamRdLatency_g': ReadLatency})
    for Width in Widths:
        named_config(tb, {'Width_g': Width})
    for EccPipeline in [0, 1, 2]:
        named_config(tb, {'EccPipeline_g': EccPipeline})
    reset_tmr_configs(tb, {'RamRdLatency_g': 2, 'EccPipeline_g': 1})

    ### olo_ft_ram_sp_scrub ###
    tb = olo_tb.test_bench('olo_ft_ram_sp_scrub_tb')
    for RamBehav in ['RBW', 'WBR']:
        named_config(tb, {'RamBehavior_g': RamBehav})
    for RamRdLatency in [1, 2]:
        for EccPipeline in [0, 1, 2]:
            named_config(tb, {'RamRdLatency_g': RamRdLatency,
                              'EccPipeline_g': EccPipeline})
    for Width in Widths:
        named_config(tb, {'Width_g': Width})
    reset_tmr_configs(tb, {'RamRdLatency_g': 1, 'EccPipeline_g': 2})

    ### olo_ft_ram_sp_scrub SEU (local TMR) ###
    seu_configs(olo_tb, 'olo_ft_ram_sp_scrub_seu_tb')

    ### olo_ft_ram_sdp ###
    tb = olo_tb.test_bench('olo_ft_ram_sdp_tb')
    for RamBehav in ['RBW', 'WBR']:
        for Async in [True, False]:
            named_config(tb, {'RamBehavior_g': RamBehav, 'IsAsync_g': Async})
    for ReadLatency in [1, 2]:
        named_config(tb, {'RamRdLatency_g': ReadLatency})
    for Width in Widths:
        named_config(tb, {'Width_g': Width})
    for EccPipeline in [0, 1, 2]:
        named_config(tb, {'EccPipeline_g': EccPipeline})

    ### olo_ft_ram_sdp_scrub ###
    tb = olo_tb.test_bench('olo_ft_ram_sdp_scrub_tb')
    for RamBehav in ['RBW', 'WBR']:
        named_config(tb, {'RamBehavior_g': RamBehav})
    for RamRdLatency in [1, 2]:
        for EccPipeline in [0, 1, 2]:
            named_config(tb, {'RamRdLatency_g': RamRdLatency,
                              'EccPipeline_g': EccPipeline})
    for Width in Widths:
        named_config(tb, {'Width_g': Width})

    ### olo_ft_ram_tdp ###
    tb = olo_tb.test_bench('olo_ft_ram_tdp_tb')
    for RamBehav in ['RBW', 'WBR']:
        named_config(tb, {'RamBehavior_g': RamBehav})
    for ReadLatency in [1, 2]:
        named_config(tb, {'RamRdLatency_g': ReadLatency})
    for Width in Widths:
        named_config(tb, {'Width_g': Width})
    for EccPipeline in [0, 1, 2]:
        named_config(tb, {'EccPipeline_g': EccPipeline})

    ### olo_ft_fifo_sync ###
    tb = olo_tb.test_bench('olo_ft_fifo_sync_tb')
    for Width in Widths:
        named_config(tb, {'Width_g': Width})
    # Coverage knobs of the base FIFO test bench
    for RamBehav in ['RBW', 'WBR']:
        named_config(tb, {'RamBehavior_g': RamBehav})
    for RstState in [0, 1]:
        named_config(tb, {'ReadyRstState_g': RstState})
    for Depth in [31, 53, 128]:
        named_config(tb, {'Depth_g': Depth})
    reset_tmr_configs(tb)

    ### olo_ft_fifo_sync SEU (local TMR) ###
    seu_configs(olo_tb, 'olo_ft_fifo_sync_seu_tb')
    for AlmFull in [True, False]:
        for AlmEmpty in [True, False]:
            named_config(tb, {'AlmFullOn_g': AlmFull, 'AlmEmptyOn_g': AlmEmpty})

    ### olo_ft_fifo_async ###
    tb = olo_tb.test_bench('olo_ft_fifo_async_tb')
    for Width in Widths:
        named_config(tb, {'Width_g': Width})
    for Opt in ['SPEED', 'LATENCY']:
        named_config(tb, {'Optimization_g': Opt})
        named_config(tb, {'Optimization_g': Opt, 'SyncTmr_g': True})

    ### olo_ft_fifo_packet ###
    tb = olo_tb.test_bench('olo_ft_fifo_packet_tb')
    for Width in Widths:
        named_config(tb, {'Width_g': Width})
    # DROP_ONLY is rejected by the entity (In_Last would be stored in RAM outside the ECC codeword)
    for FeatureSet in ['FULL', 'DROP_SKIP_ONLY']:
        named_config(tb, {'FeatureSet_g': FeatureSet})

    ### olo_ft_private_fifo_stream ###
    tb = olo_tb.test_bench('olo_ft_private_fifo_stream_tb')
    for Width in Widths:
        for EccPipeline in [0, 1, 2]:
            named_config(tb, {'Width_g': Width, 'EccPipeline_g': EccPipeline})
    # Smallest depths with the full decoder pipeline, the other RAM behavior
    for Depth in [2, 5]:
        named_config(tb, {'Depth_g': Depth, 'EccPipeline_g': 2})
    named_config(tb, {'RamBehavior_g': 'WBR', 'EccPipeline_g': 1})

    ### olo_ft_axi_master_simple ###
    tb = olo_tb.test_bench('olo_ft_axi_master_simple_tb')
    for Width in [16, 32]:
        named_config(tb, {'AxiDataWidth_g': Width})
    for EccPipeline in [1, 2]:
        named_config(tb, {'EccPipeline_g': EccPipeline})
    # Internal FIFOs of one burst (the smallest depth) and of four bursts, the latter with four open transactions
    # so that all four bursts can be requested
    named_config(tb, {'IntFifoDepth_g': 16})
    named_config(tb, {'IntFifoDepth_g': 64, 'AxiMaxOpenTransactions_g': 4})
    # Longer bursts (the 4 KB beat counter of the wrapped master is simulated in the axi area: the wrapped master's
    # FIFO RAM of 2 * AxiMaxBeats_g wide words exceeds the default GHDL stack limit for 512 and 1024 bits)
    named_config(tb, {'AxiDataWidth_g': 64, 'AxiMaxBeats_g': 64})
    named_config(tb, {'ImplRead_g': False})
    named_config(tb, {'ImplWrite_g': False})

    ### olo_ft_axi_master_full ###
    tb = olo_tb.test_bench('olo_ft_axi_master_full_tb')
    for Width in [16, 32]:
        named_config(tb, {'AxiDataWidth_g': Width})
    for EccPipeline in [1, 2]:
        named_config(tb, {'EccPipeline_g': EccPipeline})
    # Internal FIFOs of one burst (the smallest depth) and of four bursts, the latter with four open transactions
    # so that all four bursts can be requested
    named_config(tb, {'IntFifoDepth_g': 16})
    named_config(tb, {'IntFifoDepth_g': 64, 'AxiMaxOpenTransactions_g': 4})
    # Longer bursts (the 4 KB beat counter of the wrapped master is simulated in the axi area: the wrapped master's
    # FIFO RAM of 2 * AxiMaxBeats_g wide words exceeds the default GHDL stack limit for 512 and 1024 bits)
    named_config(tb, {'AxiDataWidth_g': 64, 'AxiMaxBeats_g': 64})
    named_config(tb, {'ImplRead_g': False})
    named_config(tb, {'ImplWrite_g': False})

    ### olo_ft_delay ###
    tb = olo_tb.test_bench('olo_ft_delay_tb')
    for Width in Widths:
        named_config(tb, {'Width_g': Width})
    # Delay sweep: wire-through, output-register-only, SRL taps and (via the default
    # BramThreshold_g of 128) the BRAM implementation
    for Delay in [0, 1, 2, 3, 130]:
        named_config(tb, {'Delay_g': Delay})
    # Explicit resource selection
    named_config(tb, {'Delay_g': 8, 'Resource_g': 'BRAM'})
    named_config(tb, {'Delay_g': 8, 'Resource_g': 'SRL'})
    named_config(tb, {'RstState_g': False})
    # Registered decode output (sample-compensated)
    named_config(tb, {'EccPipeline_g': 1})
    named_config(tb, {'EccPipeline_g': 1, 'Delay_g': 1})
    named_config(tb, {'EccPipeline_g': 1, 'Delay_g': 130})

    ### olo_ft_delay_cfg ###
    tb = olo_tb.test_bench('olo_ft_delay_cfg_tb')
    for Width in Widths:
        named_config(tb, {'Width_g': Width})
    # SRL-only (MaxDelay_g <= 3) and large-RAM configurations
    for MaxDelay in [3, 256]:
        named_config(tb, {'MaxDelay_g': MaxDelay})
    named_config(tb, {'SupportZero_g': True})
    named_config(tb, {'RstState_g': False})
    # Registered decode output (dynamic sample compensation)
    named_config(tb, {'EccPipeline_g': 1})
    named_config(tb, {'EccPipeline_g': 1, 'SupportZero_g': True})
    named_config(tb, {'EccPipeline_g': 1, 'MaxDelay_g': 256})

    ### olo_ft_ecc_monitor ###
    tb = olo_tb.test_bench('olo_ft_ecc_monitor_tb')
    # Channel sweep: single channel, default, non-power-of-two (exercises the out-of-range read)
    for Channels in [1, 4, 5, 33]:
        named_config(tb, {'Channels_g': Channels})
    # Narrow counter: full saturation sweep runs in bounded time
    named_config(tb, {'CounterWidth_g': 4})
    named_config(tb, {'CounterWidth_g': 1})
    reset_tmr_configs(tb, {'Channels_g': 5})

    ### olo_ft_ecc_monitor SEU (local TMR) ###
    seu_configs(olo_tb, 'olo_ft_ecc_monitor_seu_tb')

    ### olo_ft_ecc_monitor_axi ###
    tb = olo_tb.test_bench('olo_ft_ecc_monitor_axi_tb')
    # 33 channels exercise the second sticky word; narrow counter the AXI saturation case
    for Channels in [8, 33]:
        named_config(tb, {'Channels_g': Channels})
    named_config(tb, {'CounterWidth_g': 4})

    ### olo_ft_reset_ctrl_axi ###
    tb = olo_tb.test_bench('olo_ft_reset_ctrl_axi_tb')
    # Pulse length: both ends of the range, two cycles, the default (restart inside the pulse) and a
    # long pulse; address width: both ends of the range; a key other than the default
    for Cycles in [1, 2, 16, 1000, 65535]:
        named_config(tb, {'RstPulseCycles_g': Cycles})
    for AddrWidth in [4, 30]:
        named_config(tb, {'AxiAddrWidth_g': AddrWidth})
    named_config(tb, {'AltKey_g': True})

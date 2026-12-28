---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC-protected AXI4 master with simple interface. Composes osh_axi_master_simple with external
-- SECDED-protected data buffers: the bulk write/read data buffering happens in two ECC FIFOs
-- (byte enables and the last flag are part of the codeword), while the wrapped master
-- runs with small, register-based internal FIFOs.
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/ft/olo_ft_axi_master_simple.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_axi_master_simple.
-- Wrappers:
--   osh_ft_axi_master_simple         plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_axi_master_simple_dtmr    ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one RAM per copy of the logic, or a single RAM with voted inputs for RamTmr_g = false.
-- Local TMR does not triplicate memories. The data is protected by the ECC, internal FIFOs for control
-- information are not protected.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_ft_pkg_ecc.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_ft_axi_master_simple_core is
    generic (
        AxiAddrWidth_g            : positive range 12 to 64  := 32;
        AxiDataWidth_g            : positive range 8 to 1024 := 32;
        AxiMaxBeats_g             : positive range 1 to 256  := 256;
        AxiMaxOpenTransactions_g  : positive range 1 to 8    := 8;
        UserTransactionSizeBits_g : positive                 := 24;
        DataFifoDepth_g           : positive                 := 1024;
        ImplRead_g                : boolean                  := true;
        ImplWrite_g               : boolean                  := true;
        RamBehavior_g             : string                   := "RBW";
        RamStyle_g                : string                   := "auto";
        IntFifoRamStyle_g         : string                   := "registers";
        IntFifoDepth_g            : natural                  := 0;
        EccPipeline_g             : natural range 0 to 2     := 0;
        Tmr_g                     : tmr_mode_t               := TmrNone_c;
        RamTmr_g                  : boolean                  := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Signals
        Clk               : in    std_logic;
        Rst               : in    tmr_sl_t(Tmr_g'range);
        -- User Command Interface Write
        CmdWr_Addr        : in    tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0)                                        := (others => (others => '0'));
        CmdWr_Size        : in    tmr_slv_t(Tmr_g'range)(UserTransactionSizeBits_g - 1 downto 0)                             := (others => (others => '0'));
        CmdWr_LowLat      : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        CmdWr_Fixed       : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        CmdWr_Valid       : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        CmdWr_Ready       : out   tmr_sl_t(Tmr_g'range);
        -- User Command Interface Read
        CmdRd_Addr        : in    tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0)                                        := (others => (others => '0'));
        CmdRd_Size        : in    tmr_slv_t(Tmr_g'range)(UserTransactionSizeBits_g - 1 downto 0)                             := (others => (others => '0'));
        CmdRd_LowLat      : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        CmdRd_Fixed       : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        CmdRd_Valid       : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        CmdRd_Ready       : out   tmr_sl_t(Tmr_g'range);
        -- Write Data
        Wr_Data           : in    tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0)                                        := (others => (others => '0'));
        Wr_Be             : in    tmr_slv_t(Tmr_g'range)(AxiDataWidth_g / 8 - 1 downto 0)                                    := (others => (others => '0'));
        Wr_Valid          : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        Wr_Ready          : out   tmr_sl_t(Tmr_g'range);
        Wr_EccSec         : out   tmr_sl_t(Tmr_g'range);
        Wr_EccDed         : out   tmr_sl_t(Tmr_g'range);
        -- Read Data
        Rd_Data           : out   tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
        Rd_Last           : out   tmr_sl_t(Tmr_g'range);
        Rd_Valid          : out   tmr_sl_t(Tmr_g'range);
        Rd_Ready          : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '1');
        Rd_EccSec         : out   tmr_sl_t(Tmr_g'range);
        Rd_EccDed         : out   tmr_sl_t(Tmr_g'range);
        -- Response
        Wr_Done           : out   tmr_sl_t(Tmr_g'range);
        Wr_Error          : out   tmr_sl_t(Tmr_g'range);
        Wr_ErrorResp      : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        Rd_Done           : out   tmr_sl_t(Tmr_g'range);
        Rd_Error          : out   tmr_sl_t(Tmr_g'range);
        Rd_ErrorResp      : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        -- Error injection (latched, applied to the next accepted beat of the respective buffer)
        Wr_ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(AxiDataWidth_g + AxiDataWidth_g / 8) - 1 downto 0) := (others => (others => '0'));
        Wr_ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        Rd_ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(AxiDataWidth_g + 1) - 1 downto 0)                  := (others => (others => '0'));
        Rd_ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        -- AXI Address Write Channel
        M_Axi_AwAddr      : out   tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0);
        M_Axi_AwLen       : out   tmr_slv_t(Tmr_g'range)(7 downto 0);
        M_Axi_AwSize      : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_Axi_AwBurst     : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        M_Axi_AwLock      : out   tmr_sl_t(Tmr_g'range);
        M_Axi_AwCache     : out   tmr_slv_t(Tmr_g'range)(3 downto 0);
        M_Axi_AwProt      : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_Axi_AwValid     : out   tmr_sl_t(Tmr_g'range);
        M_Axi_AwReady     : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        -- AXI Write Data Channel
        M_Axi_WData       : out   tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
        M_Axi_WStrb       : out   tmr_slv_t(Tmr_g'range)(AxiDataWidth_g / 8 - 1 downto 0);
        M_Axi_WLast       : out   tmr_sl_t(Tmr_g'range);
        M_Axi_WValid      : out   tmr_sl_t(Tmr_g'range);
        M_Axi_WReady      : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        -- AXI Write Response Channel
        M_Axi_BResp       : in    tmr_slv_t(Tmr_g'range)(1 downto 0)                                                         := (others => (others => '0'));
        M_Axi_BValid      : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        M_Axi_BReady      : out   tmr_sl_t(Tmr_g'range);
        -- AXI Read Address Channel
        M_Axi_ArAddr      : out   tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0);
        M_Axi_ArLen       : out   tmr_slv_t(Tmr_g'range)(7 downto 0);
        M_Axi_ArSize      : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_Axi_ArBurst     : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        M_Axi_ArLock      : out   tmr_sl_t(Tmr_g'range);
        M_Axi_ArCache     : out   tmr_slv_t(Tmr_g'range)(3 downto 0);
        M_Axi_ArProt      : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_Axi_ArValid     : out   tmr_sl_t(Tmr_g'range);
        M_Axi_ArReady     : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        -- AXI Read Data Channel
        M_Axi_RData       : in    tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0)                                        := (others => (others => '0'));
        M_Axi_RResp       : in    tmr_slv_t(Tmr_g'range)(1 downto 0)                                                         := (others => (others => '0'));
        M_Axi_RLast       : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        M_Axi_RValid      : in    tmr_sl_t(Tmr_g'range)                                                                      := (others => '0');
        M_Axi_RReady      : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_axi_master_simple_core is

    -- Buffer word layouts: {Be, Data} on the write side, {Last, Data} on the read side, so the
    -- sidebands are part of the ECC codeword.
    constant WrBufWidth_c : positive := AxiDataWidth_g + AxiDataWidth_g / 8;
    constant RdBufWidth_c : positive := AxiDataWidth_g + 1;

    constant EntityName_c : string := "osh_ft_axi_master_simple";

    -- The internal FIFOs of the wrapped master cover the burst-issuance window (AXI-width words):
    -- IntFifoDepth_g, by default two maximum bursts (back-to-back operation)
    constant IntFifoDepth_c : positive := choose(IntFifoDepth_g = 0, 2 * AxiMaxBeats_g, IntFifoDepth_g);

    -- Write buffer -> wrapped master
    signal WrBuf_InData   : tmr_slv_t(Tmr_g'range)(WrBufWidth_c - 1 downto 0);
    signal WrBuf_OutData  : tmr_slv_t(Tmr_g'range)(WrBufWidth_c - 1 downto 0);
    signal WrBuf_OutValid : tmr_sl_t(Tmr_g'range)                                   := (others => '0');
    signal WrBuf_OutReady : tmr_sl_t(Tmr_g'range);
    signal WrBuf_OutSec   : tmr_sl_t(Tmr_g'range);
    signal WrBuf_OutDed   : tmr_sl_t(Tmr_g'range);
    signal MWr_Data       : tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0)     := (others => (others => '0'));
    signal MWr_Be         : tmr_slv_t(Tmr_g'range)(AxiDataWidth_g / 8 - 1 downto 0) := (others => (others => '0'));

    -- Wrapped master -> read buffer
    signal RdBuf_InData  : tmr_slv_t(Tmr_g'range)(RdBufWidth_c - 1 downto 0);
    signal RdBuf_OutData : tmr_slv_t(Tmr_g'range)(RdBufWidth_c - 1 downto 0);
    signal MRd_Data      : tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
    signal MRd_Last      : tmr_sl_t(Tmr_g'range);
    signal MRd_Valid     : tmr_sl_t(Tmr_g'range);
    signal MRd_Ready     : tmr_sl_t(Tmr_g'range) := (others => '0');

begin

    assert tmrModeValid(Tmr_g)
        report "osh_ft_axi_master_simple_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -- In high-latency mode the wrapped master requests a burst only when the internal FIFO can hold it, and
    -- osh_base_fifo_sync needs at least 2 entries
    assert (IntFifoDepth_g = 0) or (IntFifoDepth_g >= max(2, AxiMaxBeats_g))
        report errorMessage(EntityName_c, "IntFifoDepth_g must be 0 or at least the larger of 2 and AxiMaxBeats_g")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        g_nowrite : if not ImplWrite_g generate
            Wr_Ready(copy)  <= '0';
            Wr_EccSec(copy) <= '0';
            Wr_EccDed(copy) <= '0';
        end generate;

        g_noread : if not ImplRead_g generate
            Rd_Data(copy)   <= (others => '0');
            Rd_Last(copy)   <= '0';
            Rd_Valid(copy)  <= '0';
            Rd_EccSec(copy) <= '0';
            Rd_EccDed(copy) <= '0';
        end generate;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Write Data Buffer (ECC-protected)
    -----------------------------------------------------------------------------------------------
    g_write : if ImplWrite_g generate

        g_copy : for copy in Tmr_g'range generate

            WrBuf_InData(copy) <= Wr_Be(copy) & Wr_Data(copy);

            MWr_Data(copy) <= WrBuf_OutData(copy)(AxiDataWidth_g - 1 downto 0);
            MWr_Be(copy)   <= WrBuf_OutData(copy)(WrBufWidth_c - 1 downto AxiDataWidth_g);

            -- One-cycle pulses (one per beat handed to the wrapped master), directly countable
            Wr_EccSec(copy) <= WrBuf_OutSec(copy) and WrBuf_OutValid(copy) and WrBuf_OutReady(copy);
            Wr_EccDed(copy) <= WrBuf_OutDed(copy) and WrBuf_OutValid(copy) and WrBuf_OutReady(copy);

        end generate;

        i_wr_buf : entity work.osh_ft_private_fifo_stream_core
            generic map (
                Width_g       => WrBufWidth_c,
                Depth_g       => DataFifoDepth_g,
                EccPipeline_g => EccPipeline_g,
                RamStyle_g    => RamStyle_g,
                RamBehavior_g => RamBehavior_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk               => Clk,
                Rst               => Rst,
                In_Data           => WrBuf_InData,
                In_Valid          => Wr_Valid,
                In_Ready          => Wr_Ready,
                Out_Data          => WrBuf_OutData,
                Out_Valid         => WrBuf_OutValid,
                Out_Ready         => WrBuf_OutReady,
                Out_EccSec        => WrBuf_OutSec,
                Out_EccDed        => WrBuf_OutDed,
                In_ErrInj_BitFlip => Wr_ErrInj_BitFlip,
                In_ErrInj_Valid   => Wr_ErrInj_Valid
            );

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Read Data Buffer (ECC-protected)
    -----------------------------------------------------------------------------------------------
    g_read : if ImplRead_g generate

        g_copy : for copy in Tmr_g'range generate

            RdBuf_InData(copy) <= MRd_Last(copy) & MRd_Data(copy);

            Rd_Data(copy) <= RdBuf_OutData(copy)(AxiDataWidth_g - 1 downto 0);
            Rd_Last(copy) <= RdBuf_OutData(copy)(AxiDataWidth_g);

        end generate;

        i_rd_buf : entity work.osh_ft_private_fifo_stream_core
            generic map (
                Width_g       => RdBufWidth_c,
                Depth_g       => DataFifoDepth_g,
                EccPipeline_g => EccPipeline_g,
                RamStyle_g    => RamStyle_g,
                RamBehavior_g => RamBehavior_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk               => Clk,
                Rst               => Rst,
                In_Data           => RdBuf_InData,
                In_Valid          => MRd_Valid,
                In_Ready          => MRd_Ready,
                Out_Data          => RdBuf_OutData,
                Out_Valid         => Rd_Valid,
                Out_Ready         => Rd_Ready,
                Out_EccSec        => Rd_EccSec,
                Out_EccDed        => Rd_EccDed,
                In_ErrInj_BitFlip => Rd_ErrInj_BitFlip,
                In_ErrInj_Valid   => Rd_ErrInj_Valid
            );

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Wrapped AXI Master
    -----------------------------------------------------------------------------------------------
    i_master : entity work.osh_axi_master_simple_core
        generic map (
            AxiAddrWidth_g            => AxiAddrWidth_g,
            AxiDataWidth_g            => AxiDataWidth_g,
            AxiMaxBeats_g             => AxiMaxBeats_g,
            AxiMaxOpenTransactions_g  => AxiMaxOpenTransactions_g,
            UserTransactionSizeBits_g => UserTransactionSizeBits_g,
            DataFifoDepth_g           => IntFifoDepth_c,
            ImplRead_g                => ImplRead_g,
            ImplWrite_g               => ImplWrite_g,
            RamBehavior_g             => RamBehavior_g,
            RamStyle_g                => IntFifoRamStyle_g,
            Tmr_g                     => Tmr_g,
            RamTmr_g                  => RamTmr_g
        )
        port map (
            Clk           => Clk,
            Rst           => Rst,
            CmdWr_Addr    => CmdWr_Addr,
            CmdWr_Size    => CmdWr_Size,
            CmdWr_LowLat  => CmdWr_LowLat,
            CmdWr_Fixed   => CmdWr_Fixed,
            CmdWr_Valid   => CmdWr_Valid,
            CmdWr_Ready   => CmdWr_Ready,
            CmdRd_Addr    => CmdRd_Addr,
            CmdRd_Size    => CmdRd_Size,
            CmdRd_LowLat  => CmdRd_LowLat,
            CmdRd_Fixed   => CmdRd_Fixed,
            CmdRd_Valid   => CmdRd_Valid,
            CmdRd_Ready   => CmdRd_Ready,
            Wr_Data       => MWr_Data,
            Wr_Be         => MWr_Be,
            Wr_Valid      => WrBuf_OutValid,
            Wr_Ready      => WrBuf_OutReady,
            Rd_Data       => MRd_Data,
            Rd_Last       => MRd_Last,
            Rd_Valid      => MRd_Valid,
            Rd_Ready      => MRd_Ready,
            Wr_Done       => Wr_Done,
            Wr_Error      => Wr_Error,
            Wr_ErrorResp  => Wr_ErrorResp,
            Rd_Done       => Rd_Done,
            Rd_Error      => Rd_Error,
            Rd_ErrorResp  => Rd_ErrorResp,
            M_Axi_AwAddr  => M_Axi_AwAddr,
            M_Axi_AwLen   => M_Axi_AwLen,
            M_Axi_AwSize  => M_Axi_AwSize,
            M_Axi_AwBurst => M_Axi_AwBurst,
            M_Axi_AwLock  => M_Axi_AwLock,
            M_Axi_AwCache => M_Axi_AwCache,
            M_Axi_AwProt  => M_Axi_AwProt,
            M_Axi_AwValid => M_Axi_AwValid,
            M_Axi_AwReady => M_Axi_AwReady,
            M_Axi_WData   => M_Axi_WData,
            M_Axi_WStrb   => M_Axi_WStrb,
            M_Axi_WLast   => M_Axi_WLast,
            M_Axi_WValid  => M_Axi_WValid,
            M_Axi_WReady  => M_Axi_WReady,
            M_Axi_BResp   => M_Axi_BResp,
            M_Axi_BValid  => M_Axi_BValid,
            M_Axi_BReady  => M_Axi_BReady,
            M_Axi_ArAddr  => M_Axi_ArAddr,
            M_Axi_ArLen   => M_Axi_ArLen,
            M_Axi_ArSize  => M_Axi_ArSize,
            M_Axi_ArBurst => M_Axi_ArBurst,
            M_Axi_ArLock  => M_Axi_ArLock,
            M_Axi_ArCache => M_Axi_ArCache,
            M_Axi_ArProt  => M_Axi_ArProt,
            M_Axi_ArValid => M_Axi_ArValid,
            M_Axi_ArReady => M_Axi_ArReady,
            M_Axi_RData   => M_Axi_RData,
            M_Axi_RResp   => M_Axi_RResp,
            M_Axi_RLast   => M_Axi_RLast,
            M_Axi_RValid  => M_Axi_RValid,
            M_Axi_RReady  => M_Axi_RReady
        );

end architecture;

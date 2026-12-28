---------------------------------------------------------------------------------------------------
-- Copyright (c) 2019 by Enclustra GmbH, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Eduardo del Castillo, Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements multiple pipeline stages for an axi4 interface.
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/axi/olo_axi_pl_stage.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_axi_pl_stage.
-- Wrappers:
--   osh_axi_pl_stage                 plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_axi_pl_stage_dtmr            ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_axi_pl_stage_core is
    generic (
        AddrWidth_g : positive   := 32;
        DataWidth_g : positive   := 32;
        IdWidth_g   : natural    := 0;
        UserWidth_g : natural    := 0;
        Stages_g    : positive   := 1;
        Tmr_g       : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Signals
        Clk        : in    std_logic;
        Rst        : in    tmr_sl_t(Tmr_g'range);

        -- Slave Interface
        -- write address channel
        S_AwId     : in    tmr_slv_t(Tmr_g'range)(IdWidth_g - 1 downto 0)   := (others => (others => '0'));
        S_AwAddr   : in    tmr_slv_t(Tmr_g'range)(AddrWidth_g - 1 downto 0);
        S_AwValid  : in    tmr_sl_t(Tmr_g'range);
        S_AwReady  : out   tmr_sl_t(Tmr_g'range);
        S_AwLen    : in    tmr_slv_t(Tmr_g'range)(7 downto 0)               := (others => (others => '0'));
        S_AwSize   : in    tmr_slv_t(Tmr_g'range)(2 downto 0)               := (others => (others => '0'));
        S_AwBurst  : in    tmr_slv_t(Tmr_g'range)(1 downto 0)               := (others => (others => '0'));
        S_AwLock   : in    tmr_sl_t(Tmr_g'range)                            := (others => '0');
        S_AwCache  : in    tmr_slv_t(Tmr_g'range)(3 downto 0)               := (others => (others => '0'));
        S_AwProt   : in    tmr_slv_t(Tmr_g'range)(2 downto 0)               := (others => (others => '0'));
        S_AwQos    : in    tmr_slv_t(Tmr_g'range)(3 downto 0)               := (others => (others => '0'));
        S_AwUser   : in    tmr_slv_t(Tmr_g'range)(UserWidth_g - 1 downto 0) := (others => (others => '0'));
        S_AwRegion : in    tmr_slv_t(Tmr_g'range)(3 downto 0)               := (others => (others => '0'));
        -- write data channel
        S_WData    : in    tmr_slv_t(Tmr_g'range)(DataWidth_g - 1 downto 0);
        S_WStrb    : in    tmr_slv_t(Tmr_g'range)(DataWidth_g / 8 - 1 downto 0);
        S_WValid   : in    tmr_sl_t(Tmr_g'range);
        S_WReady   : out   tmr_sl_t(Tmr_g'range);
        S_WLast    : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        S_WUser    : in    tmr_slv_t(Tmr_g'range)(UserWidth_g - 1 downto 0) := (others => (others => '0'));
        -- write response channel
        S_BId      : out   tmr_slv_t(Tmr_g'range)(IdWidth_g - 1 downto 0);
        S_BResp    : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        S_BValid   : out   tmr_sl_t(Tmr_g'range);
        S_BReady   : in    tmr_sl_t(Tmr_g'range);
        S_BUser    : out   tmr_slv_t(Tmr_g'range)(UserWidth_g - 1 downto 0);
        -- read address channel
        S_ArId     : in    tmr_slv_t(Tmr_g'range)(IdWidth_g - 1 downto 0)   := (others => (others => '0'));
        S_ArAddr   : in    tmr_slv_t(Tmr_g'range)(AddrWidth_g - 1 downto 0);
        S_ArValid  : in    tmr_sl_t(Tmr_g'range);
        S_ArReady  : out   tmr_sl_t(Tmr_g'range);
        S_ArLen    : in    tmr_slv_t(Tmr_g'range)(7 downto 0)               := (others => (others => '0'));
        S_ArSize   : in    tmr_slv_t(Tmr_g'range)(2 downto 0)               := (others => (others => '0'));
        S_ArBurst  : in    tmr_slv_t(Tmr_g'range)(1 downto 0)               := (others => (others => '0'));
        S_ArLock   : in    tmr_sl_t(Tmr_g'range);
        S_ArCache  : in    tmr_slv_t(Tmr_g'range)(3 downto 0)               := (others => (others => '0'));
        S_ArProt   : in    tmr_slv_t(Tmr_g'range)(2 downto 0)               := (others => (others => '0'));
        S_ArQos    : in    tmr_slv_t(Tmr_g'range)(3 downto 0)               := (others => (others => '0'));
        S_ArUser   : in    tmr_slv_t(Tmr_g'range)(UserWidth_g - 1 downto 0) := (others => (others => '0'));
        S_ArRegion : in    tmr_slv_t(Tmr_g'range)(3 downto 0)               := (others => (others => '0'));
        -- read data channel
        S_RId      : out   tmr_slv_t(Tmr_g'range)(IdWidth_g - 1 downto 0);
        S_RData    : out   tmr_slv_t(Tmr_g'range)(DataWidth_g - 1 downto 0);
        S_RValid   : out   tmr_sl_t(Tmr_g'range);
        S_RReady   : in    tmr_sl_t(Tmr_g'range);
        S_RResp    : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        S_RLast    : out   tmr_sl_t(Tmr_g'range);
        S_RUser    : out   tmr_slv_t(Tmr_g'range)(UserWidth_g - 1 downto 0);

        -- output interface
        -- write address channel
        M_AwId     : out   tmr_slv_t(Tmr_g'range)(IdWidth_g - 1 downto 0);
        M_AwAddr   : out   tmr_slv_t(Tmr_g'range)(AddrWidth_g - 1 downto 0);
        M_AwValid  : out   tmr_sl_t(Tmr_g'range);
        M_AwReady  : in    tmr_sl_t(Tmr_g'range);
        M_AwLen    : out   tmr_slv_t(Tmr_g'range)(7 downto 0);
        M_AwSize   : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_AwBurst  : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        M_AwLock   : out   tmr_sl_t(Tmr_g'range);
        M_AwCache  : out   tmr_slv_t(Tmr_g'range)(3 downto 0);
        M_AwProt   : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_AwQos    : out   tmr_slv_t(Tmr_g'range)(3 downto 0);
        M_AwUser   : out   tmr_slv_t(Tmr_g'range)(UserWidth_g - 1 downto 0);
        M_AwRegion : out   tmr_slv_t(Tmr_g'range)(3 downto 0);
        -- write data channel
        M_WData    : out   tmr_slv_t(Tmr_g'range)(DataWidth_g - 1 downto 0);
        M_WStrb    : out   tmr_slv_t(Tmr_g'range)(DataWidth_g / 8 - 1 downto 0);
        M_WValid   : out   tmr_sl_t(Tmr_g'range);
        M_WReady   : in    tmr_sl_t(Tmr_g'range);
        M_WLast    : out   tmr_sl_t(Tmr_g'range);
        M_WUser    : out   tmr_slv_t(Tmr_g'range)(UserWidth_g - 1 downto 0);
        -- write response channel
        M_BId      : in    tmr_slv_t(Tmr_g'range)(IdWidth_g - 1 downto 0)   := (others => (others => '0'));
        M_BResp    : in    tmr_slv_t(Tmr_g'range)(1 downto 0);
        M_BValid   : in    tmr_sl_t(Tmr_g'range);
        M_BReady   : out   tmr_sl_t(Tmr_g'range);
        M_BUser    : in    tmr_slv_t(Tmr_g'range)(UserWidth_g - 1 downto 0) := (others => (others => '0'));
        -- read address channel
        M_ArId     : out   tmr_slv_t(Tmr_g'range)(IdWidth_g - 1 downto 0);
        M_ArAddr   : out   tmr_slv_t(Tmr_g'range)(AddrWidth_g - 1 downto 0);
        M_ArValid  : out   tmr_sl_t(Tmr_g'range);
        M_ArReady  : in    tmr_sl_t(Tmr_g'range);
        M_ArLen    : out   tmr_slv_t(Tmr_g'range)(7 downto 0);
        M_ArSize   : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_ArBurst  : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        M_ArLock   : out   tmr_sl_t(Tmr_g'range);
        M_ArCache  : out   tmr_slv_t(Tmr_g'range)(3 downto 0);
        M_ArProt   : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_ArQos    : out   tmr_slv_t(Tmr_g'range)(3 downto 0);
        M_ArUser   : out   tmr_slv_t(Tmr_g'range)(UserWidth_g - 1 downto 0);
        M_ArRegion : out   tmr_slv_t(Tmr_g'range)(3 downto 0);
        -- read data channel
        M_RId      : in    tmr_slv_t(Tmr_g'range)(IdWidth_g - 1 downto 0)   := (others => (others => '0'));
        M_RData    : in    tmr_slv_t(Tmr_g'range)(DataWidth_g - 1 downto 0);
        M_RValid   : in    tmr_sl_t(Tmr_g'range);
        M_RReady   : out   tmr_sl_t(Tmr_g'range);
        M_RResp    : in    tmr_slv_t(Tmr_g'range)(1 downto 0);
        M_RLast    : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        M_RUser    : in    tmr_slv_t(Tmr_g'range)(UserWidth_g - 1 downto 0) := (others => (others => '0'))
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_axi_pl_stage_core is

begin

    assert tmrModeValid(Tmr_g)
        report "osh_axi_pl_stage_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -- write address channel
    b_aw : block is
        subtype  AwProtRng_c   is natural range S_AwProt(0)'length-1                   downto 0;
        subtype  AwCacheRng_c  is natural range S_AwCache(0)'length+AwProtRng_c'high   downto AwProtRng_c'high+1;
        constant AwLockIdx_C : natural := AwCacheRng_c'high+1;
        subtype  AwBurstRng_c  is natural range S_AwBurst(0)'length+AwLockIdx_C          downto AwLockIdx_C+1;
        subtype  AwSizeRng_c   is natural range S_AwSize(0)'length+AwBurstRng_c'high   downto AwBurstRng_c'high+1;
        subtype  AwLenRng_c    is natural range S_AwLen(0)'length+AwSizeRng_c'high     downto AwSizeRng_c'high+1;
        subtype  AwAddrRng_c   is natural range S_AwAddr(0)'length+AwLenRng_c'high     downto AwLenRng_c'high+1;
        subtype  AwIdRng_c     is natural range S_AwId(0)'length+AwAddrRng_c'high      downto AwAddrRng_c'high+1;
        subtype  AwQosRng_c    is natural range S_AwQos(0)'length+AwIdRng_c'high       downto AwIdRng_c'high+1;
        subtype  AwUserRng_c   is natural range S_AwUser(0)'length+AwQosRng_c'high     downto AwQosRng_c'high+1;
        subtype  AwRegionRng_c is natural range S_AwRegion(0)'length+AwUserRng_c'high  downto AwUserRng_c'high+1;

        signal AwDataIn  : tmr_slv_t(Tmr_g'range)(AwRegionRng_c'high downto 0);
        signal AwDataOut : tmr_slv_t(Tmr_g'range)(AwRegionRng_c'high downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            -- map signals into one vector
            AwDataIn(copy)(AwProtRng_c)   <= S_AwProt(copy);
            AwDataIn(copy)(AwCacheRng_c)  <= S_AwCache(copy);
            AwDataIn(copy)(AwLockIdx_C)   <= S_AwLock(copy);
            AwDataIn(copy)(AwBurstRng_c)  <= S_AwBurst(copy);
            AwDataIn(copy)(AwSizeRng_c)   <= S_AwSize(copy);
            AwDataIn(copy)(AwLenRng_c)    <= S_AwLen(copy);
            AwDataIn(copy)(AwAddrRng_c)   <= S_AwAddr(copy);
            AwDataIn(copy)(AwIdRng_c)     <= S_AwId(copy);
            AwDataIn(copy)(AwQosRng_c)    <= S_AwQos(copy);
            AwDataIn(copy)(AwUserRng_c)   <= S_AwUser(copy);
            AwDataIn(copy)(AwRegionRng_c) <= S_AwRegion(copy);

            -- unmap signals from vector
            M_AwProt(copy)   <= AwDataOut(copy)(AwProtRng_c);
            M_AwCache(copy)  <= AwDataOut(copy)(AwCacheRng_c);
            M_AwLock(copy)   <= AwDataOut(copy)(AwLockIdx_C);
            M_AwBurst(copy)  <= AwDataOut(copy)(AwBurstRng_c);
            M_AwSize(copy)   <= AwDataOut(copy)(AwSizeRng_c);
            M_AwLen(copy)    <= AwDataOut(copy)(AwLenRng_c);
            M_AwAddr(copy)   <= AwDataOut(copy)(AwAddrRng_c);
            M_AwId(copy)     <= AwDataOut(copy)(AwIdRng_c);
            M_AwQos(copy)    <= AwDataOut(copy)(AwQosRng_c);
            M_AwUser(copy)   <= AwDataOut(copy)(AwUserRng_c);
            M_AwRegion(copy) <= AwDataOut(copy)(AwRegionRng_c);

        end generate;

        -- Pipeline stage
        i_pl : entity work.osh_base_pl_stage_core
            generic map (
                Width_g    => AwDataIn(0)'length,
                UseReady_g => true,
                Stages_g   => Stages_g,
                Tmr_g      => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => S_AwValid,
                In_Ready  => S_AwReady,
                In_Data   => AwDataIn,
                Out_Valid => M_AwValid,
                Out_Ready => M_AwReady,
                Out_Data  => AwDataOut
            );

    end block;

    -- write data channel
    b_w : block is
        subtype  WDataRng_c is natural range S_WData(0)'length-1              downto 0;
        subtype  WStrbRng_c is natural range S_WStrb(0)'length+WDataRng_c'high  downto WDataRng_c'high+1;
        constant WLastIdx_c : natural := WStrbRng_c'high+1;
        subtype  WUserRng_c is natural range S_WUser(0)'length+WLastIdx_c       downto WLastIdx_c+1;

        signal WDataIn  : tmr_slv_t(Tmr_g'range)(WUserRng_c'high downto 0);
        signal WDataOut : tmr_slv_t(Tmr_g'range)(WUserRng_c'high downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            -- map signals into one vector
            WDataIn(copy)(WDataRng_c) <= S_WData(copy);
            WDataIn(copy)(WStrbRng_c) <= S_WStrb(copy);
            WDataIn(copy)(WLastIdx_c) <= S_WLast(copy);
            WDataIn(copy)(WUserRng_c) <= S_WUser(copy);

            -- unmap signals from vector
            M_WLast(copy) <= WDataOut(copy)(WLastIdx_c);
            M_WStrb(copy) <= WDataOut(copy)(WStrbRng_c);
            M_WData(copy) <= WDataOut(copy)(WDataRng_c);
            M_WUser(copy) <= WDataOut(copy)(WUserRng_c);

        end generate;

        -- pipeline stage
        i_pl : entity work.osh_base_pl_stage_core
            generic map (
                Width_g    => WDataIn(0)'length,
                UseReady_g => true,
                Stages_g   => Stages_g,
                Tmr_g      => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => S_WValid,
                In_Ready  => S_WReady,
                In_Data   => WDataIn,
                Out_Valid => M_WValid,
                Out_Ready => M_WReady,
                Out_Data  => WDataOut
            );

    end block;

    -- write response channel
    b_b : block is
        subtype BRespRng_c is natural range S_BResp(0)'length-1           downto 0;
        subtype BIdRng_c   is natural range S_BId(0)'length+BRespRng_c'high downto BRespRng_c'high+1;
        subtype BuserRng_c is natural range S_BUser(0)'length+BIdRng_c'high downto BIdRng_c'high+1;

        signal BDataIn  : tmr_slv_t(Tmr_g'range)(BuserRng_c'high downto 0);
        signal BDataOut : tmr_slv_t(Tmr_g'range)(BuserRng_c'high downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            -- map signals into one vector
            BDataIn(copy)(BIdRng_c)   <= M_BId(copy);
            BDataIn(copy)(BRespRng_c) <= M_BResp(copy);
            BDataIn(copy)(BuserRng_c) <= M_BUser(copy);

            -- unmap signals from vector
            S_BId(copy)   <= BDataOut(copy)(BIdRng_c);
            S_BResp(copy) <= BDataOut(copy)(BRespRng_c);
            S_BUser(copy) <= BDataOut(copy)(BuserRng_c);

        end generate;

        -- pipeline stage
        i_bch_pl : entity work.osh_base_pl_stage_core
            generic map (
                Width_g    => BDataIn(0)'length,
                UseReady_g => true,
                Stages_g   => Stages_g,
                Tmr_g      => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => M_BValid,
                In_Ready  => M_BReady,
                In_Data   => BDataIn,
                Out_Valid => S_BValid,
                Out_Ready => S_BReady,
                Out_Data  => BDataOut
            );

    end block;

    -- read address channel
    b_ar : block is
        subtype  ArProtRng_c   is natural range S_ArProt(0)'length-1                 downto 0;
        subtype  ArCacheRng_c  is natural range S_ArCache(0)'length+ArProtRng_c'high   downto ArProtRng_c'high+1;
        constant ArLockIdx_c : natural := ArCacheRng_c'high+1;
        subtype  ArBurstRng_c  is natural range S_ArBurst(0)'length+ArLockIdx_c        downto ArLockIdx_c+1;
        subtype  ArSizeRng_c   is natural range S_ArSize(0)'length+ArBurstRng_c'high   downto ArBurstRng_c'high+1;
        subtype  ArLenRng_c    is natural range S_ArLen(0)'length+ArSizeRng_c'high     downto ArSizeRng_c'high+1;
        subtype  ArAddrRng_c   is natural range S_ArAddr(0)'length+ArLenRng_c'high     downto ArLenRng_c'high+1;
        subtype  ArIdRng_c     is natural range S_ArId(0)'length+ArAddrRng_c'high      downto ArAddrRng_c'high+1;
        subtype  ArQosRng_c    is natural range S_ArQos(0)'length+ArIdRng_c'high       downto ArIdRng_c'high+1;
        subtype  ArUserRng_c   is natural range S_ArUser(0)'length+ArQosRng_c'high     downto ArQosRng_c'high+1;
        subtype  ArRegionRng_c is natural range S_ArRegion(0)'length+ArUserRng_c'high  downto ArUserRng_c'high+1;

        signal ArDataIn  : tmr_slv_t(Tmr_g'range)(ArRegionRng_c'high downto 0);
        signal ArDataOut : tmr_slv_t(Tmr_g'range)(ArRegionRng_c'high downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            -- map signals into one vector
            ArDataIn(copy)(ArProtRng_c)   <= S_ArProt(copy);
            ArDataIn(copy)(ArCacheRng_c)  <= S_ArCache(copy);
            ArDataIn(copy)(ArLockIdx_c)   <= S_ArLock(copy);
            ArDataIn(copy)(ArBurstRng_c)  <= S_ArBurst(copy);
            ArDataIn(copy)(ArSizeRng_c)   <= S_ArSize(copy);
            ArDataIn(copy)(ArLenRng_c)    <= S_ArLen(copy);
            ArDataIn(copy)(ArAddrRng_c)   <= S_ArAddr(copy);
            ArDataIn(copy)(ArIdRng_c)     <= S_ArId(copy);
            ArDataIn(copy)(ArQosRng_c)    <= S_ArQos(copy);
            ArDataIn(copy)(ArUserRng_c)   <= S_ArUser(copy);
            ArDataIn(copy)(ArRegionRng_c) <= S_ArRegion(copy);

            -- unmap signals from vector
            M_ArProt(copy)   <= ArDataOut(copy)(ArProtRng_c);
            M_ArCache(copy)  <= ArDataOut(copy)(ArCacheRng_c);
            M_ArLock(copy)   <= ArDataOut(copy)(ArLockIdx_c);
            M_ArBurst(copy)  <= ArDataOut(copy)(ArBurstRng_c);
            M_ArSize(copy)   <= ArDataOut(copy)(ArSizeRng_c);
            M_ArLen(copy)    <= ArDataOut(copy)(ArLenRng_c);
            M_ArAddr(copy)   <= ArDataOut(copy)(ArAddrRng_c);
            M_ArId(copy)     <= ArDataOut(copy)(ArIdRng_c);
            M_ArQos(copy)    <= ArDataOut(copy)(ArQosRng_c);
            M_ArUser(copy)   <= ArDataOut(copy)(ArUserRng_c);
            M_ArRegion(copy) <= ArDataOut(copy)(ArRegionRng_c);

        end generate;

        -- pipeline stage
        i_pl : entity work.osh_base_pl_stage_core
            generic map (
                Width_g    => ArDataIn(0)'length,
                UseReady_g => true,
                Stages_g   => Stages_g,
                Tmr_g      => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => S_ArValid,
                In_Ready  => S_ArReady,
                In_Data   => ArDataIn,
                Out_Valid => M_ArValid,
                Out_Ready => M_ArReady,
                Out_Data  => ArDataOut
            );

    end block;

    -- read data channel
    b_r : block is
        subtype  RDataRng_c is natural range S_RData(0)'length-1             downto 0;
        constant RLastIdx_c : natural := RDataRng_c'high+1;
        subtype  RRespRng_c is natural range S_RResp(0)'length+RLastIdx_c    downto RLastIdx_c+1;
        subtype  RIdRng_c   is natural range S_RId(0)'length+RRespRng_c'high downto RRespRng_c'high+1;
        subtype  RUserRng_c is natural range S_RUser(0)'length+RIdRng_c'high downto RIdRng_c'high+1;

        signal RDataIn  : tmr_slv_t(Tmr_g'range)(RUserRng_c'high downto 0);
        signal RDataOut : tmr_slv_t(Tmr_g'range)(RUserRng_c'high downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            -- map signals into one vector
            RDataIn(copy)(RDataRng_c) <= M_RData(copy);
            RDataIn(copy)(RRespRng_c) <= M_RResp(copy);
            RDataIn(copy)(RLastIdx_c) <= M_RLast(copy);
            RDataIn(copy)(RIdRng_c)   <= M_RId(copy);
            RDataIn(copy)(RUserRng_c) <= M_RUser(copy);

            -- unmap signals from vector
            S_RData(copy) <= RDataOut(copy)(RDataRng_c);
            S_RResp(copy) <= RDataOut(copy)(RRespRng_c);
            S_RLast(copy) <= RDataOut(copy)(RLastIdx_c);
            S_RId(copy)   <= RDataOut(copy)(RIdRng_c);
            S_RUser(copy) <= RDataOut(copy)(RUserRng_c);

        end generate;

        -- pipeline stage
        i_rch_pl : entity work.osh_base_pl_stage_core
            generic map (
                Width_g    => RDataIn(0)'length,
                UseReady_g => true,
                Stages_g   => Stages_g,
                Tmr_g      => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => M_RValid,
                In_Ready  => M_RReady,
                In_Data   => RDataIn,
                Out_Valid => S_RValid,
                Out_Ready => S_RReady,
                Out_Data  => RDataOut
            );

    end block;

end architecture;

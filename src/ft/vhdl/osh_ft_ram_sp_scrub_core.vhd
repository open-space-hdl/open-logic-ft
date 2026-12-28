---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC-protected single-port RAM with an opportunistic memory scrubber. Wraps osh_ft_ram_sp and
-- osh_ft_private_scrubber. Scrub operations use fully idle user cycles of the single shared port,
-- so user accesses are never stalled; user data is always authoritative (a user write to the
-- address currently being scrubbed aborts the scrub operation in flight).
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/ft/olo_ft_ram_sp_scrub.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_ram_sp_scrub.
-- Wrappers:
--   osh_ft_ram_sp_scrub              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_ram_sp_scrub_dtmr         ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one RAM per copy of the logic, or a single RAM with voted inputs for RamTmr_g = false.
-- Local TMR does not triplicate memories, the data is protected by the ECC.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_ft_pkg_ecc.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_ft_ram_sp_scrub_core is
    generic (
        Depth_g        : positive range 2 to positive'high;
        Width_g        : positive;
        RamRdLatency_g : positive             := 1;
        RamStyle_g     : string               := "auto";
        RamBehavior_g  : string               := "RBW";
        EccPipeline_g  : natural range 0 to 2 := 0;
        ScrubClkHz_g   : real;
        ScrubPeriod_g  : real                 := 0.0;
        AsyncReset_g   : boolean              := false;
        ResetAll_g     : boolean              := false;
        Tmr_g          : tmr_mode_t           := TmrNone_c;
        RamTmr_g       : boolean              := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Clock and Reset
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range);
        -- FT RAM Port
        Addr           : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        WrEna          : in    tmr_sl_t(Tmr_g'range);
        WrData         : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        RdEna          : in    tmr_sl_t(Tmr_g'range);
        RdData         : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        RdValid        : out   tmr_sl_t(Tmr_g'range);
        RdEccSec       : out   tmr_sl_t(Tmr_g'range);
        RdEccDed       : out   tmr_sl_t(Tmr_g'range);
        -- Error Injection
        ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0) := (others => (others => '0'));
        ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        -- Scrubber Control
        Scrub_Enable   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        -- Scrubber Status
        Scrub_EccSec   : out   tmr_sl_t(Tmr_g'range);
        Scrub_EccDed   : out   tmr_sl_t(Tmr_g'range);
        Scrub_PassDone : out   tmr_sl_t(Tmr_g'range);
        Scrub_Overrun  : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_ram_sp_scrub_core is

    constant AddrWidth_c : positive := log2ceil(Depth_g);

    -- RAM request signals from the scrubber. It collapses the address onto Ram_Addr (single port),
    -- so this wrapper carries no address mux and leaves Ram_Wr_Addr / Ram_Rd_Addr open.
    signal Ram_Wr_Ena  : tmr_sl_t(Tmr_g'range);
    signal Ram_Wr_Data : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
    signal Ram_Rd_Ena  : tmr_sl_t(Tmr_g'range);
    signal Ram_Addr    : tmr_slv_t(Tmr_g'range)(AddrWidth_c - 1 downto 0);

    -- RAM read outputs from osh_ft_ram_sp; forwarded to the user and observed by the scrubber, which
    -- masks its own read cycles to produce the user-facing RdValid.
    signal Ram_RdData   : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
    signal Ram_RdEccSec : tmr_sl_t(Tmr_g'range);
    signal Ram_RdEccDed : tmr_sl_t(Tmr_g'range);
    signal Ram_RdValid  : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_ft_ram_sp_scrub_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -- Opportunistic scrubber + arbitration. The single user port feeds both user channels.
    i_scrubber : entity work.osh_ft_private_scrubber_core
        generic map (
            Depth_g            => Depth_g,
            Width_g            => Width_g,
            TotalReadLatency_g => RamRdLatency_g + EccPipeline_g,
            SinglePortRam_g    => true,
            ScrubClkHz_g       => ScrubClkHz_g,
            ScrubPeriod_g      => ScrubPeriod_g,
            AsyncReset_g       => AsyncReset_g,
            ResetAll_g         => ResetAll_g,
            Tmr_g              => Tmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            Scrub_Enable   => Scrub_Enable,
            User_Wr_Addr   => Addr,
            User_Wr_Ena    => WrEna,
            User_Wr_Data   => WrData,
            User_Rd_Addr   => Addr,
            User_Rd_Ena    => RdEna,
            Ram_Wr_Addr    => open,
            Ram_Wr_Ena     => Ram_Wr_Ena,
            Ram_Wr_Data    => Ram_Wr_Data,
            Ram_Rd_Addr    => open,
            Ram_Rd_Ena     => Ram_Rd_Ena,
            Ram_Addr       => Ram_Addr,
            Ram_Rd_Data    => Ram_RdData,
            Ram_Rd_EccSec  => Ram_RdEccSec,
            Ram_Rd_EccDed  => Ram_RdEccDed,
            Ram_Rd_Valid   => Ram_RdValid,
            User_Rd_Valid  => RdValid,
            Scrub_EccSec   => Scrub_EccSec,
            Scrub_EccDed   => Scrub_EccDed,
            Scrub_PassDone => Scrub_PassDone,
            Scrub_Overrun  => Scrub_Overrun
        );

    -- Inner ECC-protected RAM; its single physical address is the scrubber's collapsed Ram_Addr.
    i_ram_sp : entity work.osh_ft_ram_sp_core
        generic map (
            Depth_g        => Depth_g,
            Width_g        => Width_g,
            RamRdLatency_g => RamRdLatency_g,
            RamStyle_g     => RamStyle_g,
            RamBehavior_g  => RamBehavior_g,
            EccPipeline_g  => EccPipeline_g,
            AsyncReset_g   => AsyncReset_g,
            ResetAll_g     => ResetAll_g,
            Tmr_g          => Tmr_g,
            RamTmr_g       => RamTmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            Addr           => Ram_Addr,
            WrEna          => Ram_Wr_Ena,
            WrData         => Ram_Wr_Data,
            RdEna          => Ram_Rd_Ena,
            RdData         => Ram_RdData,
            RdValid        => Ram_RdValid,
            RdEccSec       => Ram_RdEccSec,
            RdEccDed       => Ram_RdEccDed,
            ErrInj_BitFlip => ErrInj_BitFlip,
            ErrInj_Valid   => ErrInj_Valid
        );

    g_copy : for copy in Tmr_g'range generate

        -- Forward decoder outputs (the masked user RdValid comes from the scrubber above).
        RdData(copy)   <= Ram_RdData(copy);
        RdEccSec(copy) <= Ram_RdEccSec(copy);
        RdEccDed(copy) <= Ram_RdEccDed(copy);

    end generate;

end architecture;

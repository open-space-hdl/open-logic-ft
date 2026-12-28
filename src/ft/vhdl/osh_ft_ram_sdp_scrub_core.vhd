---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC-protected simple dual-port RAM with an opportunistic memory scrubber. Wraps osh_ft_ram_sdp
-- and osh_ft_private_scrubber. Synchronous-only (no IsAsync_g / Rd_Clk / Rd_Rst): the scrubber needs
-- a single clock to spot idle cycles. Scrub reads fill idle read-port cycles and writebacks wait
-- for a free write slot, so user accesses are never stalled; user data is always authoritative
-- (a user write to the address currently being scrubbed aborts the scrub operation in flight).
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/ft/olo_ft_ram_sdp_scrub.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_ram_sdp_scrub.
-- Wrappers:
--   osh_ft_ram_sdp_scrub             plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_ram_sdp_scrub_dtmr        ports with suffix _0/_1/_2, distributed TMR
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
entity osh_ft_ram_sdp_scrub_core is
    generic (
        Depth_g        : positive range 2 to positive'high;
        Width_g        : positive;
        RamRdLatency_g : positive             := 1;
        RamStyle_g     : string               := "auto";
        RamBehavior_g  : string               := "RBW";
        EccPipeline_g  : natural range 0 to 2 := 0;
        ScrubClkHz_g   : real;
        ScrubPeriod_g  : real                 := 0.0;
        Tmr_g          : tmr_mode_t           := TmrNone_c;
        RamTmr_g       : boolean              := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Clock and Reset
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range);
        -- Write Port
        Wr_Addr        : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        Wr_Ena         : in    tmr_sl_t(Tmr_g'range);
        Wr_Data        : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        -- Read Port
        Rd_Addr        : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        Rd_Ena         : in    tmr_sl_t(Tmr_g'range);
        Rd_Data        : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Rd_Valid       : out   tmr_sl_t(Tmr_g'range);
        Rd_EccSec      : out   tmr_sl_t(Tmr_g'range);
        Rd_EccDed      : out   tmr_sl_t(Tmr_g'range);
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
architecture rtl of osh_ft_ram_sdp_scrub_core is

    constant AddrWidth_c : positive := log2ceil(Depth_g);

    -- Muxed RAM request channels driven by the scrubber; mapped 1:1 onto the RAM's ports.
    signal Ram_Wr_Addr : tmr_slv_t(Tmr_g'range)(AddrWidth_c - 1 downto 0);
    signal Ram_Wr_Ena  : tmr_sl_t(Tmr_g'range);
    signal Ram_Wr_Data : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
    signal Ram_Rd_Addr : tmr_slv_t(Tmr_g'range)(AddrWidth_c - 1 downto 0);
    signal Ram_Rd_Ena  : tmr_sl_t(Tmr_g'range);

    -- RAM read outputs from osh_ft_ram_sdp; forwarded to the user and observed by the scrubber,
    -- which masks its own read cycles to produce the user-facing Rd_Valid.
    signal Ram_Rd_Data   : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
    signal Ram_Rd_EccSec : tmr_sl_t(Tmr_g'range);
    signal Ram_Rd_EccDed : tmr_sl_t(Tmr_g'range);
    signal Ram_Rd_Valid  : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_ft_ram_sdp_scrub_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -- Opportunistic scrubber + arbitration. The user write/read ports feed the scrubber's channels;
    -- its muxed RAM channels map 1:1 onto the RAM ports below.
    i_scrubber : entity work.osh_ft_private_scrubber_core
        generic map (
            Depth_g            => Depth_g,
            Width_g            => Width_g,
            TotalReadLatency_g => RamRdLatency_g + EccPipeline_g,
            ScrubClkHz_g       => ScrubClkHz_g,
            ScrubPeriod_g      => ScrubPeriod_g,
            Tmr_g              => Tmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            Scrub_Enable   => Scrub_Enable,
            User_Wr_Addr   => Wr_Addr,
            User_Wr_Ena    => Wr_Ena,
            User_Wr_Data   => Wr_Data,
            User_Rd_Addr   => Rd_Addr,
            User_Rd_Ena    => Rd_Ena,
            Ram_Wr_Addr    => Ram_Wr_Addr,
            Ram_Wr_Ena     => Ram_Wr_Ena,
            Ram_Wr_Data    => Ram_Wr_Data,
            Ram_Rd_Addr    => Ram_Rd_Addr,
            Ram_Rd_Ena     => Ram_Rd_Ena,
            -- SinglePortRam_g defaults false: 1:1 channels used, collapsed Ram_Addr unused.
            Ram_Addr       => open,
            Ram_Rd_Data    => Ram_Rd_Data,
            Ram_Rd_EccSec  => Ram_Rd_EccSec,
            Ram_Rd_EccDed  => Ram_Rd_EccDed,
            Ram_Rd_Valid   => Ram_Rd_Valid,
            User_Rd_Valid  => Rd_Valid,
            Scrub_EccSec   => Scrub_EccSec,
            Scrub_EccDed   => Scrub_EccDed,
            Scrub_PassDone => Scrub_PassDone,
            Scrub_Overrun  => Scrub_Overrun
        );

    -- Inner ECC-protected SDP RAM; sync-only (IsAsync_g => false) for single-clock scrubbing.
    i_ram_sdp : entity work.osh_ft_ram_sdp_core
        generic map (
            Depth_g        => Depth_g,
            Width_g        => Width_g,
            IsAsync_g      => false,
            RamRdLatency_g => RamRdLatency_g,
            RamStyle_g     => RamStyle_g,
            RamBehavior_g  => RamBehavior_g,
            EccPipeline_g  => EccPipeline_g,
            Tmr_g          => Tmr_g,
            RamTmr_g       => RamTmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            Rd_Clk         => '0',
            Rd_Rst         => (others => '0'),
            Wr_Addr        => Ram_Wr_Addr,
            Wr_Ena         => Ram_Wr_Ena,
            Wr_Data        => Ram_Wr_Data,
            Rd_Addr        => Ram_Rd_Addr,
            Rd_Ena         => Ram_Rd_Ena,
            Rd_Data        => Ram_Rd_Data,
            Rd_Valid       => Ram_Rd_Valid,
            Rd_EccSec      => Ram_Rd_EccSec,
            Rd_EccDed      => Ram_Rd_EccDed,
            ErrInj_BitFlip => ErrInj_BitFlip,
            ErrInj_Valid   => ErrInj_Valid
        );

    g_copy : for copy in Tmr_g'range generate

        -- Forward decoder outputs (the masked user Rd_Valid comes from the scrubber above).
        Rd_Data(copy)   <= Ram_Rd_Data(copy);
        Rd_EccSec(copy) <= Ram_Rd_EccSec(copy);
        Rd_EccDed(copy) <= Ram_Rd_EccDed(copy);

    end generate;

end architecture;

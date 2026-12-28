---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC-protected simple dual-port RAM using SECDED (Single Error Correction,
-- Double Error Detection) Hamming code. Wraps osh_base_ram_sdp with a wider
-- internal word to store parity bits alongside data. The ECC is transparent
-- to the user: data is encoded on write and decoded/corrected on read.
--
-- For an opportunistic background memory scrubber, use osh_ft_ram_sdp_scrub
-- (separate entity, sync-only).
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/ft/olo_ft_ram_sdp.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_ram_sdp.
-- Wrappers:
--   osh_ft_ram_sdp                   plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_ram_sdp_dtmr              ports with suffix _0/_1/_2, distributed TMR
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
entity osh_ft_ram_sdp_core is
    generic (
        Depth_g        : positive;
        Width_g        : positive;
        IsAsync_g      : boolean              := false;
        RamRdLatency_g : positive             := 1;
        RamStyle_g     : string               := "auto";
        RamBehavior_g  : string               := "RBW";
        EccPipeline_g  : natural range 0 to 2 := 0;
        Tmr_g          : tmr_mode_t           := TmrNone_c;
        RamTmr_g       : boolean              := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Clock and Reset
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        Rd_Clk         : in    std_logic                                                      := '0';
        Rd_Rst         : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        -- Write Port
        Wr_Addr        : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        Wr_Ena         : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        Wr_Data        : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        -- Read Port
        Rd_Addr        : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        Rd_Ena         : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        Rd_Data        : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Rd_Valid       : out   tmr_sl_t(Tmr_g'range);
        Rd_EccSec      : out   tmr_sl_t(Tmr_g'range);
        Rd_EccDed      : out   tmr_sl_t(Tmr_g'range);
        -- Error Injection
        ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0) := (others => (others => '0'));
        ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_ram_sdp_core is

    constant CodewordWidth_c : positive := eccCodewordWidth(Width_g);

    -- Read-clock muxing: in async mode use the user-supplied Rd_Clk / Rd_Rst, otherwise share
    -- the write clock + reset.
    signal RdClk : std_logic;
    signal RdRst : tmr_sl_t(Tmr_g'range);

    -- Codec / RAM datapath
    signal Wr_Codeword  : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal Rd_Codeword  : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal Ram_Rd_Valid : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_ft_ram_sdp_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -- Read clock / reset selection
    g_async : if IsAsync_g generate
        RdClk <= Rd_Clk;
        RdRst <= Rd_Rst;
    end generate;

    g_sync : if not IsAsync_g generate
        RdClk <= Clk;
        RdRst <= Rst;
    end generate;

    -- Encode write data. UseReady_g=false because the RAM never backpressures the encoder.
    i_enc : entity work.osh_ft_ecc_encode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => 0,
            UseReady_g => false,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            In_Valid       => Wr_Ena,
            In_Ready       => open,
            In_Data        => Wr_Data,
            Out_Valid      => open,
            Out_Ready      => (others => '1'),
            Out_Codeword   => Wr_Codeword,
            ErrInj_BitFlip => ErrInj_BitFlip,
            ErrInj_Valid   => ErrInj_Valid
        );

    -- Internal RAM with codeword-wide word. Rd_Valid pulses RamRdLatency_g cycles after Rd_Ena,
    -- aligned with Rd_Codeword arriving at the read port -- feeds the decoder's In_Valid.
    i_ram : entity work.osh_base_ram_sdp_core
        generic map (
            Depth_g       => Depth_g,
            Width_g       => CodewordWidth_c,
            IsAsync_g     => IsAsync_g,
            RdLatency_g   => RamRdLatency_g,
            RamStyle_g    => RamStyle_g,
            RamBehavior_g => RamBehavior_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk      => Clk,
            Rst      => Rst,
            Wr_Addr  => Wr_Addr,
            Wr_Ena   => Wr_Ena,
            Wr_Data  => Wr_Codeword,
            Rd_Clk   => Rd_Clk,
            Rd_Rst   => Rd_Rst,
            Rd_Addr  => Rd_Addr,
            Rd_Ena   => Rd_Ena,
            Rd_Data  => Rd_Codeword,
            Rd_Valid => Ram_Rd_Valid
        );

    -- Decode read data (with optional pipeline). The decoder absorbs the EccPipeline_g portion of
    -- the read-valid path natively.
    i_dec : entity work.osh_ft_ecc_decode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => EccPipeline_g,
            UseReady_g => false,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => RdClk,
            Rst            => RdRst,
            In_Valid       => Ram_Rd_Valid,
            In_Ready       => open,
            In_Codeword    => Rd_Codeword,
            Out_Valid      => Rd_Valid,
            Out_Ready      => (others => '1'),
            Out_Data       => Rd_Data,
            Out_EccSec     => Rd_EccSec,
            Out_EccDed     => Rd_EccDed,
            ErrInj_BitFlip => (others => (others => '0')),
            ErrInj_Valid   => (others => '0')
        );

end architecture;

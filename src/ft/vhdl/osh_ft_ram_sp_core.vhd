---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC-protected single port RAM using SECDED (Single Error Correction,
-- Double Error Detection) Hamming code. Wraps osh_base_ram_sp with a wider
-- internal word to store parity bits alongside data. The ECC is transparent
-- to the user: data is encoded on write and decoded/corrected on read.
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/ft/olo_ft_ram_sp.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_ram_sp.
-- Wrappers:
--   osh_ft_ram_sp                    plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_ram_sp_dtmr               ports with suffix _0/_1/_2, distributed TMR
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
entity osh_ft_ram_sp_core is
    generic (
        Depth_g        : positive;
        Width_g        : positive;
        RamRdLatency_g : positive             := 1;
        RamStyle_g     : string               := "auto";
        RamBehavior_g  : string               := "RBW";
        EccPipeline_g  : natural range 0 to 2 := 0;
        AsyncReset_g   : boolean              := false;
        ResetAll_g     : boolean              := false;
        Tmr_g          : tmr_mode_t           := TmrNone_c;
        RamTmr_g       : boolean              := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Clock and Reset
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        -- FT RAM Port
        Addr           : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        WrEna          : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        WrData         : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        RdEna          : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        RdData         : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        RdValid        : out   tmr_sl_t(Tmr_g'range);
        RdEccSec       : out   tmr_sl_t(Tmr_g'range);
        RdEccDed       : out   tmr_sl_t(Tmr_g'range);
        -- Error Injection
        ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0) := (others => (others => '0'));
        ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_ram_sp_core is

    constant CodewordWidth_c : positive := eccCodewordWidth(Width_g);

    signal Wr_Codeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal Rd_Codeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal Rd_Valid    : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_ft_ram_sp_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -- Encode write data
    i_enc : entity work.osh_ft_ecc_encode_core
        generic map (
            Width_g      => Width_g,
            Pipeline_g   => 0,
            UseReady_g   => false,
            AsyncReset_g => AsyncReset_g,
            ResetAll_g   => ResetAll_g,
            Tmr_g        => Tmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            In_Valid       => WrEna,
            In_Ready       => open,
            In_Data        => WrData,
            Out_Valid      => open,
            Out_Ready      => (others => '1'),
            Out_Codeword   => Wr_Codeword,
            ErrInj_BitFlip => ErrInj_BitFlip,
            ErrInj_Valid   => ErrInj_Valid
        );

    -- Internal RAM with codeword-wide word.
    i_ram : entity work.osh_base_ram_sp_core
        generic map (
            Depth_g       => Depth_g,
            Width_g       => CodewordWidth_c,
            RdLatency_g   => RamRdLatency_g,
            RamStyle_g    => RamStyle_g,
            RamBehavior_g => RamBehavior_g,
            AsyncReset_g  => AsyncReset_g,
            ResetAll_g    => ResetAll_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk     => Clk,
            Rst     => Rst,
            Addr    => Addr,
            WrEna   => WrEna,
            WrData  => Wr_Codeword,
            RdEna   => RdEna,
            RdData  => Rd_Codeword,
            RdValid => Rd_Valid
        );

    -- Decode read data (with optional pipeline)
    i_dec : entity work.osh_ft_ecc_decode_core
        generic map (
            Width_g      => Width_g,
            Pipeline_g   => EccPipeline_g,
            UseReady_g   => false,
            AsyncReset_g => AsyncReset_g,
            ResetAll_g   => ResetAll_g,
            Tmr_g        => Tmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            In_Valid       => Rd_Valid,
            In_Ready       => open,
            In_Codeword    => Rd_Codeword,
            Out_Valid      => RdValid,
            Out_Ready      => (others => '1'),
            Out_Data       => RdData,
            Out_EccSec     => RdEccSec,
            Out_EccDed     => RdEccDed,
            ErrInj_BitFlip => (others => (others => '0')),
            ErrInj_Valid   => (others => '0')
        );

end architecture;

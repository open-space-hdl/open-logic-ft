---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC-protected true dual port RAM using SECDED (Single Error Correction,
-- Double Error Detection) Hamming code. Wraps osh_base_ram_tdp with a wider
-- internal word to store parity bits alongside data. The ECC is transparent
-- to the user: data is encoded on write and decoded/corrected on read.
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/ft/olo_ft_ram_tdp.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_ram_tdp.
-- Wrappers:
--   osh_ft_ram_tdp                   plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_ram_tdp_dtmr              ports with suffix _0/_1/_2, distributed TMR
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
entity osh_ft_ram_tdp_core is
    generic (
        Depth_g        : positive;
        Width_g        : positive;
        RamRdLatency_g : positive             := 1;
        RamStyle_g     : string               := "auto";
        RamBehavior_g  : string               := "RBW";
        EccPipeline_g  : natural range 0 to 2 := 0;
        Tmr_g          : tmr_mode_t           := TmrNone_c;
        RamTmr_g       : boolean              := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Port A
        A_Clk            : in    std_logic;
        A_Rst            : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        A_Addr           : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        A_WrEna          : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        A_WrData         : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0)                   := (others => (others => '0'));
        A_RdEna          : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        A_RdData         : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        A_RdValid        : out   tmr_sl_t(Tmr_g'range);
        A_RdEccSec       : out   tmr_sl_t(Tmr_g'range);
        A_RdEccDed       : out   tmr_sl_t(Tmr_g'range);
        A_ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0) := (others => (others => '0'));
        A_ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        -- Port B
        B_Clk            : in    std_logic;
        B_Rst            : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        B_Addr           : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        B_WrEna          : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        B_WrData         : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0)                   := (others => (others => '0'));
        B_RdEna          : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        B_RdData         : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        B_RdValid        : out   tmr_sl_t(Tmr_g'range);
        B_RdEccSec       : out   tmr_sl_t(Tmr_g'range);
        B_RdEccDed       : out   tmr_sl_t(Tmr_g'range);
        B_ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0) := (others => (others => '0'));
        B_ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_ram_tdp_core is

    constant CodewordWidth_c : positive := eccCodewordWidth(Width_g);

    signal A_WrCodeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal A_RdCodeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal B_WrCodeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal B_RdCodeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);

    -- Read-valid signals from the inner RAM, one per port. osh_base_ram_tdp derives RdValid from
    -- RdEna (the RAM always reads; A_RdEna/B_RdEna only gate the valid), so these pulse RdLatency
    -- cycles after the corresponding port's RdEna. Feeds the matching decode entity's In_Valid
    -- directly; the decoder absorbs EccPipeline_g cycles internally via its Out_Valid.
    signal A_RamRdValid : tmr_sl_t(Tmr_g'range);
    signal B_RamRdValid : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_ft_ram_tdp_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -----------------------------------------------------------------------------------------------
    -- Port A
    -----------------------------------------------------------------------------------------------
    i_enc_a : entity work.osh_ft_ecc_encode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => 0,
            UseReady_g => false,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => A_Clk,
            Rst            => A_Rst,
            In_Valid       => A_WrEna,
            In_Ready       => open,
            In_Data        => A_WrData,
            Out_Valid      => open,
            Out_Ready      => (others => '1'),
            Out_Codeword   => A_WrCodeword,
            ErrInj_BitFlip => A_ErrInj_BitFlip,
            ErrInj_Valid   => A_ErrInj_Valid
        );

    i_dec_a : entity work.osh_ft_ecc_decode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => EccPipeline_g,
            UseReady_g => false,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => A_Clk,
            Rst            => A_Rst,
            In_Valid       => A_RamRdValid,
            In_Ready       => open,
            In_Codeword    => A_RdCodeword,
            Out_Valid      => A_RdValid,
            Out_Ready      => (others => '1'),
            Out_Data       => A_RdData,
            Out_EccSec     => A_RdEccSec,
            Out_EccDed     => A_RdEccDed,
            ErrInj_BitFlip => (others => (others => '0')),
            ErrInj_Valid   => (others => '0')
        );

    -----------------------------------------------------------------------------------------------
    -- Port B
    -----------------------------------------------------------------------------------------------
    i_enc_b : entity work.osh_ft_ecc_encode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => 0,
            UseReady_g => false,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => B_Clk,
            Rst            => B_Rst,
            In_Valid       => B_WrEna,
            In_Ready       => open,
            In_Data        => B_WrData,
            Out_Valid      => open,
            Out_Ready      => (others => '1'),
            Out_Codeword   => B_WrCodeword,
            ErrInj_BitFlip => B_ErrInj_BitFlip,
            ErrInj_Valid   => B_ErrInj_Valid
        );

    i_dec_b : entity work.osh_ft_ecc_decode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => EccPipeline_g,
            UseReady_g => false,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => B_Clk,
            Rst            => B_Rst,
            In_Valid       => B_RamRdValid,
            In_Ready       => open,
            In_Codeword    => B_RdCodeword,
            Out_Valid      => B_RdValid,
            Out_Ready      => (others => '1'),
            Out_Data       => B_RdData,
            Out_EccSec     => B_RdEccSec,
            Out_EccDed     => B_RdEccDed,
            ErrInj_BitFlip => (others => (others => '0')),
            ErrInj_Valid   => (others => '0')
        );

    -----------------------------------------------------------------------------------------------
    -- Internal RAM with codeword-wide word
    -----------------------------------------------------------------------------------------------
    i_ram : entity work.osh_base_ram_tdp_core
        generic map (
            Depth_g       => Depth_g,
            Width_g       => CodewordWidth_c,
            RdLatency_g   => RamRdLatency_g,
            RamStyle_g    => RamStyle_g,
            RamBehavior_g => RamBehavior_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            A_Clk     => A_Clk,
            A_Rst     => A_Rst,
            A_Addr    => A_Addr,
            A_WrEna   => A_WrEna,
            A_WrData  => A_WrCodeword,
            A_RdEna   => A_RdEna,
            A_RdData  => A_RdCodeword,
            A_RdValid => A_RamRdValid,
            B_Clk     => B_Clk,
            B_Rst     => B_Rst,
            B_Addr    => B_Addr,
            B_WrEna   => B_WrEna,
            B_WrData  => B_WrCodeword,
            B_RdEna   => B_RdEna,
            B_RdData  => B_RdCodeword,
            B_RdValid => B_RamRdValid
        );

end architecture;

---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC-protected asynchronous FIFO using SECDED (Single Error Correction, Double Error
-- Detection) Hamming code. Wraps osh_base_fifo_async with a wider internal word to store
-- parity bits alongside data. The ECC is transparent to the user: data is encoded on write
-- and decoded/corrected on read. The entity is intentionally free of output pipelining (see
-- documentation).
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/ft/olo_ft_fifo_async.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_fifo_async.
-- Wrappers:
--   osh_ft_fifo_async                plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_fifo_async_dtmr           ports with suffix _0/_1/_2, distributed TMR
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
entity osh_ft_fifo_async_core is
    generic (
        Width_g         : positive;
        Depth_g         : positive;
        AlmFullOn_g     : boolean               := false;
        AlmFullLevel_g  : natural               := 0;
        AlmEmptyOn_g    : boolean               := false;
        AlmEmptyLevel_g : natural               := 0;
        RamStyle_g      : string                := "auto";
        RamBehavior_g   : string                := "RBW";
        ReadyRstState_g : std_logic             := '1';
        Optimization_g  : string                := "SPEED";
        SyncStages_g    : positive range 2 to 4 := 2;
        Tmr_g           : tmr_mode_t            := TmrNone_c;
        RamTmr_g        : boolean               := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Input interface
        In_Clk            : in    std_logic;
        In_Rst            : in    tmr_sl_t(Tmr_g'range);
        In_RstOut         : out   tmr_sl_t(Tmr_g'range);
        In_Data           : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Valid          : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        In_Ready          : out   tmr_sl_t(Tmr_g'range);
        In_Full           : out   tmr_sl_t(Tmr_g'range);
        In_Empty          : out   tmr_sl_t(Tmr_g'range);
        In_AlmFull        : out   tmr_sl_t(Tmr_g'range);
        In_AlmEmpty       : out   tmr_sl_t(Tmr_g'range);
        In_Level          : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g + 1) - 1 downto 0);
        -- Output Interface
        Out_Clk           : in    std_logic;
        Out_Rst           : in    tmr_sl_t(Tmr_g'range);
        Out_RstOut        : out   tmr_sl_t(Tmr_g'range);
        Out_Data          : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Valid         : out   tmr_sl_t(Tmr_g'range);
        Out_Ready         : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        Out_EccSec        : out   tmr_sl_t(Tmr_g'range);
        Out_EccDed        : out   tmr_sl_t(Tmr_g'range);
        Out_Full          : out   tmr_sl_t(Tmr_g'range);
        Out_Empty         : out   tmr_sl_t(Tmr_g'range);
        Out_AlmFull       : out   tmr_sl_t(Tmr_g'range);
        Out_AlmEmpty      : out   tmr_sl_t(Tmr_g'range);
        Out_Level         : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g + 1) - 1 downto 0);
        -- Error injection (independent of the data handshake, on the input clock domain)
        In_ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0) := (others => (others => '0'));
        In_ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_fifo_async_core is

    constant CodewordWidth_c : positive := eccCodewordWidth(Width_g);

    -- Encoder -> FIFO interface (input clock domain)
    signal EncOut_Codeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal EncOut_Valid    : tmr_sl_t(Tmr_g'range);
    signal EncOut_Ready    : tmr_sl_t(Tmr_g'range);

    -- FIFO -> decoder interface (output clock domain)
    signal FifoOut_Codeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal FifoOut_Valid    : tmr_sl_t(Tmr_g'range);
    signal FifoOut_Ready    : tmr_sl_t(Tmr_g'range);

    -- Resets of both clock domains, crossed by the FIFO
    signal In_RstOut_I  : tmr_sl_t(Tmr_g'range);
    signal Out_RstOut_I : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_ft_fifo_async_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -- Encoder (input clock domain). The codec owns the injection latch.
    i_enc : entity work.osh_ft_ecc_encode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => 0,
            UseReady_g => true,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => In_Clk,
            Rst            => In_RstOut_I,
            In_Valid       => In_Valid,
            In_Ready       => In_Ready,
            In_Data        => In_Data,
            Out_Valid      => EncOut_Valid,
            Out_Ready      => EncOut_Ready,
            Out_Codeword   => EncOut_Codeword,
            ErrInj_BitFlip => In_ErrInj_BitFlip,
            ErrInj_Valid   => In_ErrInj_Valid
        );

    -- Asynchronous FIFO storing the codeword
    i_fifo : entity work.osh_base_fifo_async_core
        generic map (
            Width_g         => CodewordWidth_c,
            Depth_g         => Depth_g,
            AlmFullOn_g     => AlmFullOn_g,
            AlmFullLevel_g  => AlmFullLevel_g,
            AlmEmptyOn_g    => AlmEmptyOn_g,
            AlmEmptyLevel_g => AlmEmptyLevel_g,
            RamStyle_g      => RamStyle_g,
            RamBehavior_g   => RamBehavior_g,
            ReadyRstState_g => ReadyRstState_g,
            Optimization_g  => Optimization_g,
            SyncStages_g    => SyncStages_g,
            Tmr_g           => Tmr_g,
            RamTmr_g        => RamTmr_g
        )
        port map (
            In_Clk       => In_Clk,
            In_Rst       => In_Rst,
            In_RstOut    => In_RstOut_I,
            In_Data      => EncOut_Codeword,
            In_Valid     => EncOut_Valid,
            In_Ready     => EncOut_Ready,
            In_Full      => In_Full,
            In_Empty     => In_Empty,
            In_AlmFull   => In_AlmFull,
            In_AlmEmpty  => In_AlmEmpty,
            In_Level     => In_Level,
            Out_Clk      => Out_Clk,
            Out_Rst      => Out_Rst,
            Out_RstOut   => Out_RstOut_I,
            Out_Data     => FifoOut_Codeword,
            Out_Valid    => FifoOut_Valid,
            Out_Ready    => FifoOut_Ready,
            Out_Full     => Out_Full,
            Out_Empty    => Out_Empty,
            Out_AlmFull  => Out_AlmFull,
            Out_AlmEmpty => Out_AlmEmpty,
            Out_Level    => Out_Level
        );

    g_copy : for copy in Tmr_g'range generate

        In_RstOut(copy)  <= In_RstOut_I(copy);
        Out_RstOut(copy) <= Out_RstOut_I(copy);

    end generate;

    -- Decoder (output clock domain)
    i_dec : entity work.osh_ft_ecc_decode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => 0,
            UseReady_g => true,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => Out_Clk,
            Rst            => Out_RstOut_I,
            In_Valid       => FifoOut_Valid,
            In_Ready       => FifoOut_Ready,
            In_Codeword    => FifoOut_Codeword,
            Out_Valid      => Out_Valid,
            Out_Ready      => Out_Ready,
            Out_Data       => Out_Data,
            Out_EccSec     => Out_EccSec,
            Out_EccDed     => Out_EccDed,
            ErrInj_BitFlip => (others => (others => '0')),
            ErrInj_Valid   => (others => '0')
        );

end architecture;

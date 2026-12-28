---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC-protected synchronous FIFO with stream interfaces only (no levels, no status flags) and an
-- optional pipeline in the ECC decoder. Private building block of the ft AXI masters.
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/ft/olo_ft_private_fifo_stream.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_private_fifo_stream.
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
    use work.osh_ft_pkg_ecc.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_ft_private_fifo_stream_core is
    generic (
        Width_g       : positive;
        Depth_g       : positive;
        EccPipeline_g : natural range 0 to 2 := 0;
        RamStyle_g    : string               := "auto";
        RamBehavior_g : string               := "RBW";
        Tmr_g         : tmr_mode_t           := TmrNone_c;
        RamTmr_g      : boolean              := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Ports
        Clk               : in    std_logic;
        Rst               : in    tmr_sl_t(Tmr_g'range);
        -- Input Data
        In_Data           : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Valid          : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        In_Ready          : out   tmr_sl_t(Tmr_g'range);
        -- Output Data
        Out_Data          : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Valid         : out   tmr_sl_t(Tmr_g'range);
        Out_Ready         : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        Out_EccSec        : out   tmr_sl_t(Tmr_g'range);
        Out_EccDed        : out   tmr_sl_t(Tmr_g'range);
        -- Error injection (independent of the data handshake)
        In_ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0) := (others => (others => '0'));
        In_ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_private_fifo_stream_core is

    constant CodewordWidth_c : positive := eccCodewordWidth(Width_g);

    signal EncOut_Codeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal EncOut_Valid    : tmr_sl_t(Tmr_g'range);
    signal EncOut_Ready    : tmr_sl_t(Tmr_g'range);

    signal FifoOut_Codeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal FifoOut_Valid    : tmr_sl_t(Tmr_g'range);
    signal FifoOut_Ready    : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_ft_private_fifo_stream_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -- Combinational encoder: the input side behaves like osh_base_fifo_sync
    i_enc : entity work.osh_ft_ecc_encode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => 0,
            UseReady_g => true,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            In_Valid       => In_Valid,
            In_Ready       => In_Ready,
            In_Data        => In_Data,
            Out_Valid      => EncOut_Valid,
            Out_Ready      => EncOut_Ready,
            Out_Codeword   => EncOut_Codeword,
            ErrInj_BitFlip => In_ErrInj_BitFlip,
            ErrInj_Valid   => In_ErrInj_Valid
        );

    i_fifo : entity work.osh_base_fifo_sync_core
        generic map (
            Width_g       => CodewordWidth_c,
            Depth_g       => Depth_g,
            RamStyle_g    => RamStyle_g,
            RamBehavior_g => RamBehavior_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Data   => EncOut_Codeword,
            In_Valid  => EncOut_Valid,
            In_Ready  => EncOut_Ready,
            Out_Data  => FifoOut_Codeword,
            Out_Valid => FifoOut_Valid,
            Out_Ready => FifoOut_Ready
        );

    -- Decoder with EccPipeline_g register stages: the ECC flags travel with their word
    i_dec : entity work.osh_ft_ecc_decode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => EccPipeline_g,
            UseReady_g => true,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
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

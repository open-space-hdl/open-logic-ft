---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC-protected synchronous packet FIFO using SECDED (Single Error Correction,
-- Double Error Detection) Hamming code. Wraps osh_base_fifo_packet with a wider
-- internal word to store parity bits alongside data. The ECC is transparent
-- to the user: data is encoded on write and decoded/corrected on read.
-- Note that FeatureSet_g=DROP_ONLY is not supported for fault-tolerance reasons
-- and that the entity is intentionally free of output pipelining
-- (see documentation).
--
-- Documentation of the original module:
-- https://github.com/open-logic/open-logic/blob/main/doc/ft/olo_ft_fifo_packet.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_fifo_packet.
-- Wrappers:
--   osh_ft_fifo_packet               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_fifo_packet_dtmr          ports with suffix _0/_1/_2, distributed TMR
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
entity osh_ft_fifo_packet_core is
    generic (
        Width_g            : positive;
        Depth_g            : positive;
        FeatureSet_g       : string                            := "FULL";
        RamStyle_g         : string                            := "auto";
        RamBehavior_g      : string                            := "RBW";
        SmallRamStyle_g    : string                            := "registers";
        SmallRamBehavior_g : string                            := "same";
        MaxPackets_g       : positive range 2 to positive'high := 17;
        Tmr_g              : tmr_mode_t                        := TmrNone_c;
        RamTmr_g           : boolean                           := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Ports
        Clk               : in    std_logic;
        Rst               : in    tmr_sl_t(Tmr_g'range);
        -- Input Data
        In_Valid          : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        In_Ready          : out   tmr_sl_t(Tmr_g'range);
        In_Data           : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Last           : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        In_Drop           : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        In_IsDropped      : out   tmr_sl_t(Tmr_g'range);
        -- Output Data
        Out_Valid         : out   tmr_sl_t(Tmr_g'range);
        Out_Ready         : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        Out_Data          : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Size          : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g + 1) - 1 downto 0);
        Out_Last          : out   tmr_sl_t(Tmr_g'range);
        Out_Next          : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        Out_Repeat        : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        Out_EccSec        : out   tmr_sl_t(Tmr_g'range);
        Out_EccDed        : out   tmr_sl_t(Tmr_g'range);
        -- Status
        PacketLevel       : out   tmr_slv_t(Tmr_g'range)(log2ceil(MaxPackets_g + 1) - 1 downto 0);
        FreeWords         : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g + 1) - 1 downto 0);
        -- Error injection (independent of the data handshake)
        In_ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0) := (others => (others => '0'));
        In_ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_fifo_packet_core is

    constant EntityName_c    : string   := "osh_ft_fifo_packet";
    constant CodewordWidth_c : positive := eccCodewordWidth(Width_g);
    constant SizeWidth_c     : positive := log2ceil(Depth_g + 1);

    -- Encoder -> FIFO
    signal EncOut_Codeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal EncOut_Valid    : tmr_sl_t(Tmr_g'range);
    signal EncOut_Ready    : tmr_sl_t(Tmr_g'range);

    -- FIFO -> decoder
    signal Fifo_OutData  : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal Fifo_OutValid : tmr_sl_t(Tmr_g'range);
    signal Fifo_OutReady : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_ft_fifo_packet_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    -- In DROP_ONLY mode the base FIFO stores the In_Last flag inside the main RAM, where it is
    -- not covered by the ECC parity. Only the feature sets that keep the main RAM a pure ECC
    -- codeword (packet boundaries in the separate small FIFO) are supported.
    assert not compareNoCase(FeatureSet_g, "drop_only")
        report errorMessage(EntityName_c, "FeatureSet_g=DROP_ONLY is not supported " &
               "(In_Last would be stored in RAM outside the ECC codeword). " &
               "Use FULL or DROP_SKIP_ONLY.")
        severity error;

    -- Encoder: codec owns the injection latch. AXI-S handshake propagates user In_Valid/In_Ready
    -- through to the FIFO's In_Valid/In_Ready.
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

    -- Base packet FIFO with wider codeword width
    i_fifo : entity work.osh_base_fifo_packet_core
        generic map (
            Width_g            => CodewordWidth_c,
            Depth_g            => Depth_g,
            FeatureSet_g       => FeatureSet_g,
            RamStyle_g         => RamStyle_g,
            RamBehavior_g      => RamBehavior_g,
            SmallRamStyle_g    => SmallRamStyle_g,
            SmallRamBehavior_g => SmallRamBehavior_g,
            MaxPackets_g       => MaxPackets_g,
            Tmr_g              => Tmr_g,
            RamTmr_g           => RamTmr_g
        )
        port map (
            Clk          => Clk,
            Rst          => Rst,
            In_Valid     => EncOut_Valid,
            In_Ready     => EncOut_Ready,
            In_Data      => EncOut_Codeword,
            In_Last      => In_Last,
            In_Drop      => In_Drop,
            In_IsDropped => In_IsDropped,
            Out_Valid    => Fifo_OutValid,
            Out_Ready    => Fifo_OutReady,
            Out_Data     => Fifo_OutData,
            Out_Size     => Out_Size,
            Out_Last     => Out_Last,
            Out_Next     => Out_Next,
            Out_Repeat   => Out_Repeat,
            PacketLevel  => PacketLevel,
            FreeWords    => FreeWords
        );

    -- Decoder. Combinational by design so that the read-side control (Out_Next, Out_Repeat) and
    -- the status act on the beat the user actually observes, see documentation.
    i_dec : entity work.osh_ft_ecc_decode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => 0,
            UseReady_g => true,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            In_Valid       => Fifo_OutValid,
            In_Ready       => Fifo_OutReady,
            In_Codeword    => Fifo_OutData,
            Out_Valid      => Out_Valid,
            Out_Ready      => Out_Ready,
            Out_Data       => Out_Data,
            Out_EccSec     => Out_EccSec,
            Out_EccDed     => Out_EccDed,
            ErrInj_BitFlip => (others => (others => '0')),
            ErrInj_Valid   => (others => '0')
        );

end architecture;

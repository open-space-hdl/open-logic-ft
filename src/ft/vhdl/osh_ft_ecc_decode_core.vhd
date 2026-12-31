---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC decoder entity. Wraps the SECDED decode functions from osh_ft_pkg_ecc
-- (eccSyndromeAndParity, eccCorrectData, eccSecError, eccDedError) into a
-- reusable, optionally pipelined entity that is also accessible from Verilog.
-- Single-bit errors are corrected; double-bit errors are detected. The entity
-- exposes an AXI4-Stream handshake (In_Valid/In_Ready,
-- Out_Valid/Out_Ready) for the data path and a separate error-injection port
-- group (ErrInj_BitFlip + ErrInj_Valid) that is independent of the data
-- handshake. The injection pattern is XORed into the codeword before decode.
--
-- Documentation: doc/ft/osh_ft_ecc_decode.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_ecc_decode of Open Logic.
-- Wrappers:
--   osh_ft_ecc_decode                plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_ecc_decode_dtmr           ports with suffix _0/_1/_2, distributed TMR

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
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_ft_ecc_decode_core is
    generic (
        Width_g      : positive;
        Pipeline_g   : natural range 0 to 2 := 0;
        UseReady_g   : boolean              := true;
        AsyncReset_g : boolean              := false;
        ResetAll_g   : boolean              := false;
        Tmr_g        : tmr_mode_t           := TmrNone_c
    );
    port (
        -- Clock and Reset
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range);
        -- Input (AXI4-Stream sink)
        In_Valid       : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        In_Ready       : out   tmr_sl_t(Tmr_g'range);
        In_Codeword    : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0);
        -- Output (AXI4-Stream source)
        Out_Valid      : out   tmr_sl_t(Tmr_g'range);
        Out_Ready      : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        Out_Data       : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_EccSec     : out   tmr_sl_t(Tmr_g'range);
        Out_EccDed     : out   tmr_sl_t(Tmr_g'range);
        -- Error injection
        ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0) := (others => (others => '0'));
        ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_ecc_decode_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    constant CodewordWidth_c : positive := eccCodewordWidth(Width_g);
    constant ParityBits_c    : positive := eccParityBits(Width_g);
    constant SynParWidth_c   : positive := ParityBits_c + 1; -- includes overall parity bit
    constant PayloadWidth_c  : positive := Width_g + 2;      -- {Data, Sec, Ded}
    constant Stage1Width_c   : positive := CodewordWidth_c + SynParWidth_c;

    -- Distribute Pipeline_g across the two pl_stage instances. Stages2 (the output register)
    -- is preferred first because a single output register already breaks the codec-to-downstream
    -- path; Stages1 (between syndrome and correction) is added only at Pipeline_g=2 to split
    -- the SECDED logic into syndrome and correction halves for very tight timing.
    --   Pipeline_g=0 -> (Stages1=0, Stages2=0)   pure combinational
    --   Pipeline_g=1 -> (Stages1=0, Stages2=1)   single register at the output
    --   Pipeline_g=2 -> (Stages1=1, Stages2=1)   register between syndrome and correction, plus output
    constant Stages1_c : natural := choose(Pipeline_g >= 2, 1, 0);
    constant Stages2_c : natural := choose(Pipeline_g >= 1, 1, 0);

    -- *** Two Process Method ***
    type TwoProcess_r is record
        ErrInjPending : std_logic_vector(CodewordWidth_c - 1 downto 0);
    end record;

    constant TwoProcessRst_c : TwoProcess_r := (ErrInjPending => (others => '0'));

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            ErrInjPending => tmrVote(Regs(0).ErrInjPending, Regs(1).ErrInjPending, Regs(2).ErrInjPending)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1) := (others => TwoProcessRst_c);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    signal ErrInj_Active : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal Injected      : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal In_Ready_i    : tmr_sl_t(Tmr_g'range);

    signal SynPar     : tmr_slv_t(Tmr_g'range)(SynParWidth_c - 1 downto 0);
    signal Stage1_In  : tmr_slv_t(Tmr_g'range)(Stage1Width_c - 1 downto 0);
    signal Stage1_Out : tmr_slv_t(Tmr_g'range)(Stage1Width_c - 1 downto 0);
    signal Stage1_Cw  : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);
    signal Stage1_Sp  : tmr_slv_t(Tmr_g'range)(SynParWidth_c - 1 downto 0);
    signal Mid_Valid  : tmr_sl_t(Tmr_g'range);
    signal Mid_Ready  : tmr_sl_t(Tmr_g'range);
    signal Stage2_In  : tmr_slv_t(Tmr_g'range)(PayloadWidth_c - 1 downto 0);
    signal Stage2_Out : tmr_slv_t(Tmr_g'range)(PayloadWidth_c - 1 downto 0);

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
    attribute preserve of r                   : signal is Keep_c;
    attribute dont_merge of r                 : signal is Keep_c;
    attribute syn_preserve of r               : signal is KeepInt_c;
    attribute syn_keep of r_vote, r_next      : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_ft_ecc_decode_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- Injection latch identical to osh_ft_ecc_encode
        ErrInj_Active(copy) <= ErrInj_BitFlip(copy) when ErrInj_Valid(copy) = '1' else r_vote(copy).ErrInjPending;

        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            c := r_vote(copy);
            v := c;

            if In_Valid(copy) = '1' and In_Ready_i(copy) = '1' then
                v.ErrInjPending := (others => '0');
            elsif ErrInj_Valid(copy) = '1' then
                v.ErrInjPending := ErrInj_BitFlip(copy);
            end if;

            r_next(copy) <= v;
        end process;

        -- XOR injection into the codeword before decode (simulates in-transit corruption)
        Injected(copy) <= In_Codeword(copy) xor ErrInj_Active(copy);

        -- Stage 1: combinational syndrome+parity, optionally register {codeword, synpar}.
        SynPar(copy)    <= eccSyndromeAndParity(Injected(copy), Width_g);
        Stage1_In(copy) <= Injected(copy) & SynPar(copy);

        Stage1_Cw(copy) <= Stage1_Out(copy)(Stage1Width_c - 1 downto SynParWidth_c);
        Stage1_Sp(copy) <= Stage1_Out(copy)(SynParWidth_c - 1 downto 0);

        -- Stage 2: combinational correction + SEC/DED, optionally register the output.
        Stage2_In(copy) <= eccCorrectData(Stage1_Cw(copy), Stage1_Sp(copy), Width_g) &
                           eccSecError(Stage1_Sp(copy)) &
                           eccDedError(Stage1_Sp(copy));

        Out_Data(copy)   <= Stage2_Out(copy)(PayloadWidth_c - 1 downto 2);
        Out_EccSec(copy) <= Stage2_Out(copy)(1);
        Out_EccDed(copy) <= Stage2_Out(copy)(0);

        In_Ready(copy) <= In_Ready_i(copy);

    end generate;

    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk, Rst) is
        begin
            if AsyncReset_g and Rst(Src_c) = '1' then
                r(i) <= TwoProcessRst_c;
            elsif rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if not AsyncReset_g and Rst(Src_c) = '1' then
                    r(i) <= TwoProcessRst_c;
                end if;
            end if;
        end process;

    end generate;

    i_pl1 : entity work.osh_base_pl_stage_core
        generic map (
            Width_g      => Stage1Width_c,
            Stages_g     => Stages1_c,
            UseReady_g   => UseReady_g,
            AsyncReset_g => AsyncReset_g,
            ResetAll_g   => ResetAll_g,
            Tmr_g        => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Valid  => In_Valid,
            In_Ready  => In_Ready_i,
            In_Data   => Stage1_In,
            Out_Valid => Mid_Valid,
            Out_Ready => Mid_Ready,
            Out_Data  => Stage1_Out
        );

    i_pl2 : entity work.osh_base_pl_stage_core
        generic map (
            Width_g      => PayloadWidth_c,
            Stages_g     => Stages2_c,
            UseReady_g   => UseReady_g,
            AsyncReset_g => AsyncReset_g,
            ResetAll_g   => ResetAll_g,
            Tmr_g        => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Valid  => Mid_Valid,
            In_Ready  => Mid_Ready,
            In_Data   => Stage2_In,
            Out_Valid => Out_Valid,
            Out_Ready => Out_Ready,
            Out_Data  => Stage2_Out
        );

end architecture;

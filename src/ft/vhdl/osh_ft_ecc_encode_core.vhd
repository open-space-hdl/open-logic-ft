---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC encoder entity. Wraps the SECDED encode function from osh_ft_pkg_ecc into
-- a reusable, optionally pipelined entity that is also accessible from Verilog.
-- The entity exposes an AXI4-Stream handshake (In_Valid/In_Ready,
-- Out_Valid/Out_Ready) for the data path and a separate error-injection port
-- group (ErrInj_BitFlip + ErrInj_Valid) that is independent of the data
-- handshake. The injection pattern is latched on ErrInj_Valid and applied to
-- the next accepted data beat (or directly when ErrInj_Valid coincides with
-- a completed In_Valid/In_Ready handshake).
--
-- Documentation: doc/ft/osh_ft_ecc_encode.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_ecc_encode of Open Logic.
-- Wrappers:
--   osh_ft_ecc_encode                plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_ecc_encode_dtmr           ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_ft_pkg_ecc.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_ft_ecc_encode_core is
    generic (
        Width_g      : positive;
        Pipeline_g   : natural range 0 to 1 := 0;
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
        In_Data        : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        -- Output (AXI4-Stream source)
        Out_Valid      : out   tmr_sl_t(Tmr_g'range);
        Out_Ready      : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        Out_Codeword   : out   tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0);
        -- Error injection
        ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0) := (others => (others => '0'));
        ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_ecc_encode_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    constant CodewordWidth_c : positive := eccCodewordWidth(Width_g);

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
        report "osh_ft_ecc_encode_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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

        -- Active flip pattern: latched value, with same-cycle ErrInj_BitFlip taking priority when
        -- ErrInj_Valid='1'.
        ErrInj_Active(copy) <= ErrInj_BitFlip(copy) when ErrInj_Valid(copy) = '1' else r_vote(copy).ErrInjPending;

        -- Injection latch: loaded on ErrInj_Valid, cleared on a completed input handshake.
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

        -- Combinational SECDED encode + injection
        Injected(copy) <= eccEncode(In_Data(copy)) xor ErrInj_Active(copy);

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

    -- Optional pipeline stage with AXI-S handshake (Stages_g=0 -> pass-through)
    i_pl : entity work.osh_base_pl_stage_core
        generic map (
            Width_g      => CodewordWidth_c,
            Stages_g     => Pipeline_g,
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
            In_Data   => Injected,
            Out_Valid => Out_Valid,
            Out_Ready => Out_Ready,
            Out_Data  => Out_Codeword
        );

end architecture;

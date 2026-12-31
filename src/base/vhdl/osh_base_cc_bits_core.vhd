---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic clock crossing that allows passing multple independent
-- single-bit signals from one clock domain to another one.
-- Double stage synchronizers are implemeted for each bit, including then
-- required attributes for correct synthesis
--
-- Documentation: doc/base/osh_base_cc_bits.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_cc_bits of Open Logic.
-- Wrappers:
--   osh_base_cc_bits                 plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_cc_bits_dtmr            ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_cc_bits_core is
    generic (
        Width_g      : positive              := 1;
        SyncStages_g : positive range 2 to 4 := 2;
        Tmr_g        : tmr_mode_t            := TmrNone_c
    );
    port (
        -- Input clock domain
        In_Clk   : in    std_logic;
        In_Rst   : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        In_Data  : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        -- Output clock domain
        Out_Clk  : in    std_logic;
        Out_Rst  : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        Out_Data : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture struct of osh_base_cc_bits_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    type SyncStages_t is array (0 to SyncStages_g - 2) of std_logic_vector(Width_g - 1 downto 0);

    -- Outputs of the synchronizer chains
    signal ChainOut : tmr_slv_t(0 to RegCopies_c - 1)(Width_g - 1 downto 0);

    -- Required to make clock name available for constraints
    signal In_Clk_Sig : std_logic;

    attribute dont_touch of In_Clk_Sig : signal is DontTouch_SuppressChanges_c;
    attribute keep of In_Clk_Sig       : signal is Keep_SuppressChanges_c;

    -- Voted values, one element per copy of the logic
    signal Out_Data_Vote : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);

    -- Synthesis attributes - keep the voted values apart (no effect without TMR)
    attribute dont_touch of Out_Data_Vote : signal is Keep_c;
    attribute syn_keep of Out_Data_Vote   : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_cc_bits_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    In_Clk_Sig <= In_Clk;

    -- *** Synchronizer chains ***
    -- There is one complete chain per copy of the registers. There is no logic between the registers of a
    -- chain, the chains are voted after the last stage. The copies can therefore arrive one cycle apart.
    g_chain : for i in 0 to RegCopies_c - 1 generate
        -- Copy of the logic that feeds this chain
        constant Src_c : natural := i mod Tmr_g'length;

        -- The names RegIn and Reg0 are used in the constraints file
        signal RegIn : std_logic_vector(Width_g - 1 downto 0) := (others => '0');
        signal Reg0  : std_logic_vector(Width_g - 1 downto 0) := (others => '0');
        signal RegN  : SyncStages_t                           := (others => (others => '0'));

        -- Synthesis attributes
        attribute shreg_extract of RegIn : signal is ShregExtract_SuppressExtraction_c;
        attribute shreg_extract of Reg0  : signal is ShregExtract_SuppressExtraction_c;
        attribute shreg_extract of RegN  : signal is ShregExtract_SuppressExtraction_c;
        attribute syn_srlstyle of RegIn : signal is SynSrlstyle_FlipFlops_c;
        attribute syn_srlstyle of Reg0  : signal is SynSrlstyle_FlipFlops_c;
        attribute syn_srlstyle of RegN  : signal is SynSrlstyle_FlipFlops_c;
        attribute dont_touch of RegIn : signal is Keep_c;
        attribute dont_touch of Reg0  : signal is Keep_c;
        attribute dont_touch of RegN  : signal is Keep_c;
        attribute dont_merge of RegIn : signal is DontMerge_SuppressChanges_c;
        attribute dont_merge of Reg0  : signal is DontMerge_SuppressChanges_c;
        attribute dont_merge of RegN  : signal is DontMerge_SuppressChanges_c;
        attribute preserve of RegIn : signal is Preserve_SuppressChanges_c;
        attribute preserve of Reg0  : signal is Preserve_SuppressChanges_c;
        attribute preserve of RegN  : signal is Preserve_SuppressChanges_c;
        attribute syn_preserve of RegIn : signal is SynPreserve_SuppressChanges_c;
        attribute syn_preserve of Reg0  : signal is SynPreserve_SuppressChanges_c;
        attribute syn_preserve of RegN  : signal is SynPreserve_SuppressChanges_c;
        attribute syn_keep of RegIn : signal is SynKeep_SuppressChanges_c;
        attribute syn_keep of Reg0  : signal is SynKeep_SuppressChanges_c;
        attribute syn_keep of RegN  : signal is SynKeep_SuppressChanges_c;
        attribute async_reg of RegIn : signal is AsyncReg_TreatAsync_c;
        attribute async_reg of Reg0  : signal is AsyncReg_TreatAsync_c;
        attribute async_reg of RegN  : signal is AsyncReg_TreatAsync_c;
        attribute syn_radhardlevel of RegIn : signal is SynRadhardlevel_None_c;
        attribute syn_radhardlevel of Reg0  : signal is SynRadhardlevel_None_c;
        attribute syn_radhardlevel of RegN  : signal is SynRadhardlevel_None_c;
    begin

        p_inff : process (In_Clk) is
        begin
            if rising_edge(In_Clk) then
                RegIn <= In_Data(Src_c);
                if In_Rst(Src_c) = '1' then
                    RegIn <= (others => '0');
                end if;
            end if;
        end process;

        p_outff : process (Out_Clk) is
        begin
            if rising_edge(Out_Clk) then
                Reg0    <= RegIn;
                RegN(0) <= Reg0;

                for stg in 1 to RegN'high loop
                    RegN(stg) <= RegN(stg - 1);
                end loop;

                if Out_Rst(Src_c) = '1' then
                    Reg0 <= (others => '0');
                    RegN <= (others => (others => '0'));
                end if;
            end if;
        end process;

        ChainOut(i) <= RegN(RegN'high);

    end generate;

    g_copy : for copy in Tmr_g'range generate

        Out_Data_Vote(copy) <= tmrVote(ChainOut, Bypass(copy));
        Out_Data(copy)      <= Out_Data_Vote(copy);

    end generate;

end architecture;

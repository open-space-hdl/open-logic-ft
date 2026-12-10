---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a simple double-stage synchronizer for synchronizing external
-- signals to the internal system clock.
--
-- Documentation:
-- https://github.com/open-logic/open-logic/blob/main/doc/intf/olo_intf_sync.md
--
-- Note: The link points to the documentation of the latest release. If you
--       use an older version, the documentation might not match the code.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.olo_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------

entity olo_intf_sync is
    generic (
        Width_g      : positive              := 1;
        RstLevel_g   : std_logic             := '0';
        SyncStages_g : positive range 2 to 4 := 2;
        SyncTmr_g    : boolean               := false;
        AsyncReset_g : boolean               := false;
        ResetAll_g   : boolean               := false;
        Tmr_g        : boolean               := false
    );
    port (
        -- control signals
        Clk         : in    std_logic;
        Rst         : in    std_logic := '0';
        -- Input clock domain
        DataAsync   : in    std_logic_vector(Width_g - 1 downto 0);
        DataSync    : out   std_logic_vector(Width_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------

architecture struct of olo_intf_sync is

    -- Triplicated chains: requested for the synchronizer (SyncTmr_g) or for every register (Tmr_g). Every register is
    -- reset, so ResetAll_g has no effect.
    constant TripleChains_c : boolean := SyncTmr_g or Tmr_g;

    -- Types
    type SyncStages_t is array(0 to SyncStages_g - 2) of std_logic_vector(Width_g - 1 downto 0);

    -- Synchronizer registers (plain VHDL)
    signal Reg0 : std_logic_vector(Width_g - 1 downto 0) := (others => RstLevel_g);
    signal RegN : SyncStages_t                           := (others => (others => RstLevel_g));

    -- Synthesis attributes - suppress shift register extraction
    attribute shreg_extract of Reg0 : signal is ShregExtract_SuppressExtraction_c;
    attribute shreg_extract of RegN : signal is ShregExtract_SuppressExtraction_c;

    attribute syn_srlstyle of Reg0 : signal is SynSrlstyle_FlipFlops_c;
    attribute syn_srlstyle of RegN : signal is SynSrlstyle_FlipFlops_c;

    -- Synthesis attributes - preserve registers
    attribute dont_merge of Reg0 : signal is DontMerge_SuppressChanges_c;
    attribute dont_merge of RegN : signal is DontMerge_SuppressChanges_c;

    attribute preserve of Reg0 : signal is Preserve_SuppressChanges_c;
    attribute preserve of RegN : signal is Preserve_SuppressChanges_c;

    attribute syn_keep of Reg0 : signal is SynKeep_SuppressChanges_c;
    attribute syn_keep of RegN : signal is SynKeep_SuppressChanges_c;

    attribute syn_preserve of Reg0 : signal is SynPreserve_SuppressChanges_c;
    attribute syn_preserve of RegN : signal is SynPreserve_SuppressChanges_c;

    -- Synthesis attributes - asynchronous registers
    attribute async_reg of Reg0 : signal is AsyncReg_TreatAsync_c;
    attribute async_reg of RegN : signal is AsyncReg_TreatAsync_c;

    -- Synthesis attributes - no automatic TMR (no voters between the synchronizer stages)
    attribute syn_radhardlevel of Reg0 : signal is SynRadhardlevel_None_c;
    attribute syn_radhardlevel of RegN : signal is SynRadhardlevel_None_c;

begin

    -- Synchronizer process
    p_outff : process (Clk, Rst) is
    begin
        if AsyncReset_g and Rst = '1' then
            Reg0 <= (others => RstLevel_g);
            RegN <= (others => (others => RstLevel_g));
        elsif rising_edge(Clk) then
            -- *** Synchronization ***
            -- First two stages
            Reg0    <= DataAsync;
            RegN(0) <= Reg0;

            -- Loop through aremaining stages
            for i in 1 to RegN'high loop
                RegN(i) <= RegN(i - 1);
            end loop;

            -- *** Reset ***
            if not AsyncReset_g and Rst = '1' then
                Reg0 <= (others => RstLevel_g);
                RegN <= (others => (others => RstLevel_g));
            end if;
        end if;
    end process;

    -- Single synchronizer chain: output is content of last sync stage
    g_single : if not TripleChains_c generate
        DataSync <= RegN(RegN'high);
    end generate;

    -- Triplicated synchronizer chains: two more chains, majority voter after the last sync stages
    g_tmr : if TripleChains_c generate

        type ChainOut_t is array (0 to 2) of std_logic_vector(Width_g - 1 downto 0);

        signal ChainOut : ChainOut_t;

    begin

        -- Chain 0 is the chain above
        ChainOut(0) <= RegN(RegN'high);

        -- Chains 1 and 2 (same structure and attributes as chain 0)
        g_chain : for c in 1 to 2 generate

            signal Reg0 : std_logic_vector(Width_g - 1 downto 0) := (others => RstLevel_g);
            signal RegN : SyncStages_t                           := (others => (others => RstLevel_g));

            attribute shreg_extract of Reg0 : signal is ShregExtract_SuppressExtraction_c;
            attribute shreg_extract of RegN : signal is ShregExtract_SuppressExtraction_c;

            attribute syn_srlstyle of Reg0 : signal is SynSrlstyle_FlipFlops_c;
            attribute syn_srlstyle of RegN : signal is SynSrlstyle_FlipFlops_c;

            attribute dont_merge of Reg0 : signal is DontMerge_SuppressChanges_c;
            attribute dont_merge of RegN : signal is DontMerge_SuppressChanges_c;

            attribute preserve of Reg0 : signal is Preserve_SuppressChanges_c;
            attribute preserve of RegN : signal is Preserve_SuppressChanges_c;

            attribute syn_keep of Reg0 : signal is SynKeep_SuppressChanges_c;
            attribute syn_keep of RegN : signal is SynKeep_SuppressChanges_c;

            attribute syn_preserve of Reg0 : signal is SynPreserve_SuppressChanges_c;
            attribute syn_preserve of RegN : signal is SynPreserve_SuppressChanges_c;

            attribute async_reg of Reg0 : signal is AsyncReg_TreatAsync_c;
            attribute async_reg of RegN : signal is AsyncReg_TreatAsync_c;

            attribute syn_radhardlevel of Reg0 : signal is SynRadhardlevel_None_c;
            attribute syn_radhardlevel of RegN : signal is SynRadhardlevel_None_c;

        begin

            p_outff : process (Clk, Rst) is
            begin
                if AsyncReset_g and Rst = '1' then
                    Reg0 <= (others => RstLevel_g);
                    RegN <= (others => (others => RstLevel_g));
                elsif rising_edge(Clk) then
                    Reg0    <= DataAsync;
                    RegN(0) <= Reg0;

                    for i in 1 to RegN'high loop
                        RegN(i) <= RegN(i - 1);
                    end loop;

                    if not AsyncReset_g and Rst = '1' then
                        Reg0 <= (others => RstLevel_g);
                        RegN <= (others => (others => RstLevel_g));
                    end if;
                end if;
            end process;

            ChainOut(c) <= RegN(RegN'high);

        end generate;

        -- Bitwise majority voter
        DataSync <= (ChainOut(0) and ChainOut(1)) or (ChainOut(0) and ChainOut(2)) or (ChainOut(1) and ChainOut(2));

    end generate;

end architecture;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------

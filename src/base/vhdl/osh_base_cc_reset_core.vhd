---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic clock crossing that allows to clock-cross resets. It
-- does assert reset on the other clock domain immediately and de-asserts the
-- reset synchronously to the corresponding clock.
-- The reset is clock-crossed in both directions
--
-- Documentation: doc/base/osh_base_cc_reset.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_cc_reset of Open Logic.
-- Wrappers:
--   osh_base_cc_reset                plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_cc_reset_dtmr           ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_cc_reset_core is
    generic (
        SyncStages_g : positive range 2 to 4 := 2;
        Tmr_g        : tmr_mode_t            := TmrNone_c
    );
    port (
        A_Clk    : in    std_logic;
        A_RstIn  : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        A_RstOut : out   tmr_sl_t(Tmr_g'range);
        B_Clk    : in    std_logic;
        B_RstIn  : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        B_RstOut : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture struct of osh_base_cc_reset_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- One element per copy of the registers
    signal RstALatch : tmr_sl_t(0 to RegCopies_c - 1) := (others => '1');
    signal RstBLatch : tmr_sl_t(0 to RegCopies_c - 1) := (others => '1');
    signal ChainOutA : tmr_sl_t(0 to RegCopies_c - 1);
    signal ChainOutB : tmr_sl_t(0 to RegCopies_c - 1);

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of RstALatch, RstBLatch   : signal is Keep_c;
    attribute preserve of RstALatch, RstBLatch     : signal is Keep_c;
    attribute dont_merge of RstALatch, RstBLatch   : signal is Keep_c;
    attribute syn_preserve of RstALatch, RstBLatch : signal is KeepInt_c;

    -- Voted values, one element per copy of the logic
    signal RstALatch_Vote  : tmr_sl_t(Tmr_g'range);
    signal RstBLatch_Vote  : tmr_sl_t(Tmr_g'range);
    signal RstRqstB2A_Vote : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal RstRqstA2B_Vote : tmr_slv_t(Tmr_g'range)(0 downto 0);

    -- Synthesis attributes - keep the voted values apart (no effect without TMR)
    attribute dont_touch of RstALatch_Vote, RstBLatch_Vote   : signal is Keep_c;
    attribute dont_touch of RstRqstB2A_Vote, RstRqstA2B_Vote : signal is Keep_c;
    attribute syn_keep of RstALatch_Vote, RstBLatch_Vote     : signal is KeepInt_c;
    attribute syn_keep of RstRqstB2A_Vote, RstRqstA2B_Vote   : signal is KeepInt_c;

    -- Acknowledges
    signal RstAckB2A : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal RstAckA2B : tmr_slv_t(Tmr_g'range)(0 downto 0);

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_cc_reset_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Latches and synchronizer chains ***
    -- Every chain is set asynchronously by the latch of the same copy, without a voter in between. An upset
    -- of one latch therefore only affects one chain, and there is no logic in an asynchronous reset path.
    g_chain : for i in 0 to RegCopies_c - 1 generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;

        -- The names RstRqstB2A and RstRqstA2B are used in the constraints file
        signal RstRqstB2A : std_logic_vector(2 downto 0) := (others => '1');
        signal RstRqstA2B : std_logic_vector(2 downto 0) := (others => '1');

        -- Synthesis attributes
        attribute shreg_extract of RstRqstB2A : signal is ShregExtract_SuppressExtraction_c;
        attribute shreg_extract of RstRqstA2B : signal is ShregExtract_SuppressExtraction_c;
        attribute syn_srlstyle of RstRqstB2A : signal is SynSrlstyle_FlipFlops_c;
        attribute syn_srlstyle of RstRqstA2B : signal is SynSrlstyle_FlipFlops_c;
        attribute dont_touch of RstRqstB2A : signal is Keep_c;
        attribute dont_touch of RstRqstA2B : signal is Keep_c;
        attribute dont_merge of RstRqstB2A : signal is DontMerge_SuppressChanges_c;
        attribute dont_merge of RstRqstA2B : signal is DontMerge_SuppressChanges_c;
        attribute preserve of RstRqstB2A : signal is Preserve_SuppressChanges_c;
        attribute preserve of RstRqstA2B : signal is Preserve_SuppressChanges_c;
        attribute syn_preserve of RstRqstB2A : signal is SynPreserve_SuppressChanges_c;
        attribute syn_preserve of RstRqstA2B : signal is SynPreserve_SuppressChanges_c;
        attribute syn_keep of RstRqstB2A : signal is SynKeep_SuppressChanges_c;
        attribute syn_keep of RstRqstA2B : signal is SynKeep_SuppressChanges_c;
        attribute async_reg of RstRqstB2A : signal is AsyncReg_TreatAsync_c;
        attribute async_reg of RstRqstA2B : signal is AsyncReg_TreatAsync_c;
        attribute syn_radhardlevel of RstRqstB2A : signal is SynRadhardlevel_None_c;
        attribute syn_radhardlevel of RstRqstA2B : signal is SynRadhardlevel_None_c;
    begin

        -- Domain A reset synchronization
        p_a_rst_sync : process (RstBLatch, A_Clk) is
        begin
            if RstBLatch(i) = '1' then
                RstRqstB2A <= (others => '1');
            elsif rising_edge(A_Clk) then
                RstRqstB2A <= RstRqstB2A(RstRqstB2A'left - 1 downto 0) & '0';
            end if;
        end process;

        ChainOutA(i) <= RstRqstB2A(RstRqstB2A'left);

        p_a_rst : process (A_Clk) is
        begin
            if rising_edge(A_Clk) then
                if A_RstIn(Src_c) = '1' then
                    RstALatch(i) <= '1';
                elsif RstAckB2A(Src_c)(0) = '1' then
                    RstALatch(i) <= '0';
                else
                    RstALatch(i) <= RstALatch_Vote(Src_c);
                end if;
            end if;
        end process;

        -- Domain B reset synchronization
        p_b_rst_sync : process (RstALatch, B_Clk) is
        begin
            if RstALatch(i) = '1' then
                RstRqstA2B <= (others => '1');
            elsif rising_edge(B_Clk) then
                RstRqstA2B <= RstRqstA2B(RstRqstA2B'left - 1 downto 0) & '0';
            end if;
        end process;

        ChainOutB(i) <= RstRqstA2B(RstRqstA2B'left);

        p_b_rst : process (B_Clk) is
        begin
            if rising_edge(B_Clk) then
                if B_RstIn(Src_c) = '1' then
                    RstBLatch(i) <= '1';
                elsif RstAckA2B(Src_c)(0) = '1' then
                    RstBLatch(i) <= '0';
                else
                    RstBLatch(i) <= RstBLatch_Vote(Src_c);
                end if;
            end if;
        end process;

    end generate;

    g_copy : for copy in Tmr_g'range generate

        -- *** Voters and outputs ***
        RstALatch_Vote(copy)     <= tmrVote(RstALatch, Bypass(copy));
        RstBLatch_Vote(copy)     <= tmrVote(RstBLatch, Bypass(copy));
        RstRqstB2A_Vote(copy)(0) <= tmrVote(ChainOutA, Bypass(copy));
        RstRqstA2B_Vote(copy)(0) <= tmrVote(ChainOutB, Bypass(copy));

        A_RstOut(copy) <= RstALatch_Vote(copy) or RstRqstB2A_Vote(copy)(0);
        B_RstOut(copy) <= RstBLatch_Vote(copy) or RstRqstA2B_Vote(copy)(0);

    end generate;

    -- *** Acknowledge crossings ***
    i_ackb2a : entity work.osh_base_cc_bits_core
        generic map (
            Width_g      => 1,
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            In_Clk   => B_Clk,
            In_Rst   => (others => '0'),
            In_Data  => RstRqstA2B_Vote,
            Out_Clk  => A_Clk,
            Out_Rst  => (others => '0'),
            Out_Data => RstAckB2A
        );

    i_acka2b : entity work.osh_base_cc_bits_core
        generic map (
            Width_g      => 1,
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            In_Clk   => A_Clk,
            In_Rst   => (others => '0'),
            In_Data  => RstRqstB2A_Vote,
            Out_Clk  => B_Clk,
            Out_Rst  => (others => '0'),
            Out_Data => RstAckA2B
        );

end architecture;

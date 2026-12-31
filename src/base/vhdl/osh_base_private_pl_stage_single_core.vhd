---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2023-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Private entity of osh_base_pl_stage.
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_private_pl_stage_single of Open Logic.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_math.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_private_pl_stage_single_core is
    generic (
        Width_g      : positive;
        UseReady_g   : boolean    := true;
        AsyncReset_g : boolean    := false;
        ResetAll_g   : boolean    := false;
        Tmr_g        : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid  : in    tmr_sl_t(Tmr_g'range);
        In_Ready  : out   tmr_sl_t(Tmr_g'range);
        In_Data   : in    tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        -- Output
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Ready : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Data  : out   tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_private_pl_stage_single_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- two process method
    type TwoProcess_r is record
        DataMain    : std_logic_vector(Width_g - 1 downto 0);
        DataMainVld : std_logic;
        DataShad    : std_logic_vector(Width_g - 1 downto 0);
        DataShadVld : std_logic;
        In_Ready    : std_logic;
    end record;

    -- Reset value of every register
    constant TwoProcessRst_c : TwoProcess_r := (
        DataMain    => (others => '0'),
        DataMainVld => '0',
        DataShad    => (others => '0'),
        DataShadVld => '0',
        In_Ready    => '1'
    );

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            DataMain    => tmrVote(Regs(0).DataMain, Regs(1).DataMain, Regs(2).DataMain),
            DataMainVld => tmrVote(Regs(0).DataMainVld, Regs(1).DataMainVld, Regs(2).DataMainVld),
            DataShad    => tmrVote(Regs(0).DataShad, Regs(1).DataShad, Regs(2).DataShad),
            DataShadVld => tmrVote(Regs(0).DataShadVld, Regs(1).DataShadVld, Regs(2).DataShadVld),
            In_Ready    => tmrVote(Regs(0).In_Ready, Regs(1).In_Ready, Regs(2).In_Ready)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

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
        report "osh_base_private_pl_stage_single_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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

    end generate;

    -- *** Pipeline Stage with RDY ***
    g_rdy : if UseReady_g generate

        g_copy : for copy in Tmr_g'range generate

            p_comb : process (all) is
                variable c, v      : TwoProcess_r;
                variable IsStuck_v : boolean;
            begin
                -- *** Hold variables stable ***
                c := r_vote(copy);
                v := c;

                -- *** Simplification Variables ***
                IsStuck_v := (c.DataMainVld = '1' and Out_Ready(copy) = '0' and (In_Valid(copy) = '1' or c.DataShadVld = '1'));

                -- *** Handle output transactions ***
                if c.DataMainVld = '1' and Out_Ready(copy) = '1' then
                    v.DataMainVld := c.DataShadVld;
                    v.DataMain    := c.DataShad;
                    v.DataShadVld := '0';
                end if;

                -- *** Latch incoming data ***
                if c.In_Ready = '1' and In_Valid(copy) = '1' then
                    -- If we are stuck, save data in shadow register because ready is deasserted only after one clock cycle
                    if IsStuck_v then
                        v.DataShadVld := '1';
                        v.DataShad    := In_Data(copy);
                    -- In normal case, forward data directly to the output registers
                    else
                        v.DataMainVld := '1';
                        v.DataMain    := In_Data(copy);
                    end if;
                end if;

                -- *** Remove Rdy if stuck ***
                if IsStuck_v then
                    v.In_Ready := '0';
                else
                    v.In_Ready := '1';
                end if;

                -- *** Assign to signal ***
                r_next(copy) <= v;
            end process;

            In_Ready(copy)  <= r_vote(copy).In_Ready;
            Out_Valid(copy) <= r_vote(copy).DataMainVld;
            Out_Data(copy)  <= r_vote(copy).DataMain;

        end generate;

        -- Single set of registers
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
                        if ResetAll_g or RegCopies_c > 1 then
                            r(i) <= TwoProcessRst_c;
                        else
                            r(i).DataMainVld <= '0';
                            r(i).DataShadVld <= '0';
                            r(i).In_Ready    <= '1';
                        end if;
                    end if;
                end if;
            end process;

        end generate;

    end generate;

    -- *** Pipeline Stage without RDY ***
    g_nrdy : if not UseReady_g generate
        type Stage_r is record
            Vld  : std_logic;
            Data : std_logic_vector(Width_g-1 downto 0);
        end record;

        constant StageRst_c : Stage_r := (Vld => '0', Data => (others => '0'));

        type Stage_t is array (natural range <>) of Stage_r;

        function vote (
            Regs   : Stage_t;
            Bypass : std_logic) return Stage_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                Vld  => tmrVote(Regs(0).Vld, Regs(1).Vld, Regs(2).Vld),
                Data => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal rs      : Stage_t(0 to RegCopies_c - 1);
        signal rs_vote : Stage_t(Tmr_g'range);
        signal rs_next : Stage_t(Tmr_g'range);

        -- Synthesis attributes - suppress shift register extraction and merging
        attribute shreg_extract of rs : signal is ShregExtract_SuppressExtraction_c;
        attribute syn_srlstyle of rs  : signal is SynSrlstyle_FlipFlops_c;
        attribute dont_merge of rs    : signal is DontMerge_SuppressChanges_c;
        attribute preserve of rs      : signal is Preserve_SuppressChanges_c;
        attribute syn_keep of rs      : signal is SynKeep_SuppressChanges_c;
        attribute syn_preserve of rs  : signal is SynPreserve_SuppressChanges_c;

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of rs, rs_vote, rs_next : signal is Keep_c;
        attribute syn_keep of rs_vote, rs_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            rs_vote(copy) <= vote(rs, Bypass(copy));

            rs_next(copy) <= (Vld => In_Valid(copy),
 Data                             => In_Data(copy));

            In_Ready(copy)  <= '1';
            Out_Data(copy)  <= rs_vote(copy).Data;
            Out_Valid(copy) <= rs_vote(copy).Vld;

        end generate;

        g_reg : for i in rs'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk, Rst) is
            begin
                if AsyncReset_g and Rst(Src_c) = '1' then
                    rs(i) <= StageRst_c;
                elsif rising_edge(Clk) then
                    rs(i) <= rs_next(Src_c);
                    if not AsyncReset_g and Rst(Src_c) = '1' then
                        if ResetAll_g or RegCopies_c > 1 then
                            rs(i) <= StageRst_c;
                        else
                            rs(i).Vld <= '0';
                        end if;
                    end if;
                end if;
            end process;

        end generate;

    end generate;

end architecture;

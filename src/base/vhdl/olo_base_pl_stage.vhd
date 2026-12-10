---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2023-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a pipelinestage with handshaking (AXI-S Ready/Valild). The
-- pipeline stage ensures all signals are registered in both directions (including
-- Ready). This is important to break long logic chains that can occur in the RDY
-- paths because Rdy is often forwarded asynchronously.
--
-- Documentation:
-- https://github.com/open-logic/open-logic/blob/main/doc/base/olo_base_pl_stage.md
--
-- Note: The link points to the documentation of the latest release. If you
--       use an older version, the documentation might not match the code.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------

library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity olo_base_pl_stage is
    generic (
        Width_g      : positive;
        UseReady_g   : boolean := true;
        Stages_g     : natural := 1;
        AsyncReset_g : boolean := false;
        ResetAll_g   : boolean := false;
        Tmr_g        : boolean := false
    );
    port (
        -- Control Ports
        Clk         : in    std_logic;
        Rst         : in    std_logic;
        -- Input
        In_Valid    : in    std_logic := '1';
        In_Ready    : out   std_logic;
        In_Data     : in    std_logic_vector(Width_g-1 downto 0);
        -- Output
        Out_Valid   : out   std_logic;
        Out_Ready   : in    std_logic := '1';
        Out_Data    : out   std_logic_vector(Width_g-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of olo_base_pl_stage is

    -- Single Stage Entity forward-declaration (defined later in this file)
    component olo_private_pl_stage_single is
        generic (
            Width_g      : positive;
            UseReady_g   : boolean := true;
            AsyncReset_g : boolean := false;
            ResetAll_g   : boolean := false;
            Tmr_g        : boolean := false
        );
        port (
            Clk         : in    std_logic;
            Rst         : in    std_logic;
            In_Valid    : in    std_logic;
            In_Ready    : out   std_logic;
            In_Data     : in    std_logic_vector(Width_g-1 downto 0);
            Out_Valid   : out   std_logic;
            Out_Ready   : in    std_logic := '1';
            Out_Data    : out   std_logic_vector(Width_g-1 downto 0)
        );
    end component;

    -- Types
    type Data_t is array (natural range <>) of std_logic_vector(Width_g - 1 downto 0);

    -- Signals
    signal Data  : Data_t(0 to Stages_g);
    signal Valid : std_logic_vector(0 to Stages_g);
    signal Ready : std_logic_vector(0 to Stages_g);

begin

    -- *** On or more stages required ***
    g_nonzero : if Stages_g > 0 generate
        Valid(0) <= In_Valid;
        In_Ready <= Ready(0);
        Data(0)  <= In_Data;

        g_stages : for i in 0 to Stages_g - 1 generate

            -- Signle pipeline stage instance
            i_stg : component olo_private_pl_stage_single
                generic map (
                    Width_g      => Width_g,
                    UseReady_g   => UseReady_g,
                    AsyncReset_g => AsyncReset_g,
                    ResetAll_g   => ResetAll_g,
                    Tmr_g        => Tmr_g
                )
                port map (
                    Clk       => Clk,
                    Rst       => Rst,
                    In_Valid  => Valid(i),
                    In_Ready  => Ready(i),
                    In_Data   => Data(i),
                    Out_Valid => Valid(i + 1),
                    Out_Ready => Ready(i + 1),
                    Out_Data  => Data(i + 1)
                );

        end generate;

        Out_Valid       <= Valid(Stages_g);
        Ready(Stages_g) <= Out_Ready;
        Out_Data        <= Data(Stages_g);
    end generate;

    -- *** Zero stages ***
    g_zero : if Stages_g = 0 generate
        Out_Valid <= In_Valid;
        Out_Data  <= In_Data;
        In_Ready  <= Out_Ready;
    end generate;

end architecture;

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------

library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.olo_base_pkg_attribute.all;
    use work.olo_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Single Stage Entity
---------------------------------------------------------------------------------------------------
entity olo_private_pl_stage_single is
    generic (
        Width_g      : positive;
        UseReady_g   : boolean := true;
        AsyncReset_g : boolean := false;
        ResetAll_g   : boolean := false;
        Tmr_g        : boolean := false
    );
    port (
        -- Control Ports
        Clk         : in    std_logic;
        Rst         : in    std_logic;
        -- Input
        In_Valid    : in    std_logic;
        In_Ready    : out   std_logic;
        In_Data     : in    std_logic_vector(Width_g-1 downto 0);
        -- Output
        Out_Valid   : out   std_logic;
        Out_Ready   : in    std_logic := '1';
        Out_Data    : out   std_logic_vector(Width_g-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of olo_private_pl_stage_single is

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

    signal r, r_next : TwoProcess_r;

begin

    -- *** Pipeline Stage with RDY ***
    g_rdy : if UseReady_g generate

        p_comb : process (all) is
            variable v         : TwoProcess_r;
            variable IsStuck_v : boolean;
        begin
            -- *** Hold variables stable ***
            v := r;

            -- *** Simplification Variables ***
            IsStuck_v := (r.DataMainVld = '1' and Out_Ready = '0' and (In_Valid = '1' or r.DataShadVld = '1'));

            -- *** Handle output transactions ***
            if r.DataMainVld = '1' and Out_Ready = '1' then
                v.DataMainVld := r.DataShadVld;
                v.DataMain    := r.DataShad;
                v.DataShadVld := '0';
            end if;

            -- *** Latch incoming data ***
            if r.In_Ready = '1' and In_Valid = '1' then
                -- If we are stuck, save data in shadow register because ready is deasserted only after one clock cycle
                if IsStuck_v then
                    v.DataShadVld := '1';
                    v.DataShad    := In_Data;
                -- In normal case, forward data directly to the output registers
                else
                    v.DataMainVld := '1';
                    v.DataMain    := In_Data;
                end if;
            end if;

            -- *** Remove Rdy if stuck ***
            if IsStuck_v then
                v.In_Ready := '0';
            else
                v.In_Ready := '1';
            end if;

            -- *** Assign to signal ***
            r_next <= v;
        end process;

        In_Ready  <= r.In_Ready;
        Out_Valid <= r.DataMainVld;
        Out_Data  <= r.DataMain;

        -- Single set of registers
        g_reg : if not Tmr_g generate

            p_seq : process (Clk, Rst) is
            begin
                if AsyncReset_g and Rst = '1' then
                    r <= TwoProcessRst_c;
                elsif rising_edge(Clk) then
                    r <= r_next;
                    if not AsyncReset_g and Rst = '1' then
                        if ResetAll_g then
                            r <= TwoProcessRst_c;
                        else
                            r.DataMainVld <= '0';
                            r.DataShadVld <= '0';
                            r.In_Ready    <= '1';
                        end if;
                    end if;
                end if;
            end process;

        end generate;

        -- Local TMR: three copies of the registers, each loading the next value computed from the voted value
        g_reg_tmr : if Tmr_g generate

            type TwoProcessTmr_t is array (0 to 2) of TwoProcess_r;

            function majority (a, b, c : TwoProcess_r) return TwoProcess_r is
            begin
                return (
                    DataMain    => majority(a.DataMain, b.DataMain, c.DataMain),
                    DataMainVld => majority(a.DataMainVld, b.DataMainVld, c.DataMainVld),
                    DataShad    => majority(a.DataShad, b.DataShad, c.DataShad),
                    DataShadVld => majority(a.DataShadVld, b.DataShadVld, c.DataShadVld),
                    In_Ready    => majority(a.In_Ready, b.In_Ready, c.In_Ready)
                );
            end function;

            signal RegCopies : TwoProcessTmr_t;

            -- Synthesis attributes - keep the copies apart, no automatic TMR of the copies
            attribute syn_preserve of RegCopies     : signal is SynPreserve_SuppressChanges_c;
            attribute dont_touch of RegCopies       : signal is DontTouch_SuppressChanges_c;
            attribute preserve of RegCopies         : signal is Preserve_SuppressChanges_c;
            attribute dont_merge of RegCopies       : signal is DontMerge_SuppressChanges_c;
            attribute syn_radhardlevel of RegCopies : signal is SynRadhardlevel_None_c;

        begin

            g_copy : for i in 0 to 2 generate
                -- Reset of the copy (own net, so that a testbench can upset a single copy)
                signal CopyRst : std_logic;
            begin

                CopyRst <= Rst;

                p_seq : process (Clk, CopyRst) is
                begin
                    if AsyncReset_g and CopyRst = '1' then
                        RegCopies(i) <= TwoProcessRst_c;
                    elsif rising_edge(Clk) then
                        RegCopies(i) <= r_next;
                        if not AsyncReset_g and CopyRst = '1' then
                            RegCopies(i) <= TwoProcessRst_c;
                        end if;
                    end if;
                end process;

            end generate;

            r <= majority(RegCopies(0), RegCopies(1), RegCopies(2));

        end generate;

    end generate;

    -- *** Pipeline Stage without RDY ***
    g_nrdy : if not UseReady_g generate
        signal VldReg  : std_logic;
        signal DataReg : std_logic_vector(Width_g-1 downto 0);

        -- Synthesis attributes - suppress shift register extraction
        attribute shreg_extract of VldReg  : signal is ShregExtract_SuppressExtraction_c;
        attribute shreg_extract of DataReg : signal is ShregExtract_SuppressExtraction_c;

        attribute syn_srlstyle of VldReg  : signal is SynSrlstyle_FlipFlops_c;
        attribute syn_srlstyle of DataReg : signal is SynSrlstyle_FlipFlops_c;

        -- Synthesis attributes - preserve registers
        attribute dont_merge of VldReg  : signal is DontMerge_SuppressChanges_c;
        attribute dont_merge of DataReg : signal is DontMerge_SuppressChanges_c;

        attribute preserve of VldReg  : signal is Preserve_SuppressChanges_c;
        attribute preserve of DataReg : signal is Preserve_SuppressChanges_c;

        attribute syn_keep of VldReg  : signal is SynKeep_SuppressChanges_c;
        attribute syn_keep of DataReg : signal is SynKeep_SuppressChanges_c;

        attribute syn_preserve of VldReg  : signal is SynPreserve_SuppressChanges_c;
        attribute syn_preserve of DataReg : signal is SynPreserve_SuppressChanges_c;

    begin

        -- Single set of registers
        g_reg : if not Tmr_g generate

            p_stg : process (Clk, Rst) is
            begin
                if AsyncReset_g and Rst = '1' then
                    DataReg <= (others => '0');
                    VldReg  <= '0';
                elsif rising_edge(Clk) then
                    DataReg <= In_Data;
                    VldReg  <= In_Valid;
                    if not AsyncReset_g and Rst = '1' then
                        VldReg <= '0';
                        if ResetAll_g then
                            DataReg <= (others => '0');
                        end if;
                    end if;
                end if;
            end process;

        end generate;

        -- Local TMR: three copies of the registers, DataReg and VldReg are the voted values
        g_reg_tmr : if Tmr_g generate

            type DataCopies_t is array (0 to 2) of std_logic_vector(Width_g-1 downto 0);

            signal VldCopies  : std_logic_vector(0 to 2);
            signal DataCopies : DataCopies_t;

            -- Synthesis attributes - suppress shift register extraction
            attribute shreg_extract of VldCopies  : signal is ShregExtract_SuppressExtraction_c;
            attribute shreg_extract of DataCopies : signal is ShregExtract_SuppressExtraction_c;

            attribute syn_srlstyle of VldCopies  : signal is SynSrlstyle_FlipFlops_c;
            attribute syn_srlstyle of DataCopies : signal is SynSrlstyle_FlipFlops_c;

            -- Synthesis attributes - keep the copies apart, no automatic TMR of the copies
            attribute syn_preserve of VldCopies      : signal is SynPreserve_SuppressChanges_c;
            attribute syn_preserve of DataCopies     : signal is SynPreserve_SuppressChanges_c;
            attribute dont_touch of VldCopies        : signal is DontTouch_SuppressChanges_c;
            attribute dont_touch of DataCopies       : signal is DontTouch_SuppressChanges_c;
            attribute preserve of VldCopies          : signal is Preserve_SuppressChanges_c;
            attribute preserve of DataCopies         : signal is Preserve_SuppressChanges_c;
            attribute dont_merge of VldCopies        : signal is DontMerge_SuppressChanges_c;
            attribute dont_merge of DataCopies       : signal is DontMerge_SuppressChanges_c;
            attribute syn_radhardlevel of VldCopies  : signal is SynRadhardlevel_None_c;
            attribute syn_radhardlevel of DataCopies : signal is SynRadhardlevel_None_c;

        begin

            g_copy : for i in 0 to 2 generate
                -- Reset of the copy (own net, so that a testbench can upset a single copy)
                signal CopyRst : std_logic;
            begin

                CopyRst <= Rst;

                p_stg : process (Clk, CopyRst) is
                begin
                    if AsyncReset_g and CopyRst = '1' then
                        DataCopies(i) <= (others => '0');
                        VldCopies(i)  <= '0';
                    elsif rising_edge(Clk) then
                        DataCopies(i) <= In_Data;
                        VldCopies(i)  <= In_Valid;
                        if not AsyncReset_g and CopyRst = '1' then
                            DataCopies(i) <= (others => '0');
                            VldCopies(i)  <= '0';
                        end if;
                    end if;
                end process;

            end generate;

            DataReg <= majority(DataCopies(0), DataCopies(1), DataCopies(2));
            VldReg  <= majority(VldCopies(0), VldCopies(1), VldCopies(2));

        end generate;

        In_Ready  <= '1'; -- Not used!
        Out_Data  <= DataReg;
        Out_Valid <= VldReg;

    end generate;

end architecture;

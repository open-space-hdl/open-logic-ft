---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a delay element. It is either emplemented in BRAM or SRL. The output
-- is always a fabric register for improved timing.
--
-- Documentation: doc/base/osh_base_delay.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_delay of Open Logic.
-- Wrappers:
--   osh_base_delay                   plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_delay_dtmr              ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one RAM per copy of the logic, or a single RAM with voted inputs for RamTmr_g = false.
-- Memories are not protected by local TMR.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_delay_core is
    generic (
        Width_g         : positive;
        Delay_g         : natural;
        Resource_g      : string                            := "AUTO";
        BramThreshold_g : positive range 3 to positive'high := 128;
        RstState_g      : boolean                           := True;
        RamBehavior_g   : string                            := "RBW";
        RamStyle_g      : string                            := "auto";
        Tmr_g           : tmr_mode_t                        := TmrNone_c;
        RamTmr_g        : boolean                           := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Ports
        Clk      : in    std_logic;
        Rst      : in    tmr_sl_t(Tmr_g'range);
        -- Data
        In_Data  : in    tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        In_Valid : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Data : out   tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_delay_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    constant EntityName_c : string  := "osh_base_delay";
    signal MemOut         : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
    constant MemTaps_c    : natural := work.osh_base_pkg_math.max(Delay_g - 1, 0);

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_delay_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    assert compareNoCase(Resource_g, "AUTO") or compareNoCase(Resource_g, "SRL") or compareNoCase(Resource_g, "BRAM")
        report errorMessage(EntityName_c, "Unknown Resource_g - " & Resource_g)
        severity error;

    assert not compareNoCase(Resource_g, "BRAM") or Delay_g >= 3
        report errorMessage(EntityName_c, "Delay_g >= 3 required for Resource_g=BRAM")
        severity error;

    assert BramThreshold_g > 3
        report errorMessage(EntityName_c, "BramThreshold_g must be > 3")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        g_single : if Delay_g = 1 generate
            MemOut(copy) <= In_Data(copy);
        end generate;

        -- *** Output register ***
        g_zero : if Delay_g = 0 generate
            Out_Data(copy) <= In_Data(copy);
        end generate;

    end generate;

    -- *** SRL ***
    g_srl : if (Delay_g > 1) and ((compareNoCase(Resource_g, "SRL")) or ((compareNoCase(Resource_g, "AUTO")) and (Delay_g < BramThreshold_g))) generate
        type Srl_t is array (natural range <>) of std_logic_vector(Width_g - 1 downto 0);

        signal SrlOut : tmr_slv_t(0 to RegCopies_c - 1)(Width_g - 1 downto 0);
    begin

        -- There is one shift register per copy of the registers (also for local TMR), voted at the end.
        g_chain : for i in 0 to RegCopies_c - 1 generate
            -- Copy of the logic that feeds this copy of the shift register
            constant Src_c : natural := i mod Tmr_g'length;

            -- The first stage is a separate register. It must be kept, otherwise synthesis would merge the copies.
            signal FirstReg : std_logic_vector(Width_g - 1 downto 0) := (others => '0');
            signal SrlSig   : Srl_t(1 to MemTaps_c - 1)              := (others => (others => '0'));

            attribute dont_touch of FirstReg   : signal is Keep_c;
            attribute preserve of FirstReg     : signal is Keep_c;
            attribute dont_merge of FirstReg   : signal is Keep_c;
            attribute syn_preserve of FirstReg : signal is KeepInt_c;

            -- Synthesis attributes - allow shift register extraction
            attribute shreg_extract of SrlSig : signal is ShregExtract_AllowExtraction_c;
            attribute srl_style of SrlSig     : signal is SrlStyle_Srl_c;
            attribute ramstyle of SrlSig      : signal is RamStyle_Mlab_c;
        begin

            p_srl : process (Clk) is
            begin
                if rising_edge(Clk) then
                    if In_Valid(Src_c) = '1' then
                        FirstReg <= In_Data(Src_c);

                        for stg in 1 to MemTaps_c - 1 loop
                            if stg = 1 then
                                SrlSig(stg) <= FirstReg;
                            else
                                SrlSig(stg) <= SrlSig(stg - 1);
                            end if;
                        end loop;

                    end if;
                end if;
            end process;

            g_first : if MemTaps_c = 1 generate
                SrlOut(i) <= FirstReg;
            end generate;

            g_last : if MemTaps_c > 1 generate
                SrlOut(i) <= SrlSig(MemTaps_c - 1);
            end generate;

        end generate;

        g_none : if RegCopies_c = 1 generate
            MemOut(0) <= SrlOut(0);
        end generate;

        -- Separate from g_none, because Vivado does not extract the shift register if its output has the attribute
        -- dont_touch, even with the value false.
        g_tmr : if RegCopies_c > 1 generate
            signal SrlOut_Vote : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);

            -- Synthesis attributes - keep the voted values apart
            attribute dont_touch of SrlOut_Vote : signal is Keep_c;
            attribute syn_keep of SrlOut_Vote   : signal is KeepInt_c;
        begin

            g_copy : for copy in Tmr_g'range generate

                SrlOut_Vote(copy) <= tmrVote(SrlOut, Bypass(copy));
                MemOut(copy)      <= SrlOut_Vote(copy);

            end generate;

        end generate;

    end generate;

    g_bram : if (Delay_g > 1) and ((compareNoCase(Resource_g, "BRAM")) or ((compareNoCase(Resource_g, "AUTO")) and (Delay_g >= BramThreshold_g))) generate
        type Addr_r is record
            WrAddr : std_logic_vector(log2ceil(MemTaps_c) - 1 downto 0);
            RdAddr : std_logic_vector(log2ceil(MemTaps_c) - 1 downto 0);
        end record;

        type Addr_t is array (natural range <>) of Addr_r;

        function vote (
            Regs   : Addr_t;
            Bypass : std_logic) return Addr_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                WrAddr => tmrVote(Regs(0).WrAddr, Regs(1).WrAddr, Regs(2).WrAddr),
                RdAddr => tmrVote(Regs(0).RdAddr, Regs(1).RdAddr, Regs(2).RdAddr)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal ra      : Addr_t(0 to RegCopies_c - 1) := (others => (WrAddr => (others => '0'), RdAddr => (others => '0')));
        signal ra_vote : Addr_t(Tmr_g'range);
        signal ra_next : Addr_t(Tmr_g'range);

        signal WrAddr : tmr_slv_t(Tmr_g'range)(log2ceil(MemTaps_c) - 1 downto 0);
        signal RdAddr : tmr_slv_t(Tmr_g'range)(log2ceil(MemTaps_c) - 1 downto 0);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of ra, ra_vote, ra_next : signal is Keep_c;
        attribute preserve of ra : signal is Keep_c;
        attribute dont_merge of ra : signal is Keep_c;
        attribute syn_preserve of ra : signal is KeepInt_c;
        attribute syn_keep of ra_vote, ra_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            ra_vote(copy) <= vote(ra, Bypass(copy));

            -- address control process
            p_addr : process (all) is
                variable c, v : Addr_r;
            begin
                c := ra_vote(copy);
                v := c;

                if In_Valid(copy) = '1' then
                    if unsigned(c.WrAddr) = MemTaps_c - 1 then
                        v.WrAddr := (others => '0');
                    else
                        v.WrAddr := std_logic_vector(unsigned(c.WrAddr) + 1);
                    end if;
                    if unsigned(c.RdAddr) = MemTaps_c - 1 then
                        v.RdAddr := (others => '0');
                    else
                        v.RdAddr := std_logic_vector(unsigned(c.RdAddr) + 1);
                    end if;
                end if;

                ra_next(copy) <= v;
            end process;

            WrAddr(copy) <= ra_vote(copy).WrAddr;
            RdAddr(copy) <= ra_vote(copy).RdAddr;

        end generate;

        g_reg : for i in ra'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk) is
            begin
                if rising_edge(Clk) then
                    ra(i) <= ra_next(Src_c);
                    if Rst(Src_c) = '1' then
                        ra(i).WrAddr <= toUslv(MemTaps_c - 1, log2ceil(MemTaps_c));
                        ra(i).RdAddr <= (others => '0');
                    end if;
                end if;
            end process;

        end generate;

        -- memory instantiation
        i_bram : entity work.osh_base_ram_sdp_core
            generic map (
                Depth_g       => MemTaps_c,
                Width_g       => Width_g,
                RamBehavior_g => RamBehavior_g,
                RamStyle_g    => RamStyle_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk     => Clk,
                Wr_Addr => WrAddr,
                Wr_Ena  => In_Valid,
                Wr_Data => In_Data,
                Rd_Addr => RdAddr,
                Rd_Ena  => In_Valid,
                Rd_Data => MemOut
            );

    end generate;

    g_nonzero : if Delay_g > 0 generate
        type TwoProcess_r is record
            Data        : std_logic_vector(Width_g-1 downto 0);
            RstStateCnt : natural range 0 to Delay_g - 1;
        end record;

        type TwoProcess_t is array (natural range <>) of TwoProcess_r;

        function vote (
            Regs   : TwoProcess_t;
            Bypass : std_logic) return TwoProcess_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                Data        => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data),
                RstStateCnt => tmrVote(Regs(0).RstStateCnt, Regs(1).RstStateCnt, Regs(2).RstStateCnt)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal r      : TwoProcess_t(0 to RegCopies_c - 1);
        signal r_vote : TwoProcess_t(Tmr_g'range);
        signal r_next : TwoProcess_t(Tmr_g'range);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
        attribute preserve of r : signal is Keep_c;
        attribute dont_merge of r : signal is Keep_c;
        attribute syn_preserve of r : signal is KeepInt_c;
        attribute syn_keep of r_vote, r_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            r_vote(copy) <= vote(r, Bypass(copy));

            p_comb : process (all) is
                variable c, v : TwoProcess_r;
            begin
                c := r_vote(copy);
                v := c;

                if In_Valid(copy) = '1' then
                    if RstState_g = false or c.RstStateCnt = Delay_g - 1 then
                        v.Data := MemOut(copy);
                    else
                        v.Data        := (others => '0');
                        v.RstStateCnt := c.RstStateCnt + 1;
                    end if;
                end if;

                r_next(copy) <= v;
            end process;

            Out_Data(copy) <= r_vote(copy).Data;

        end generate;

        g_reg : for i in r'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk) is
            begin
                if rising_edge(Clk) then
                    r(i) <= r_next(Src_c);
                    if Rst(Src_c) = '1' then
                        r(i).Data        <= (others => '0');
                        r(i).RstStateCnt <= 0;
                    end if;
                end if;
            end process;

        end generate;

    end generate;

end architecture;

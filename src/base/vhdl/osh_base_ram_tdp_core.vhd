---------------------------------------------------------------------------------------------------
-- Copyright (c) 2019 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024-2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a pure VHDL and vendor indpendent true dual port RAM with optional
-- byte enables.
--
-- Documentation: doc/base/osh_base_ram_tdp.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_ram_tdp of Open Logic.
-- Wrappers:
--   osh_base_ram_tdp                 plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_ram_tdp_dtmr            ports with suffix _0/_1/_2, distributed TMR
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
entity osh_base_ram_tdp_core is
    generic (
        Depth_g         : positive;
        Width_g         : positive;
        RdLatency_g     : positive   := 1;
        RamStyle_g      : string     := "auto";
        RamBehavior_g   : string     := "RBW";
        UseByteEnable_g : boolean    := false;
        InitString_g    : string     := "";
        InitFormat_g    : string     := "NONE";
        Tmr_g           : tmr_mode_t := TmrNone_c;
        RamTmr_g        : boolean    := true  -- Only used for TmrDistributed_c
    );                                                      -- "RBW" = read-before-write, "WBR" = write-before-read
    port (
        A_Clk     : in    std_logic;
        A_Rst     : in    tmr_sl_t(Tmr_g'range)                            := (others => '0');
        A_Addr    : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        A_Be      : in    tmr_slv_t(Tmr_g'range)(Width_g / 8 - 1 downto 0) := (others => (others => '1'));
        A_WrEna   : in    tmr_sl_t(Tmr_g'range)                            := (others => '0');
        A_WrData  : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0)     := (others => (others => '0'));
        A_RdEna   : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        A_RdData  : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        A_RdValid : out   tmr_sl_t(Tmr_g'range);
        B_Clk     : in    std_logic;
        B_Rst     : in    tmr_sl_t(Tmr_g'range)                            := (others => '0');
        B_Addr    : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        B_Be      : in    tmr_slv_t(Tmr_g'range)(Width_g / 8 - 1 downto 0) := (others => (others => '1'));
        B_WrEna   : in    tmr_sl_t(Tmr_g'range)                            := (others => '0');
        B_WrData  : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0)     := (others => (others => '0'));
        B_RdEna   : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        B_RdData  : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        B_RdValid : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_ram_tdp_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);
    constant RamCopies_c : positive := tmrRamCopies(Tmr_g, RamTmr_g);

    -- constants
    constant EntityName_c : string  := "osh_base_ram_tdp";
    constant BeCount_c    : integer := Width_g / 8;

    -- One element per copy of the RAM
    signal RamAAddr   : tmr_slv_t(0 to RamCopies_c - 1)(log2ceil(Depth_g) - 1 downto 0);
    signal RamABe     : tmr_slv_t(0 to RamCopies_c - 1)(Width_g / 8 - 1 downto 0);
    signal RamAWrEna  : tmr_sl_t(0 to RamCopies_c - 1);
    signal RamAWrData : tmr_slv_t(0 to RamCopies_c - 1)(Width_g - 1 downto 0);
    signal RamARdData : tmr_slv_t(0 to RamCopies_c - 1)(Width_g - 1 downto 0);
    signal RamBAddr   : tmr_slv_t(0 to RamCopies_c - 1)(log2ceil(Depth_g) - 1 downto 0);
    signal RamBBe     : tmr_slv_t(0 to RamCopies_c - 1)(Width_g / 8 - 1 downto 0);
    signal RamBWrEna  : tmr_sl_t(0 to RamCopies_c - 1);
    signal RamBWrData : tmr_slv_t(0 to RamCopies_c - 1)(Width_g - 1 downto 0);
    signal RamBRdData : tmr_slv_t(0 to RamCopies_c - 1)(Width_g - 1 downto 0);

    -- Two Process Method
    type TwoProcessA_r is record
        RdValid : std_logic_vector(1 to RdLatency_g);
    end record;

    type TwoProcessA_t is array (natural range <>) of TwoProcessA_r;

    function vote (
        Regs   : TwoProcessA_t;
        Bypass : std_logic) return TwoProcessA_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            RdValid => tmrVote(Regs(0).RdValid, Regs(1).RdValid, Regs(2).RdValid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal ra      : TwoProcessA_t(0 to RegCopies_c - 1);
    signal ra_vote : TwoProcessA_t(Tmr_g'range);
    signal ra_next : TwoProcessA_t(Tmr_g'range);

    -- Synthesis attributes - Suppress shift register extraction
    attribute shreg_extract of ra : signal is ShregExtract_SuppressExtraction_c;

    type TwoProcessB_r is record
        RdValid : std_logic_vector(1 to RdLatency_g);
    end record;

    type TwoProcessB_t is array (natural range <>) of TwoProcessB_r;

    function vote (
        Regs   : TwoProcessB_t;
        Bypass : std_logic) return TwoProcessB_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            RdValid => tmrVote(Regs(0).RdValid, Regs(1).RdValid, Regs(2).RdValid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal rb      : TwoProcessB_t(0 to RegCopies_c - 1);
    signal rb_vote : TwoProcessB_t(Tmr_g'range);
    signal rb_next : TwoProcessB_t(Tmr_g'range);

    -- Synthesis attributes - Suppress shift register extraction
    attribute shreg_extract of rb : signal is ShregExtract_SuppressExtraction_c;

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of ra, ra_vote, ra_next : signal is Keep_c;
    attribute dont_touch of rb, rb_vote, rb_next : signal is Keep_c;
    attribute preserve of ra                     : signal is Keep_c;
    attribute preserve of rb                     : signal is Keep_c;
    attribute dont_merge of ra                   : signal is Keep_c;
    attribute dont_merge of rb                   : signal is Keep_c;
    attribute syn_preserve of ra                 : signal is KeepInt_c;
    attribute syn_preserve of rb                 : signal is KeepInt_c;
    attribute syn_keep of ra_vote, ra_next       : signal is KeepInt_c;
    attribute syn_keep of rb_vote, rb_next       : signal is KeepInt_c;

    -- Voted values, one element per copy of the logic
    signal A_RdData_Vote : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
    signal B_RdData_Vote : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);

    -- Synthesis attributes - keep the voted values apart (no effect without TMR)
    attribute dont_touch of A_RdData_Vote, B_RdData_Vote : signal is Keep_c;
    attribute syn_keep of A_RdData_Vote, B_RdData_Vote   : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_ram_tdp_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- Assertions
    assert (Width_g mod 8 = 0) or (not UseByteEnable_g)
        report errorMessage(EntityName_c, "Width_g must be a multiple of 8, otherwise byte-enables must be disabled")
        severity error;

    -- *** Memories ***
    g_ram : for i in 0 to RamCopies_c - 1 generate

        -- One RAM per copy of the logic
        g_direct : if RamCopies_c = Tmr_g'length generate
            RamAAddr(i)   <= A_Addr(i);
            RamABe(i)     <= A_Be(i);
            RamAWrEna(i)  <= A_WrEna(i);
            RamAWrData(i) <= A_WrData(i);
            RamBAddr(i)   <= B_Addr(i);
            RamBBe(i)     <= B_Be(i);
            RamBWrEna(i)  <= B_WrEna(i);
            RamBWrData(i) <= B_WrData(i);
        end generate;

        -- One RAM for three copies of the logic: the RAM and the voters are single points of failure
        g_vote : if RamCopies_c /= Tmr_g'length generate
            RamAAddr(i)   <= tmrVote(A_Addr);
            RamABe(i)     <= tmrVote(A_Be);
            RamAWrEna(i)  <= tmrVote(A_WrEna);
            RamAWrData(i) <= tmrVote(A_WrData);
            RamBAddr(i)   <= tmrVote(B_Addr);
            RamBBe(i)     <= tmrVote(B_Be);
            RamBWrEna(i)  <= tmrVote(B_WrEna);
            RamBWrData(i) <= tmrVote(B_WrData);
        end generate;

        -- No BE Implementation
        g_nobe : if not UseByteEnable_g generate

            i_ram : entity work.osh_base_private_ram_tdp_nobe
                generic map (
                    Depth_g       => Depth_g,
                    Width_g       => Width_g,
                    RdLatency_g   => RdLatency_g,
                    RamStyle_g    => RamStyle_g,
                    RamBehavior_g => RamBehavior_g,
                    InitString_g  => InitString_g,
                    InitFormat_g  => InitFormat_g,
                    InitWidth_g   => Width_g
                )
                port map (
                    A_Clk    => A_Clk,
                    A_Addr   => RamAAddr(i),
                    A_WrEna  => RamAWrEna(i),
                    A_WrData => RamAWrData(i),
                    A_RdData => RamARdData(i),
                    B_Clk    => B_Clk,
                    B_Addr   => RamBAddr(i),
                    B_WrEna  => RamBWrEna(i),
                    B_WrData => RamBWrData(i),
                    B_RdData => RamBRdData(i)
                );

        end generate;

        -- BE Implementation
        g_be : if UseByteEnable_g generate

            g_byte : for byte in 0 to BeCount_c-1 generate
                signal RamAWrEna_Byte : std_logic;
                signal RamBWrEna_Byte : std_logic;
            begin
                RamAWrEna_Byte <= RamAWrEna(i) and RamABe(i)(byte);
                RamBWrEna_Byte <= RamBWrEna(i) and RamBBe(i)(byte);

                i_ram : entity work.osh_base_private_ram_tdp_nobe
                    generic map (
                        Depth_g       => Depth_g,
                        Width_g       => 8,
                        RdLatency_g   => RdLatency_g,
                        RamStyle_g    => RamStyle_g,
                        RamBehavior_g => RamBehavior_g,
                        InitString_g  => InitString_g,
                        InitFormat_g  => InitFormat_g,
                        InitWidth_g   => Width_g,
                        InitShift_g   => byte*8
                    )
                    port map (
                        A_Clk    => A_Clk,
                        A_Addr   => RamAAddr(i),
                        A_WrEna  => RamAWrEna_Byte,
                        A_WrData => RamAWrData(i)(byte*8+7 downto byte*8),
                        A_RdData => RamARdData(i)(byte*8+7 downto byte*8),
                        B_Clk    => B_Clk,
                        B_Addr   => RamBAddr(i),
                        B_WrEna  => RamBWrEna_Byte,
                        B_WrData => RamBWrData(i)(byte*8+7 downto byte*8),
                        B_RdData => RamBRdData(i)(byte*8+7 downto byte*8)
                    );

            end generate;

        end generate;

    end generate;

    g_copy : for copy in Tmr_g'range generate

        ra_vote(copy) <= vote(ra, Bypass(copy));
        rb_vote(copy) <= vote(rb, Bypass(copy));

        -- *** Read Data ***
        -- The content of the RAMs is not corrected. It is voted once per copy of the logic after the read.
        A_RdData_Vote(copy) <= tmrVote(RamARdData, Bypass(copy));
        B_RdData_Vote(copy) <= tmrVote(RamBRdData, Bypass(copy));
        A_RdData(copy)      <= A_RdData_Vote(copy);
        B_RdData(copy)      <= B_RdData_Vote(copy);

        -- *** Read Valid ***
        -- The read data registers are memory: they are neither reset nor triplicated for local TMR.
        p_comb_a : process (all) is
            variable c, v : TwoProcessA_r;
        begin
            c := ra_vote(copy);
            v := c;

            v.RdValid(1)                := A_RdEna(copy);
            v.RdValid(2 to RdLatency_g) := c.RdValid(1 to RdLatency_g-1);

            ra_next(copy) <= v;
        end process;

        A_RdValid(copy) <= ra_vote(copy).RdValid(RdLatency_g);

        p_comb_b : process (all) is
            variable c, v : TwoProcessB_r;
        begin
            c := rb_vote(copy);
            v := c;

            v.RdValid(1)                := B_RdEna(copy);
            v.RdValid(2 to RdLatency_g) := c.RdValid(1 to RdLatency_g-1);

            rb_next(copy) <= v;
        end process;

        B_RdValid(copy) <= rb_vote(copy).RdValid(RdLatency_g);

    end generate;

    g_reg_a : for i in ra'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq_a : process (A_Clk) is
        begin
            if rising_edge(A_Clk) then
                ra(i) <= ra_next(Src_c);
                if A_Rst(Src_c) = '1' then
                    ra(i).RdValid <= (others => '0');
                end if;
            end if;
        end process;

    end generate;

    g_reg_b : for i in rb'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq_b : process (B_Clk) is
        begin
            if rising_edge(B_Clk) then
                rb(i) <= rb_next(Src_c);
                if B_Rst(Src_c) = '1' then
                    rb(i).RdValid <= (others => '0');
                end if;
            end if;
        end process;

    end generate;

end architecture;

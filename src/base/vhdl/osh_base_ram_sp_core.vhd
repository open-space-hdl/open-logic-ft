---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024-2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a pure VHDL and vendor indpendent true single-port RAM with
-- optional byte-enables.
--
-- Documentation: doc/base/osh_base_ram_sp.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_ram_sp of Open Logic.
-- Wrappers:
--   osh_base_ram_sp                  plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_ram_sp_dtmr             ports with suffix _0/_1/_2, distributed TMR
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
entity osh_base_ram_sp_core is
    generic (
        Depth_g         : positive;
        Width_g         : positive;
        RdLatency_g     : positive   := 1;
        RamStyle_g      : string     := "auto";
        RamBehavior_g   : string     := "RBW";
        UseByteEnable_g : boolean    := false;
        InitString_g    : string     := "";
        InitFormat_g    : string     := "NONE";
        AsyncReset_g    : boolean    := false;
        ResetAll_g      : boolean    := false;
        Tmr_g           : tmr_mode_t := TmrNone_c;
        RamTmr_g        : boolean    := true  -- Only used for TmrDistributed_c
    );
    port (
        Clk     : in    std_logic;
        Rst     : in    tmr_sl_t(Tmr_g'range)                            := (others => '0');
        Addr    : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g)-1 downto 0);
        Be      : in    tmr_slv_t(Tmr_g'range)(Width_g / 8 - 1 downto 0) := (others => (others => '1'));
        WrEna   : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        WrData  : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        RdEna   : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        RdData  : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        RdValid : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_ram_sp_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);
    constant RamCopies_c : positive := tmrRamCopies(Tmr_g, RamTmr_g);

    -- constants
    constant EntityName_c : string  := "osh_base_ram_sp";
    constant BeCount_c    : integer := Width_g / 8;

    -- One element per copy of the RAM
    signal RamAddr   : tmr_slv_t(0 to RamCopies_c - 1)(log2ceil(Depth_g) - 1 downto 0);
    signal RamWrEna  : tmr_sl_t(0 to RamCopies_c - 1);
    signal RamBe     : tmr_slv_t(0 to RamCopies_c - 1)(Width_g / 8 - 1 downto 0);
    signal RamWrData : tmr_slv_t(0 to RamCopies_c - 1)(Width_g - 1 downto 0);
    signal RamRdEna  : tmr_sl_t(0 to RamCopies_c - 1);
    signal RamRdData : tmr_slv_t(0 to RamCopies_c - 1)(Width_g - 1 downto 0);

    -- Two Process Method
    type TwoProcess_r is record
        RdValid : std_logic_vector(1 to RdLatency_g);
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
            RdValid => tmrVote(Regs(0).RdValid, Regs(1).RdValid, Regs(2).RdValid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Synthesis attributes - Suppress shift register extraction
    attribute shreg_extract of r : signal is ShregExtract_SuppressExtraction_c;

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
    attribute preserve of r                   : signal is Keep_c;
    attribute dont_merge of r                 : signal is Keep_c;
    attribute syn_preserve of r               : signal is KeepInt_c;
    attribute syn_keep of r_vote, r_next      : signal is KeepInt_c;

    -- Voted values, one element per copy of the logic
    signal RdData_Vote : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);

    -- Synthesis attributes - keep the voted values apart (no effect without TMR)
    attribute dont_touch of RdData_Vote : signal is Keep_c;
    attribute syn_keep of RdData_Vote   : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_ram_sp_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
            RamAddr(i)   <= Addr(i);
            RamWrEna(i)  <= WrEna(i);
            RamBe(i)     <= Be(i);
            RamWrData(i) <= WrData(i);
            RamRdEna(i)  <= RdEna(i);
        end generate;

        -- One RAM for three copies of the logic: the RAM and the voters are single points of failure
        g_vote : if RamCopies_c /= Tmr_g'length generate
            RamAddr(i)   <= tmrVote(Addr);
            RamWrEna(i)  <= tmrVote(WrEna);
            RamBe(i)     <= tmrVote(Be);
            RamWrData(i) <= tmrVote(WrData);
            RamRdEna(i)  <= tmrVote(RdEna);
        end generate;

        -- No BE Implementation
        g_nobe : if not UseByteEnable_g generate

            i_ram : entity work.osh_base_private_ram_sp_nobe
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
                    Clk    => Clk,
                    Addr   => RamAddr(i),
                    WrEna  => RamWrEna(i),
                    WrData => RamWrData(i),
                    RdEna  => RamRdEna(i),
                    RdData => RamRdData(i)
                );

        end generate;

        -- BE Implementation
        g_be : if UseByteEnable_g generate

            g_byte : for byte in 0 to BeCount_c-1 generate
                signal RamWrEna_Byte : std_logic;
            begin
                RamWrEna_Byte <= RamWrEna(i) and RamBe(i)(byte);

                i_ram : entity work.osh_base_private_ram_sp_nobe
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
                        Clk    => Clk,
                        Addr   => RamAddr(i),
                        WrEna  => RamWrEna_Byte,
                        WrData => RamWrData(i)(byte*8+7 downto byte*8),
                        RdEna  => RamRdEna(i),
                        RdData => RamRdData(i)(byte*8+7 downto byte*8)
                    );

            end generate;

        end generate;

    end generate;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Read Data ***
        -- The content of the RAMs is not corrected. It is voted once per copy of the logic after the read.
        RdData_Vote(copy) <= tmrVote(RamRdData, Bypass(copy));
        RdData(copy)      <= RdData_Vote(copy);

        -- *** Read Valid ***
        -- The read data registers are memory: they are neither reset nor triplicated for local TMR. Every other
        -- register is reset, so ResetAll_g has no effect.
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            c := r_vote(copy);
            v := c;

            v.RdValid(1)                := RdEna(copy);
            v.RdValid(2 to RdLatency_g) := c.RdValid(1 to RdLatency_g-1);

            r_next(copy) <= v;
        end process;

        RdValid(copy) <= r_vote(copy).RdValid(RdLatency_g);

    end generate;

    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk, Rst) is
        begin
            if AsyncReset_g and Rst(Src_c) = '1' then
                r(i).RdValid <= (others => '0');
            elsif rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if not AsyncReset_g and Rst(Src_c) = '1' then
                    r(i).RdValid <= (others => '0');
                end if;
            end if;
        end process;

    end generate;

end architecture;

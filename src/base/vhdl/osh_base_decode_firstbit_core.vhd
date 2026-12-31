---------------------------------------------------------------------------------------------------
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a pipelined first bit decoder. It finds out which
-- is the lowest index of a bit set in the input vecotr.
--
-- Documentation: doc/base/osh_base_decode_firstbit.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_decode_firstbit of Open Logic.
-- Wrappers:
--   osh_base_decode_firstbit         plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_decode_firstbit_dtmr    ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_decode_firstbit_core is
    generic (
        InWidth_g : positive;
        InReg_g   : boolean    := true;
        OutReg_g  : boolean    := true;
        PlRegs_g  : natural    := 1;
        Tmr_g     : tmr_mode_t := TmrNone_c
    );
    port (
        -- Clock and Reset
        Clk          : in    std_logic;
        Rst          : in    tmr_sl_t(Tmr_g'range);

        -- Input
        In_Data      : in    tmr_slv_t(Tmr_g'range)(InWidth_g-1 downto 0);
        In_Valid     : in    tmr_sl_t(Tmr_g'range) := (others => '1');

        -- Output
        Out_FirstBit : out   tmr_slv_t(Tmr_g'range)(log2ceil(InWidth_g)-1 downto 0);
        Out_Found    : out   tmr_sl_t(Tmr_g'range);
        Out_Valid    : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_decode_firstbit_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c     : string  := "osh_base_decode_firstbit";
    constant Stages_c         : natural := PlRegs_g+1;
    constant BinBits_c        : natural := log2ceil(InWidth_g);
    constant InWidthPow2_c    : natural := 2**BinBits_c;
    constant AddrBitsStageN_c : natural := BinBits_c/Stages_c;
    constant AddrBitsStage1_c : natural := BinBits_c - AddrBitsStageN_c*(Stages_c-1);
    constant ParallelStage1_c : natural := InWidthPow2_c/2**AddrBitsStage1_c;

    -- *** Types ***
    type BinStage_t is array (0 to ParallelStage1_c-1) of std_logic_vector(BinBits_c-1 downto 0);
    type BinAll_t is array(0 to Stages_c-1) of BinStage_t;
    type Found_t is array(0 to Stages_c-1) of std_logic_vector(ParallelStage1_c-1 downto 0);

    -- *** Two Process Method ***
    type TwoProcess_r is record
        -- Input Registers
        DataIn   : std_logic_vector(InWidth_g-1 downto 0);
        ValidIn  : std_logic;
        -- Pipeline Registers
        Addr     : BinAll_t;
        Found    : Found_t;
        Valid    : std_logic_vector(Stages_c-1 downto 0);
        -- Output Registers
        FirstBit : std_logic_vector(log2ceil(InWidth_g)-1 downto 0);
        FoundOut : std_logic;
        ValidOut : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : BinStage_t) return BinStage_t is
        variable Result_v : BinStage_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : BinAll_t) return BinAll_t is
        variable Result_v : BinAll_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : Found_t) return Found_t is
        variable Result_v : Found_t;
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            DataIn   => tmrVote(Regs(0).DataIn, Regs(1).DataIn, Regs(2).DataIn),
            ValidIn  => tmrVote(Regs(0).ValidIn, Regs(1).ValidIn, Regs(2).ValidIn),
            Addr     => tmrVote(Regs(0).Addr, Regs(1).Addr, Regs(2).Addr),
            Found    => tmrVote(Regs(0).Found, Regs(1).Found, Regs(2).Found),
            Valid    => tmrVote(Regs(0).Valid, Regs(1).Valid, Regs(2).Valid),
            FirstBit => tmrVote(Regs(0).FirstBit, Regs(1).FirstBit, Regs(2).FirstBit),
            FoundOut => tmrVote(Regs(0).FoundOut, Regs(1).FoundOut, Regs(2).FoundOut),
            ValidOut => tmrVote(Regs(0).ValidOut, Regs(1).ValidOut, Regs(2).ValidOut)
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
        report "osh_base_decode_firstbit_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -----------------------------------------------------------------------------------------------
    -- Assertions
    -----------------------------------------------------------------------------------------------
    assert PlRegs_g < BinBits_c/2
        report errorMessage(EntityName_c, "PlRegs_g must be smaller than ceil(log2(InWidth_g))/2")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -------------------------------------------------------------------------------------------
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v             : TwoProcess_r;
            variable DataIn_v         : std_logic_vector(2**BinBits_c-1 downto 0);
            variable InValid_v        : std_logic;
            variable AddrBits_v       : natural;
            variable AddrLowIdx_v     : natural;
            variable AddrHighIdx_v    : natural;
            variable Parallelism_v    : natural;
            variable AddrBitsRemain_v : natural;
            variable StartIdx_v       : natural;
            variable InBitsPerInst_v  : natural;
        begin
            -- *** Hold Variables Stble ***
            c := r_vote(copy);
            v := c;

            -- *** Optional Input Register ***
            DataIn_v := (others => '0');
            if InReg_g then
                v.DataIn                       := In_Data(copy);
                v.ValidIn                      := In_Valid(copy);
                InValid_v                      := c.ValidIn;
                DataIn_v(InWidth_g-1 downto 0) := c.DataIn;
            else
                DataIn_v(InWidth_g-1 downto 0) := In_Data(copy);
                InValid_v                      := In_Valid(copy);
            end if;

            -- *** Calculate Address ***
            AddrLowIdx_v     := 0;
            AddrBitsRemain_v := BinBits_c;

            -- loop over all stages
            for stg in 0 to Stages_c-1 loop
                -- Valid handling
                if stg = 0 then
                    v.Valid(stg) := InValid_v;
                else
                    v.Valid(stg) := c.Valid(stg-1);
                end if;

                -- Calculate Parallelism & Index
                if stg = 0 then
                    AddrBits_v := AddrBitsStage1_c;
                else
                    AddrBits_v := AddrBitsStageN_c;
                end if;
                AddrHighIdx_v    := AddrLowIdx_v + AddrBits_v - 1;
                AddrBitsRemain_v := AddrBitsRemain_v - AddrBits_v;
                Parallelism_v    := 2**AddrBitsRemain_v;

                -- Calculate Address
                InBitsPerInst_v := 2**AddrBits_v;
                StartIdx_v      := 0;

                -- First stage does only detect the lowerst bit set
                if stg = 0 then

                    -- loop over all parallel instances
                    for inst in 0 to Parallelism_v-1 loop
                        -- First bit detection
                        v.Found(0)(inst) := '0';

                        -- loop over bits
                        for bit in 0 to InBitsPerInst_v-1 loop
                            if DataIn_v(StartIdx_v+bit) = '1' then
                                v.Addr(0)(inst)  := toUslv(bit, BinBits_c);
                                v.Found(0)(inst) := '1';
                                exit;
                            end if;
                        end loop;

                        StartIdx_v := StartIdx_v + InBitsPerInst_v;
                    end loop;

                -- All other stages detect lowest found index, select the corresponding address anad extend it
                else

                    -- loop over all parallel instances
                    for inst in 0 to Parallelism_v-1 loop
                        -- First bit detection
                        v.Found(stg)(inst) := '0';

                        -- loop over bits
                        for bit in 0 to InBitsPerInst_v-1 loop
                            if c.Found(stg-1)(StartIdx_v+bit) = '1' then
                                v.Addr(stg)(inst)                                    := c.Addr(stg-1)(StartIdx_v+bit);
                                v.Addr(stg)(inst)(AddrHighIdx_v downto AddrLowIdx_v) := toUslv(bit, AddrBits_v);
                                v.Found(stg)(inst)                                   := '1';
                                exit;
                            end if;
                        end loop;

                        StartIdx_v := StartIdx_v + InBitsPerInst_v;
                    end loop;

                end if;

                -- Increment Addre Index
                AddrLowIdx_v := AddrLowIdx_v + AddrBits_v;

            end loop;

            -- Optional Output Register
            v.FoundOut := c.Found(Stages_c-1)(0);
            if v.FoundOUt = '1' then
                v.FirstBit := c.Addr(Stages_c-1)(0);
            else
                v.FirstBit := (others => '0'); -- Output zero if not found, simplifies testing in many cases
            end if;
            v.ValidOut := c.Valid(Stages_c-1);
            if OutReg_g then
                Out_FirstBit(copy) <= c.FirstBit;
                Out_Found(copy)    <= c.FoundOut;
                Out_Valid(copy)    <= c.ValidOut;
            else
                Out_FirstBit(copy) <= v.FirstBit;
                Out_Found(copy)    <= v.FoundOut;
                Out_Valid(copy)    <= v.ValidOut;
            end if;

            -- *** Assign to signal ***
            r_next(copy) <= v;
        end process;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Sequential Proccess
    -----------------------------------------------------------------------------------------------
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    r(i).ValidIn  <= '0';
                    r(i).Valid    <= (others => '0');
                    r(i).ValidOut <= '0';
                end if;
            end if;
        end process;

    end generate;

end architecture;

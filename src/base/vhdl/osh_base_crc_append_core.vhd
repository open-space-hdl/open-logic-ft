---------------------------------------------------------------------------------------------------
-- Copyright (c) 2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description:
---------------------------------------------------------------------------------------------------
-- Append a CRC to AXI4-Stream packets.
--
-- Documentation: doc/base/osh_base_crc_append.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_crc_append of Open Logic.
-- Wrappers:
--   osh_base_crc_append              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_crc_append_dtmr         ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_crc_append_core is
    generic (
        DataWidth_g        : positive;
        CrcPolynomial_g    : std_logic_vector;  -- See osh_base_crc
        CrcInitialValue_g  : std_logic_vector := "0";  -- See osh_base_crc
        CrcBitOrder_g      : string           := "MSB_FIRST";  -- See osh_base_crc
        CrcByteOrder_g     : string           := "NONE";  -- See osh_base_crc
        CrcBitflipOutput_g : boolean          := false;  -- See osh_base_crc
        CrcXorOutput_g     : std_logic_vector := "0";  -- See osh_base_crc
        Tmr_g              : tmr_mode_t       := TmrNone_c
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Data   : in    tmr_slv_t(Tmr_g'range)(DataWidth_g-1 downto 0);
        In_Valid  : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready  : out   tmr_sl_t(Tmr_g'range);
        In_Last   : in    tmr_sl_t(Tmr_g'range);
        -- Output
        Out_Data  : out   tmr_slv_t(Tmr_g'range)(DataWidth_g-1 downto 0);
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Ready : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Last  : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_crc_append_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c : string := "osh_base_crc_append";

    -- *** Types ***
    type State_t is (Data_s, Crc_s);

    -- *** Two Process Method ***
    type TwoProcess_r is record
        State : State_t;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : State_t) return State_t is
    begin
        return State_t'val(tmrVote(State_t'pos(a), State_t'pos(b), State_t'pos(c)));
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            State => tmrVote(Regs(0).State, Regs(1).State, Regs(2).State)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Instantiation Signals ***
    signal Crc_Valid : tmr_sl_t(Tmr_g'range);
    signal Crc_Ready : tmr_sl_t(Tmr_g'range);
    signal Crc_Crc   : tmr_slv_t(Tmr_g'range)(CrcPolynomial_g'length-1 downto 0);
    signal Pl_Valid  : tmr_sl_t(Tmr_g'range);
    signal Pl_Data   : tmr_slv_t(Tmr_g'range)(DataWidth_g-1 downto 0);
    signal Pl_Last   : tmr_sl_t(Tmr_g'range);
    signal Pl_Ready  : tmr_sl_t(Tmr_g'range);
    signal In_Beat   : tmr_sl_t(Tmr_g'range);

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
        report "osh_base_crc_append_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    assert CrcPolynomial_g'length <= DataWidth_g
        report errorMessage(EntityName_c, "Polynomial_g must be smaller or equal width than DataWidth_g")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            -- *** Hold Variables Stable ***
            c := r_vote(copy);
            v := c;

            -- *** FSM ***
            In_Ready(copy)  <= '0';
            Crc_Ready(copy) <= '0';
            Pl_Data(copy)   <= (others => 'X');
            Pl_Valid(copy)  <= '0';
            Pl_Last(copy)   <= '0';
            In_Beat(copy)   <= '0';

            case c.State is
                when Data_s =>
                    Pl_Data(copy)  <= In_Data(copy);
                    Pl_Valid(copy) <= In_Valid(copy);
                    In_Ready(copy) <= Pl_Ready(copy);
                    In_Beat(copy)  <= In_Valid(copy) and Pl_Ready(copy);

                    if In_Valid(copy) = '1' and Pl_Ready(copy) = '1' and In_Last(copy) = '1' then
                        v.State := Crc_s;
                    end if;

                when Crc_s =>
                    Pl_Data(copy)                                    <= (others => '0');
                    Pl_Data(copy)(CrcPolynomial_g'length-1 downto 0) <= Crc_Crc(copy);
                    Pl_Valid(copy)                                   <= Crc_Valid(copy);
                    Pl_Last(copy)                                    <= '1';
                    Crc_Ready(copy)                                  <= Pl_Ready(copy);

                    if Crc_Valid(copy) = '1' and Pl_Ready(copy) = '1' then
                        v.State := Data_s;
                    end if;

                -- coverage off
                when others => v.State := Data_s; -- unreachable code, safe recovery
                -- coverage on
            end case;

            -- *** Assign Signal ***
            r_next(copy) <= v;

        end process;

    end generate;

    -- *** Sequential PRocess ***
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);

                -- Reset
                if Rst(Src_c) = '1' then
                    r(i).State <= Data_s;
                end if;
            end if;
        end process;

    end generate;

    -- *** Instantiations ***
    i_crc : entity work.osh_base_crc_core
        generic map (
            DataWidth_g     => DataWidth_g,
            Polynomial_g    => CrcPolynomial_g,
            InitialValue_g  => CrcInitialValue_g,
            BitOrder_g      => CrcBitOrder_g,
            ByteOrder_g     => CrcByteOrder_g,
            BitflipOutput_g => CrcBitflipOutput_g,
            XorOutput_g     => CrcXorOutput_g,
            Tmr_g           => Tmr_g
        )
        port map (
            Clk       => Clk,
            Rst       => Rst,
            In_Data   => In_Data,
            In_Valid  => In_Beat,
            In_Last   => In_Last,
            Out_Crc   => Crc_Crc,
            Out_Valid => Crc_Valid,
            Out_Ready => Crc_Ready
        );

    b_pl : block is
        signal PlInData  : tmr_slv_t(Tmr_g'range)(DataWidth_g downto 0);
        signal PlOutData : tmr_slv_t(Tmr_g'range)(DataWidth_g downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            -- Input Assembly
            PlInData(copy) <= Pl_Last(copy) & Pl_Data(copy);

            -- Output Assembly
            Out_Last(copy) <= PlOutData(copy)(DataWidth_g);
            Out_Data(copy) <= PlOutData(copy)(DataWidth_g-1 downto 0);

        end generate;

        -- Instance
        i_pl_out : entity work.osh_base_pl_stage_core
            generic map (
                Width_g    => DataWidth_g+1,
                UseReady_g => true,
                Stages_g   => 1,
                Tmr_g      => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => Pl_Valid,
                In_Ready  => Pl_Ready,
                In_Data   => PlInData,
                Out_Valid => Out_Valid,
                Out_Ready => Out_Ready,
                Out_Data  => PlOutData
            );

    end block;

end architecture;

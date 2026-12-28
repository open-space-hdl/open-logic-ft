#-----------------------------------------------------------------------------
#-  Copyright (c) 2024 by Oliver Bruendler
#-  Oliver Bruendler
#-----------------------------------------------------------------------------

# Scoped constraints for osh_base_cc_simple_core
# Load in vivado using "read_xdc -ref osh_base_cc_simple_core <path>/osh_base_cc_simple_core.tcl"
# The leading wildcards also match all copies of the registers for local and distributed TMR (g_chain[n].*, r*_reg[n]*).
# Only sequential cells are selected, because synthesis names logic after the registers it drives.

#Get clocks based on cells, not ports because get_ports does not work reliable in scoped constraints
set launch_clk [get_clocks -of_objects [get_cells -filter {IS_SEQUENTIAL} *DataLatchIn*]]
set latch_clk [get_clocks -of_objects [get_cells -filter {IS_SEQUENTIAL} *Out_Data_Sig*]]

set period [get_property -min PERIOD [concat $launch_clk $latch_clk]]

set_max_delay -from $launch_clk -to [get_cells -filter {IS_SEQUENTIAL} *Out_Data_Sig*] -datapath_only $period
set_bus_skew -from [get_cells -filter {IS_SEQUENTIAL} *DataLatchIn*] -to [get_cells -filter {IS_SEQUENTIAL} *Out_Data_Sig*] $period

#-----------------------------------------------------------------------------
#-  Copyright (c) 2024 by Oliver Bruendler
#-  Oliver Bruendler
#-----------------------------------------------------------------------------

# Scoped constraints for osh_base_reset_gen_core
# Load in vivado using "read_xdc -ref osh_base_reset_gen_core <path>/osh_base_reset_gen_core.tcl"
# The leading wildcards also match all copies of the registers for local and distributed TMR (g_chain[n].*, r*_reg[n]*).
# Only sequential cells are selected, because synthesis names logic after the registers it drives.

# Delay of the async reset input does not play any role
set_false_path -to [get_cells -filter {IS_SEQUENTIAL} *RstSyncChain*]

#  Constrain input to synchronizer in case of synchronous assertion
set period [get_property -min PERIOD [get_clocks -of_objects [get_cells -filter {IS_SEQUENTIAL} *DsSync*]]]
set_max_delay -from [get_cells -filter {IS_SEQUENTIAL} *RstSyncChain*] -to [get_cells -filter {IS_SEQUENTIAL} *DsSync*] -datapath_only $period

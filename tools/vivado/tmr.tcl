# Placement and netlist check for modules with distributed TMR (osh_*_dtmr), see doc/Tmr.md
#
#   osh_tmr::place <regions> ?instances?   One region per copy. Run after opt_design, before place_design.
#   osh_tmr::check ?instances?             Error if the copies are not independent. Run after route_design.
#
#   regions     List with three elements, for example {CLOCKREGION_X0Y0 CLOCKREGION_X1Y0 CLOCKREGION_X1Y1}
#   instances   List of instances, default: all osh_*_dtmr
namespace eval osh_tmr {

	# Generate statements over the copies. The first one in the name of a register or memory contains its copy: entities
	# inside of a copy have no TMR, their own labels always have the index 0.
	variable copyLabel {^(.*?\m)g_(?:copy|reg\w*|pipe|chain|ram|mem)\[([012])\]}

	# The outermost osh_*_dtmr instances
	proc instances {} {
		set names {}
		foreach cell [get_cells -quiet -hierarchical -filter {!IS_PRIMITIVE}] {
			if {[string match osh_*_dtmr* [get_property ORIG_REF_NAME $cell]] || [string match osh_*_dtmr* [get_property REF_NAME $cell]]} {
				lappend names [get_property NAME $cell]
			}
		}
		set result {}
		foreach name [lsort $names] {
			if {[instance_of $name $result] eq ""} { lappend result $name }
		}
		if {![llength $result]} { error "osh_tmr: no osh_*_dtmr instance found" }
		return $result
	}

	proc instance_of {name instances} {
		foreach instance $instances {
			if {[string first "$instance/" $name] == 0} { return $instance }
		}
		return ""
	}

	# The logic, registers, memories and output ports (with the prefix "port ") behind a list of output pins
	proc loads {pins} {
		set nets [get_nets -quiet -segments -of_objects $pins]
		if {![llength $nets]} { return {} }
		set cells [get_cells -quiet -of_objects [get_pins -quiet -leaf -of_objects $nets -filter {DIRECTION == IN}]]
		set ports [get_ports -quiet -of_objects $nets -filter {DIRECTION == OUT}]
		set names {}
		foreach cell $cells { lappend names [get_property NAME $cell] }
		foreach port $ports { lappend names "port [get_property NAME $port]" }
		return $names
	}

	# True for a LUT1 that drives a register signal (r[copy], ri[copy], ro[copy], r_...[copy]) with a constant
	proc constant_register {cell copyName} {
		upvar $copyName copy
		if {[get_property REF_NAME $cell] ne "LUT1"} { return 0 }
		set input [get_nets -quiet -of_objects [get_pins -of_objects $cell -filter {DIRECTION == IN}]]
		if {![llength $input] || [get_property TYPE $input] ni {GROUND POWER}} { return 0 }
		set output [get_nets -quiet -of_objects [get_pins -of_objects $cell -filter {DIRECTION == OUT}]]
		return [regexp {(?:^|/)r[io]?(?:_\w+)?\[([012])\][^/]*$} $output -> copy]
	}

	# Assigns the cells of the instances to the copies.
	#   Registers and memories: by their name. A register with a constant value is a LUT1 with the net of the register.
	#   Registers that the placer moved out of a block RAM: by the RAM in front of them.
	#   Logic: by the registers, memories, voters and output ports that it reaches first, and by the voters it depends on.
	#   The signal Bypass at the inputs of the voters contains their copy.
	# Returns a dictionary: instance -> copy (0, 1, 2, shared, none) -> kind (register, logic, memory) -> names of the cells
	proc copies {instances} {
		variable copyLabel
		foreach object [get_cells -quiet -hierarchical -filter {IS_PRIMITIVE && REF_NAME != GND && REF_NAME != VCC}] {
			set name [get_property NAME $object]
			set instance [instance_of $name $instances]
			if {$instance eq ""} continue
			set cell($name) $object
			set owner($name) $instance
			set type [get_property REF_NAME $object]
			if {[regexp {^(FD|LD)} $type]} {
				set kind($name) register
			} elseif {[regexp {^(LUT|CARRY|MUXF|INV)} $type]} {
				set kind($name) logic
			} else {
				set kind($name) memory
				# A memory without copies (RamTmr_g = false) has the label g_ram[0] only
				if {[regexp $copyLabel $name -> group copy]} { set memories($group,$copy) 1 }
			}
		}

		# Copies that the logic drives (to) and copies of the voters that it depends on (from)
		foreach name [array names cell] {
			set from($name) {}
			set to($name) {}
			if {[constant_register $cell($name) copy]} {
				set kind($name) register
				set to($name) $copy
			} elseif {$kind($name) eq "logic"} {
				set next($name) [loads [get_pins -quiet -of_objects $cell($name) -filter {DIRECTION == OUT}]]
			} elseif {[regexp $copyLabel $name -> group copy]} {
				if {$kind($name) eq "register" || [info exists memories($group,1)]} { set to($name) $copy }
			}
		}
		# The placer moves output registers out of block RAMs. They have no copy in their name, but the RAM in front of
		# them has one. They count as logic, because their number can be different in every copy.
		foreach name [array names cell] {
			if {$kind($name) ne "register" || $to($name) ne ""} continue
			set net [get_nets -quiet -segments -of_objects [get_pins -of_objects $cell($name) -filter {REF_PIN_NAME == D}]]
			set driver [get_cells -quiet -of_objects [get_pins -quiet -leaf -of_objects $net -filter {DIRECTION == OUT}]]
			if {[info exists kind($driver)] && $kind($driver) eq "memory"} {
				set kind($name) logic
				set to($name) $to($driver)
			}
		}
		foreach bypass [get_cells -quiet -hierarchical -filter {REF_NAME =~ osh_base_private_tmr_bypass* || ORIG_REF_NAME =~ osh_base_private_tmr_bypass*}] {
			if {[instance_of [get_property NAME $bypass] $instances] eq ""} continue
			foreach pin [get_pins -quiet -of_objects $bypass -filter {DIRECTION == OUT}] {
				regexp {\[([012])\]$} $pin -> copy
				# Bypass is a constant net. -segments would return the loads of all constant nets.
				set inputs [get_pins -quiet -of_objects [get_nets -of_objects $pin] -filter {IS_LEAF && DIRECTION == IN}]
				if {![llength $inputs]} continue
				foreach load [get_property NAME [get_cells -quiet -of_objects $inputs]] {
					if {[info exists next($load)]} {
						lappend from($load) $copy
						lappend to($load) $copy
					}
				}
			}
		}
		set changed 1
		while {$changed} {
			set changed 0
			foreach name [array names next] {
				set new $to($name)
				foreach load $next($name) {
					if {[info exists to($load)]} {
						lappend new {*}$to($load)
					} elseif {[regexp {^port .*_([012])(\[\d+\])?$} $load -> copy]} {
						lappend new $copy
					} elseif {[regexp $copyLabel $load -> group copy]} {
						lappend new $copy
					}
				}
				set new [lsort -unique $new]
				if {$new ne $to($name)} { set to($name) $new; set changed 1 }
				foreach load $next($name) {
					if {![info exists next($load)]} continue
					set new [lsort -unique [concat $from($load) $from($name)]]
					if {$new ne $from($load)} { set from($load) $new; set changed 1 }
				}
			}
		}

		foreach name [lsort [array names cell]] {
			set copy [lsort -unique [concat $from($name) $to($name)]]
			if {[llength $copy] == 0} {
				# Vivado keeps constant signals with dont_touch as LUTs without a load
				if {[info exists next($name)] && ![llength $next($name)]} continue
				set copy none
			}
			if {[llength $copy] > 1} { set copy shared }
			lappend members($owner($name),$copy,$kind($name)) $name
		}
		foreach instance $instances {
			foreach copy {0 1 2 shared none} {
				foreach k {register logic memory} {
					set names {}
					if {[info exists members($instance,$copy,$k)]} { set names $members($instance,$copy,$k) }
					dict set result $instance $copy $k $names
				}
			}
		}
		return $result
	}

	proc place {regions {instances ""}} {
		if {[llength $regions] != 3} { error "osh_tmr: three regions are required, one per copy" }
		if {$instances eq ""} { set instances [instances] }
		foreach copy {0 1 2} { set cells($copy) {} }
		dict for {instance found} [copies $instances] {
			foreach copy {0 1 2} {
				dict for {kind names} [dict get $found $copy] { lappend cells($copy) {*}$names }
				# Otherwise the placer moves registers out of the memories of all copies into one region
				set memories [dict get $found $copy memory]
				if {[llength $memories]} { set_property DONT_TOUCH TRUE [get_cells $memories] }
			}
		}
		foreach copy {0 1 2} region $regions {
			set pblock [create_pblock osh_tmr_$copy]
			resize_pblock $pblock -add $region
			add_cells_to_pblock $pblock [get_cells $cells($copy)]
			# No cells of the copy outside of the region, and no other cells in it
			set_property IS_SOFT FALSE $pblock
			set_property EXCLUDE_PLACEMENT TRUE $pblock
			puts "osh_tmr: copy $copy: [llength $cells($copy)] cells in $region"
		}
	}

	proc check {{instances ""}} {
		if {$instances eq ""} { set instances [instances] }
		set errors {}
		set slices {}
		dict for {instance found} [copies $instances] {
			foreach kind {register logic memory} {
				set count($kind) {}
				foreach copy {0 1 2} { lappend count($kind) [llength [dict get $found $copy $kind]] }
				set none($kind) [llength [dict get $found none $kind]]
			}
			puts "osh_tmr: $instance: registers [join $count(register) /], logic [join $count(logic) /], memories and DSPs [join $count(memory) /]"

			set shared [dict get $found shared logic]
			if {[llength $shared]} {
				lappend errors "$instance: [llength $shared] logic cells belong to several copies, for example [lindex $shared 0]"
			}
			foreach kind {register memory} text {registers "memories and DSPs"} {
				if {[llength [lsort -unique $count($kind)]] > 1} { lappend errors "$instance: different number of $text per copy: [join $count($kind) /]" }
			}
			if {$none(register)} { lappend errors "$instance: $none(register) registers without a copy, for example [lindex [dict get $found none register] 0]" }
			if {$none(memory)} { puts "WARNING: osh_tmr: $instance: $none(memory) memories or DSPs exist only once (RamTmr_g = false)" }
			if {$none(logic)} { puts "WARNING: osh_tmr: $instance: copy unknown for $none(logic) logic cells, for example [lindex [dict get $found none logic] 0]" }
			if {![lindex $count(register) 0] && ![lindex $count(memory) 0]} { lappend errors "$instance: no registers and no memories found" }

			foreach copy {0 1 2} {
				dict for {kind names} [dict get $found $copy] {
					if {![llength $names]} continue
					foreach site [get_property LOC [get_cells $names]] {
						if {[string match SLICE* $site]} { dict set slices $site $copy 1 }
					}
				}
			}
		}
		set mixed 0
		dict for {site copies} $slices { if {[dict size $copies] > 1} { incr mixed } }
		if {[dict size $slices]} { puts "osh_tmr: [dict size $slices] slices, $mixed of them contain several copies" }
		if {[llength $errors]} { error "osh_tmr: [join $errors "\nosh_tmr: "]" }
		puts "osh_tmr: the copies are independent"
	}
}
